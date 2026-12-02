// RD远控 - HarmonyOS 远程桌面客户端
// Copyright (C) 2026 wenbin
// SPDX-License-Identifier: AGPL-3.0
//! HarmonyOS hardware video decoding, through the NDK's media codec.
//!
//! HarmonyOS ships no libvpx and no libaom, so VP8/VP9/AV1 cannot be decoded here at all, and the
//! three backends the rest of the codebase has (hwcodec, vram, mediacodec) are FFmpeg, a Windows
//! GPU path and an Android path respectively -- none of which builds for this target. What the
//! platform does provide is a hardware decoder in the NDK, which is what this module drives.
//!
//! See flutter/ohos/OHOS_DECODER_DESIGN.md for the decisions behind it and the evidence for each
//! API signature; this file is the implementation of that design.
//!
//! ### Shape
//!
//! Decoding is synchronous: the codec is asked for an input buffer, given one frame, and then
//! asked whether an output buffer is ready. The API also offers a callback form, which is not used
//! -- it would mean handing a Rust closure to a platform thread, and the decode already happens on
//! the video thread where blocking is acceptable.
//!
//! Output is NV12, and it is handed on as NV12: this module copies the codec's buffer into a packed
//! picture and does nothing else with it. Converting to the surface's RGBA happens in the renderer,
//! at the size the picture is actually shown, which is far fewer pixels than the picture has -- see
//! flutter/ohos/native/src/blit.rs and the note on [nv12_pack].

use std::os::raw::{c_char, c_int, c_void};

use hbb_common::{bail, log, ResultType};

use crate::{CodecFormat, ImageRgb};

// --- OH_AVErrCode (native_averrors.h) ----------------------------------------

const AV_ERR_OK: c_int = 0;
/// Not an error: the codec has nothing to hand over yet. The normal case while draining.
const AV_ERR_TRY_AGAIN_LATER: c_int = 5410006;
/// The stream changed under us, which for a decoder means the resolution did.
const AV_ERR_STREAM_CHANGED: c_int = 5410005;

// --- OH_AVCodecBufferFlags (native_avbuffer_info.h) --------------------------

const BUFFER_FLAG_EOS: u32 = 1 << 0;
/// Marks a buffer as a keyframe. Every frame carries this flag in RustDesk's protocol and this
/// module was discarding it, sending every frame as an ordinary one.
const BUFFER_FLAG_SYNC_FRAME: u32 = 1 << 1;

// --- AV_PIXEL_FORMAT (native_avformat.h) -------------------------------------

const AV_PIXEL_FORMAT_NV12: i32 = 2;

/// Mirrors OH_AVCodecBufferAttr from native_avbuffer_info.h.
#[repr(C)]
#[derive(Default, Clone, Copy)]
struct BufferAttr {
    pts: i64,
    size: i32,
    offset: i32,
    flags: u32,
}

extern "C" {
    // Lifecycle.
    fn OH_VideoDecoder_CreateByMime(mime: *const c_char) -> *mut c_void;
    fn OH_VideoDecoder_Destroy(codec: *mut c_void) -> c_int;
    fn OH_VideoDecoder_Configure(codec: *mut c_void, format: *mut c_void) -> c_int;
    fn OH_VideoDecoder_Prepare(codec: *mut c_void) -> c_int;
    fn OH_VideoDecoder_Start(codec: *mut c_void) -> c_int;
    fn OH_VideoDecoder_Stop(codec: *mut c_void) -> c_int;
    fn OH_VideoDecoder_GetOutputDescription(codec: *mut c_void) -> *mut c_void;

    // Synchronous buffer mode.
    fn OH_VideoDecoder_QueryInputBuffer(
        codec: *mut c_void,
        index: *mut u32,
        timeout_us: i64,
    ) -> c_int;
    fn OH_VideoDecoder_GetInputBuffer(codec: *mut c_void, index: u32) -> *mut c_void;
    fn OH_VideoDecoder_PushInputBuffer(codec: *mut c_void, index: u32) -> c_int;
    fn OH_VideoDecoder_QueryOutputBuffer(
        codec: *mut c_void,
        index: *mut u32,
        timeout_us: i64,
    ) -> c_int;
    fn OH_VideoDecoder_GetOutputBuffer(codec: *mut c_void, index: u32) -> *mut c_void;
    fn OH_VideoDecoder_FreeOutputBuffer(codec: *mut c_void, index: u32) -> c_int;

    // Buffers.
    fn OH_AVBuffer_GetAddr(buffer: *mut c_void) -> *mut u8;
    fn OH_AVBuffer_GetCapacity(buffer: *mut c_void) -> i32;
    fn OH_AVBuffer_GetBufferAttr(buffer: *mut c_void, attr: *mut BufferAttr) -> c_int;
    fn OH_AVBuffer_SetBufferAttr(buffer: *mut c_void, attr: *const BufferAttr) -> c_int;

    // Formats.
    fn OH_AVFormat_Create() -> *mut c_void;
    fn OH_AVFormat_Destroy(format: *mut c_void);
    fn OH_AVFormat_SetIntValue(format: *mut c_void, key: *const c_char, value: i32) -> bool;
    fn OH_AVFormat_GetIntValue(format: *mut c_void, key: *const c_char, out: *mut i32) -> bool;

    // Keys and MIME types. These are exported variables rather than macros, so each is read
    // through a reference.
    static OH_AVCODEC_MIMETYPE_VIDEO_AVC: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_HEVC: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_AV1: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_VP9: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_VP8: *const c_char;
    static OH_MD_KEY_WIDTH: *const c_char;
    static OH_MD_KEY_HEIGHT: *const c_char;
    static OH_MD_KEY_PIXEL_FORMAT: *const c_char;
    static OH_MD_KEY_VIDEO_STRIDE: *const c_char;
    static OH_MD_KEY_VIDEO_SLICE_HEIGHT: *const c_char;
    static OH_MD_KEY_VIDEO_PIC_WIDTH: *const c_char;
    static OH_MD_KEY_VIDEO_PIC_HEIGHT: *const c_char;
    static OH_MD_KEY_ENABLE_SYNC_MODE: *const c_char;
}

/// How long to wait for a buffer before giving up on this frame.
///
/// Long enough that a busy codec is not treated as stalled, short enough that a codec which has
/// stopped answering does not wedge the video thread.
const BUFFER_TIMEOUT_US: i64 = 10_000;

/// How long a single query waits before reporting that nothing is ready.
const OUTPUT_POLL_US: i64 = 10_000;

/// How long to keep asking, in total, before accepting that this frame produced no picture.
///
/// Measured on device rather than guessed: the first frame of a 2560x1440 H.265 stream was accepted
/// by the codec and produced nothing within 20ms, which the caller then counted as a decode
/// failure. A hardware decoder parses the parameter sets and fills its pipeline before its first
/// output, and the platform asks for patience via AV_ERR_TRY_AGAIN_LATER rather than returning one.
/// This is the budget for being patient, and it is spent only when there is nothing to show.
const OUTPUT_BUDGET_US: i64 = 300_000;

/// How many frames may be accepted without a picture before that counts as a fault.
///
/// Roughly a second of a 30fps stream, which is far longer than any codec needs to fill its
/// pipeline and short enough that a decoder which genuinely cannot decode is still reported.
const STARTUP_FRAMES: usize = 30;

/// How many times to retry an exhausted input buffer before dropping the frame.
///
/// The retries are bounded by the frame budget rather than by patience: the whole loop is
/// INPUT_RETRIES * BUFFER_TIMEOUT_US, which is 40ms here, so a codec that cannot keep up costs a
/// dropped frame rather than a stalled video thread. Dropping is the right answer for a live
/// desktop -- an older frame is worth less than a current one -- and the drops are logged, so if
/// this turns out to be too aggressive on real hardware the number is one line to change.
const INPUT_RETRIES: usize = 4;

/// How many pictures between log lines about the stream's shape.
///
/// About four seconds of a 30fps stream: often enough to date a change, rarely enough that the log
/// is not a write on the decode thread at the frame rate.
const PICTURE_LOG_INTERVAL: usize = 120;

/// The framebuffer's view onto one decoded picture.
#[derive(Clone, Copy)]
struct Picture {
    width: usize,
    height: usize,
    /// Row stride of the Y plane, in bytes. Not the width: the codec pads rows.
    stride: usize,
    /// Rows in the Y plane, which for a padded buffer exceeds the height.
    slice_height: usize,
}

/// A hardware decoder for one codec, on one stream.
pub struct OhosDecoder {
    format: CodecFormat,
    codec: *mut c_void,
    /// Dimensions the codec was configured with, once the first frame revealed them.
    configured: Option<(usize, usize)>,
    /// What the last output buffer said about its own layout.
    picture: Option<Picture>,
    /// A monotonically increasing timestamp for the frames handed to the codec.
    pts: i64,
    /// Consecutive frames accepted without a picture coming back.
    starving: usize,
    /// Pictures produced so far, so the hot path can log every so often rather than every frame.
    pictures: usize,
}

// The codec pointer is only ever used from the thread that owns this decoder, which is what the
// mutable borrow in every method enforces. Nothing else may touch it.
unsafe impl Send for OhosDecoder {}

impl OhosDecoder {
    /// Whether this module can drive a decoder for this format.
    ///
    /// Every format the platform offers goes through the same path here -- only the MIME type
    /// differs -- so this reports whether the format is one the platform names, not whether the
    /// device has it. The device's own answer comes from common/ohos_capability.rs, and whether a
    /// decoder can actually be created is settled at Configure.
    pub fn try_get(format: CodecFormat) -> Option<CodecFormat> {
        match format {
            CodecFormat::H264
            | CodecFormat::H265
            | CodecFormat::AV1
            | CodecFormat::VP9
            | CodecFormat::VP8 => Some(format),
            CodecFormat::Unknown => None,
        }
    }

    pub fn new(format: CodecFormat) -> ResultType<Self> {
        if Self::try_get(format).is_none() {
            bail!("{format:?} is not a codec this decoder drives");
        }
        // The codec is not created here. See configure(): it needs the frame size, and the size
        // is in the stream rather than in anything the caller can pass.
        Ok(Self {
            format,
            codec: std::ptr::null_mut(),
            configured: None,
            picture: None,
            pts: 0,
            starving: 0,
            pictures: 0,
        })
    }

    /// The MIME type the platform knows this format by.
    fn mime(&self) -> *const c_char {
        unsafe {
            match self.format {
                CodecFormat::H265 => OH_AVCODEC_MIMETYPE_VIDEO_HEVC,
                CodecFormat::AV1 => OH_AVCODEC_MIMETYPE_VIDEO_AV1,
                CodecFormat::VP9 => OH_AVCODEC_MIMETYPE_VIDEO_VP9,
                CodecFormat::VP8 => OH_AVCODEC_MIMETYPE_VIDEO_VP8,
                _ => OH_AVCODEC_MIMETYPE_VIDEO_AVC,
            }
        }
    }

    /// Create and start the codec for a stream of the given size.
    fn configure(&mut self, width: usize, height: usize) -> ResultType<()> {
        log::info!("ohos decoder: configuring {:?} at {}x{}", self.format, width, height);

        let codec = unsafe { OH_VideoDecoder_CreateByMime(self.mime()) };
        if codec.is_null() {
            bail!("the platform has no {:?} decoder (CreateByMime returned null)", self.format);
        }
        // From here the codec must be destroyed however this function ends, and self.codec is
        // only set once everything else has succeeded -- otherwise Drop would destroy a codec the
        // decoder is not actually using.
        let format = unsafe { OH_AVFormat_Create() };
        if format.is_null() {
            unsafe { OH_VideoDecoder_Destroy(codec) };
            bail!("could not create the decoder configuration");
        }

        // Sync mode has to be asked for. The platform's default is asynchronous, and the buffer
        // query API this module drives the codec with is refused in that mode -- every call came
        // back AV_ERR_OPERATE_NOT_PERMIT, which is what "QueryInputBuffer failed (rc=2)" was.
        //
        // The platform documents the three conditions: the codec must have no callback (this module
        // registers none), the buffer query API must be used rather than callbacks (it is), and the
        // key is only read during configuration (it is set here, and only here).
        let filled = unsafe {
            OH_AVFormat_SetIntValue(format, OH_MD_KEY_WIDTH, width as i32)
                && OH_AVFormat_SetIntValue(format, OH_MD_KEY_HEIGHT, height as i32)
                && OH_AVFormat_SetIntValue(format, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12)
                && OH_AVFormat_SetIntValue(format, OH_MD_KEY_ENABLE_SYNC_MODE, 1)
        };
        if !filled {
            unsafe {
                OH_AVFormat_Destroy(format);
                OH_VideoDecoder_Destroy(codec);
            }
            bail!("could not fill in the decoder configuration");
        }

        let rc = unsafe { OH_VideoDecoder_Configure(codec, format) };
        unsafe { OH_AVFormat_Destroy(format) };
        if rc != AV_ERR_OK {
            unsafe { OH_VideoDecoder_Destroy(codec) };
            // Worth naming: a codec that refuses NV12 output can only be driven through a surface,
            // which this module deliberately does not do.
            bail!(
                "Configure failed for {:?} at {}x{} (rc={}); this device may not offer NV12 output",
                self.format, width, height, rc
            );
        }
        for (what, rc) in [
            ("Prepare", unsafe { OH_VideoDecoder_Prepare(codec) }),
            ("Start", unsafe { OH_VideoDecoder_Start(codec) }),
        ] {
            if rc != AV_ERR_OK {
                unsafe { OH_VideoDecoder_Destroy(codec) };
                bail!("{what} failed for {:?} (rc={})", self.format, rc);
            }
        }

        self.codec = codec;
        self.configured = Some((width, height));
        self.picture = None;
        Ok(())
    }

    /// The size to configure with when nothing better is known.
    ///
    /// A desktop this app connects to is far more often 1080p or larger than smaller, and being
    /// wrong is recoverable: the decoder reports the real resolution and is rebuilt. The alternative
    /// -- refusing to start -- would fail a stream that would otherwise work.
    const DEFAULT_SIZE: (usize, usize) = (1920, 1080);

    /// Decode one encoded frame and, if a picture came out, write it into rgb.
    ///
    /// Returns whether a picture was written. More than one picture can come out of a single input
    /// frame while the decoder is catching up, so this drains until the codec has nothing more.
    pub fn decode_into(
        &mut self,
        data: &[u8],
        key: bool,
        pts: i64,
        rgb: &mut ImageRgb,
    ) -> ResultType<bool> {
        if data.is_empty() {
            return Ok(false);
        }
        if self.configured.is_none() {
            // The size is a required part of the configuration, and none is known yet: the decoder
            // is created before it has seen anything. It comes from the stream's own parameter set
            // where this module can read one, and otherwise from a common desktop size.
            //
            // A wrong answer is recoverable rather than fatal: any resolution is accepted, and the
            // real one arrives through the STREAM_CHANGED path in drain() as soon as the codec has
            // read the stream. Refusing to start would fail a stream that would otherwise work.
            let (width, height) = self.frame_size(data).unwrap_or(Self::DEFAULT_SIZE);
            self.configure(width, height)?;
        }

        self.submit(data, key, pts)?;
        self.drain(rgb)
    }

    /// Hand one access unit to the codec.
    fn submit(&mut self, data: &[u8], key: bool, pts: i64) -> ResultType<()> {
        for _ in 0..INPUT_RETRIES {
            let mut index: u32 = 0;
            let rc = unsafe {
                OH_VideoDecoder_QueryInputBuffer(self.codec, &mut index, BUFFER_TIMEOUT_US)
            };
            if rc == AV_ERR_TRY_AGAIN_LATER {
                // The codec is still holding everything it was given. Try again briefly.
                continue;
            }
            if rc != AV_ERR_OK {
                bail!("QueryInputBuffer failed (rc={})", rc);
            }

            let buffer = unsafe { OH_VideoDecoder_GetInputBuffer(self.codec, index) };
            if buffer.is_null() {
                bail!("GetInputBuffer returned null for index {}", index);
            }
            let capacity = unsafe { OH_AVBuffer_GetCapacity(buffer) } as usize;
            if data.len() > capacity {
                log::warn!(
                    "ohos decoder: a frame of {} bytes does not fit the input buffer of {} bytes; dropping it",
                    data.len(),
                    capacity
                );
                return self.discard_input(buffer, index);
            }
            let addr = unsafe { OH_AVBuffer_GetAddr(buffer) };
            if addr.is_null() {
                log::warn!("ohos decoder: input buffer {} has no address; dropping the frame", index);
                return self.discard_input(buffer, index);
            }
            unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), addr, data.len()) };

            // The peer's own timestamp, which the protocol carries on every frame. A counter was
            // used here instead, which at least increased, but the real one is what the encoder
            // ordered its frames by. Falls back to a counter only if the peer sent nothing usable.
            self.pts += 1;
            let attr = BufferAttr {
                pts: if pts > 0 { pts } else { self.pts },
                size: data.len() as i32,
                offset: 0,
                // Marked as a keyframe when it is one. The protocol carries this on every frame and
                // the flag was being dropped, so the codec was left to work it out from the bitstream
                // -- which it can, but it is told here rather than made to guess.
                flags: if key { BUFFER_FLAG_SYNC_FRAME } else { 0 },
            };
            let rc = unsafe { OH_AVBuffer_SetBufferAttr(buffer, &attr) };
            if rc != AV_ERR_OK {
                log::warn!("ohos decoder: could not describe the input buffer (rc={})", rc);
                return self.discard_input(buffer, index);
            }
            let rc = unsafe { OH_VideoDecoder_PushInputBuffer(self.codec, index) };
            if rc != AV_ERR_OK {
                bail!("PushInputBuffer failed (rc={})", rc);
            }
            log::debug!(
                "ohos decoder: pushed {} bytes into input buffer {} (capacity {})",
                data.len(),
                index,
                capacity
            );
            return Ok(());
        }
        log::warn!(
            "ohos decoder: input buffer still unavailable after {} tries; dropping a frame",
            INPUT_RETRIES
        );
        Ok(())
    }

    /// Give an input buffer back without using it.
    ///
    /// The platform has no "return input buffer" call -- an input buffer leaves the pool only when
    /// it is pushed, so a buffer that was queried and then abandoned never comes back. That is what
    /// stalls the stream: the codec runs out of input buffers and `QueryInputBuffer` answers
    /// TRY_AGAIN_LATER for ever, with no error anywhere to say why. Pushing it with a zero-length
    /// description recycles it, so a frame that cannot be submitted costs that frame only.
    fn discard_input(&mut self, buffer: *mut c_void, index: u32) -> ResultType<()> {
        let attr = BufferAttr {
            pts: self.pts,
            size: 0,
            offset: 0,
            flags: 0,
        };
        let described = unsafe { OH_AVBuffer_SetBufferAttr(buffer, &attr) };
        if described != AV_ERR_OK {
            bail!("could not describe the input buffer for recycling (rc={})", described);
        }
        let rc = unsafe { OH_VideoDecoder_PushInputBuffer(self.codec, index) };
        if rc != AV_ERR_OK {
            bail!("PushInputBuffer failed while recycling (rc={})", rc);
        }
        Ok(())
    }

    /// Take whatever pictures the codec is ready to give, and report whether one was written.
    fn drain(&mut self, rgb: &mut ImageRgb) -> ResultType<bool> {
        let mut wrote = false;
        // Wait for the first picture, then take only what is already waiting: the codec has just
        // been given this frame, so the first query is where the decode happens, and anything after
        // it is a backlog that should be taken without further delay.
        // Keep asking until something comes out or the budget runs out. The codec answers
        // AV_ERR_TRY_AGAIN_LATER while it is still working, which is not a failure and must not be
        // passed up as one -- the caller marks a format unsupported after three of those.
        let deadline = std::time::Instant::now() + std::time::Duration::from_micros(OUTPUT_BUDGET_US as u64);
        let mut queries = 0;
        loop {
            let mut index: u32 = 0;
            // Before a picture, wait for one within the budget. After one, take only what is
            // already ready.
            //
            // Getting this wrong is what made the stream run at about three frames a second. The
            // picture for a frame is ready within a few milliseconds, and the loop then went on
            // polling for another until the whole 300ms budget was gone -- on every frame, for a
            // second picture that was not coming. Measured on device: a picture at 41.870, then
            // "nothing after 24 queries" at 42.115, then the next frame. The wait is for the first
            // picture of this frame; the backlog behind it is taken without waiting.
            let this_wait = if wrote {
                0
            } else {
                deadline
                    .saturating_duration_since(std::time::Instant::now())
                    .as_micros()
                    .min(OUTPUT_POLL_US as u128) as i64
            };
            let rc = unsafe { OH_VideoDecoder_QueryOutputBuffer(self.codec, &mut index, this_wait) };
            queries += 1;
            if rc == AV_ERR_TRY_AGAIN_LATER {
                if !wrote && std::time::Instant::now() < deadline {
                    continue;
                }
                if !wrote {
                    log::debug!(
                        "ohos decoder: nothing after {} queries over {}ms",
                        queries,
                        OUTPUT_BUDGET_US / 1000
                    );
                }
                break;
            }
            if rc == AV_ERR_STREAM_CHANGED {
                // The codec has read the stream and is reporting what it actually is. This is the
                // codec working, not failing, and the documented response is to read the new format
                // and carry on -- the platform's own sample does exactly that, with no teardown and
                // no reconfigure. Tearing the decoder down here, as this did, threw away a codec
                // that was one call away from producing a picture, and reported a failure that
                // marked the format unsupported.
                if let Some((width, height)) = self.picture_size_from_description() {
                    log::info!("ohos decoder: the stream is {}x{}", width, height);
                    self.configured = Some((width, height));
                }
                // The layout may have changed with the stream, so whatever was cached is no longer
                // known to describe the pictures that are about to arrive.
                self.picture = None;
                // The picture for this frame may still be on its way; keep waiting for it -- but not
                // past the budget. Only the TRY_AGAIN_LATER arm checks the clock, so a codec that
                // kept reporting the same change would otherwise spin here without end.
                if std::time::Instant::now() >= deadline {
                    break;
                }
                continue;
            }
            if rc != AV_ERR_OK {
                bail!("QueryOutputBuffer failed (rc={})", rc);
            }

            let buffer = unsafe { OH_VideoDecoder_GetOutputBuffer(self.codec, index) };
            if buffer.is_null() {
                // Nothing to free, since there is no buffer. Report rather than spin.
                bail!("GetOutputBuffer returned null for index {}", index);
            }

            // Every path from here must free the buffer, or the codec runs out of output buffers
            // and the stream stops. The work is folded into one result so there is a single place
            // the free happens.
            let result = self.consume(buffer, rgb);
            let freed = unsafe { OH_VideoDecoder_FreeOutputBuffer(self.codec, index) };
            if freed != AV_ERR_OK {
                log::warn!("ohos decoder: FreeOutputBuffer failed (rc={})", freed);
            }
            match result {
                Ok(produced) => wrote |= produced,
                Err(e) => {
                    // One bad picture is not worth the stream. Reported and skipped so the next
                    // frame still gets its chance.
                    log::warn!("ohos decoder: could not use an output buffer: {}", e);
                }
            }
        }
        if wrote {
            self.starving = 0;
            return Ok(true);
        }

        // A decoder that has taken a frame and produced nothing is not necessarily broken: the
        // first frames of a stream fill its pipeline and produce no picture at all, which is
        // normal. The caller does not distinguish that from a failure -- and treats a failure on
        // the first frame as fatal, marking the format unsupported immediately -- so a decoder
        // inside its startup window reports success on the strength of having accepted the frame.
        //
        // Bounded, so a decoder that never produces anything is still reported: after this many
        // frames the silence is a fault rather than a warm-up.
        self.starving += 1;
        if self.starving <= STARTUP_FRAMES {
            log::debug!(
                "ohos decoder: no picture yet (frame {} of {} before this counts as a fault)",
                self.starving,
                STARTUP_FRAMES
            );
            return Ok(true);
        }
        log::warn!(
            "ohos decoder: {} frames accepted without a single picture",
            self.starving
        );
        Ok(false)
    }

    /// Convert one output buffer into rgb.
    fn consume(&mut self, buffer: *mut c_void, rgb: &mut ImageRgb) -> ResultType<bool> {
        let mut attr = BufferAttr::default();
        let rc = unsafe { OH_AVBuffer_GetBufferAttr(buffer, &mut attr) };
        if rc != AV_ERR_OK {
            bail!("could not read the output buffer description (rc={})", rc);
        }
        if attr.flags & BUFFER_FLAG_EOS != 0 || attr.size <= 0 {
            return Ok(false);
        }

        let picture = self.picture()?;
        let addr = unsafe { OH_AVBuffer_GetAddr(buffer) };
        if addr.is_null() {
            bail!("output buffer has no address");
        }
        // The description is the codec's word; the capacity is the buffer's own size. A slice is
        // built from the two below, so they are checked against each other first: a description that
        // claims more than the buffer holds used to be trusted, and reading past the end of a mapped
        // buffer is a fault at best and garbage pixels at worst. The caller frees the buffer either
        // way, so refusing here costs one picture.
        let capacity = unsafe { OH_AVBuffer_GetCapacity(buffer) } as usize;
        let start = attr.offset.max(0) as usize;
        let end = start
            .checked_add(attr.size as usize)
            .ok_or_else(|| hbb_common::anyhow::anyhow!("output buffer description overflows"))?;
        if end > capacity {
            bail!(
                "output buffer description overruns the buffer (offset {} + {} bytes > {} bytes)",
                start,
                attr.size,
                capacity
            );
        }
        // The address is only valid for as long as the buffer is not freed, which is the caller's
        // frame of reference, so the slice must not outlive this call.
        let bytes = unsafe { std::slice::from_raw_parts(addr.add(start), attr.size as usize) };
        self.pictures += 1;
        // Logged every so often rather than per picture. The file logger this build installs writes
        // unbuffered from the calling thread, so a line here is a write on the decode thread at the
        // frame rate -- for information that only changes when the stream does.
        if self.pictures == 1 || self.pictures % PICTURE_LOG_INTERVAL == 0 {
            log::info!(
                "ohos decoder: picture {} is {}x{} (stride {}, slice height {}), {} bytes, flags {:#x}",
                self.pictures,
                picture.width,
                picture.height,
                picture.stride,
                picture.slice_height,
                attr.size,
                attr.flags
            );
        }
        nv12_pack(bytes, &picture, rgb)?;
        Ok(true)
    }

    /// The layout of the pictures this codec produces.
    ///
    /// Read from the codec rather than assumed: the row stride is the framebuffer's business and
    /// is not the width. Every frame is the same shape, so this is asked once per configured codec.
    fn picture(&mut self) -> ResultType<Picture> {
        if let Some(picture) = self.picture {
            return Ok(picture);
        }
        let (width, height) = self
            .configured
            .ok_or_else(|| hbb_common::anyhow::anyhow!("decoder is not configured"))?;

        let description = unsafe { OH_VideoDecoder_GetOutputDescription(self.codec) };
        if description.is_null() {
            bail!("the codec gave no output description");
        }
        let mut stride: i32 = 0;
        let mut slice_height: i32 = 0;
        let mut pic_width: i32 = 0;
        let mut pic_height: i32 = 0;
        let mut pixel_format: i32 = 0;
        unsafe {
            OH_AVFormat_GetIntValue(description, OH_MD_KEY_VIDEO_STRIDE, &mut stride);
            OH_AVFormat_GetIntValue(description, OH_MD_KEY_VIDEO_SLICE_HEIGHT, &mut slice_height);
            OH_AVFormat_GetIntValue(description, OH_MD_KEY_VIDEO_PIC_WIDTH, &mut pic_width);
            OH_AVFormat_GetIntValue(description, OH_MD_KEY_VIDEO_PIC_HEIGHT, &mut pic_height);
            OH_AVFormat_GetIntValue(description, OH_MD_KEY_PIXEL_FORMAT, &mut pixel_format);
            OH_AVFormat_Destroy(description);
        }

        // The description is authoritative about the picture's size, and it is the only place that
        // says so for the formats whose headers this module does not parse. Taking it here means a
        // decoder configured with a guess still produces a correctly shaped picture even if the
        // platform never reports the change -- and if it does report one, this is where the real
        // size came from anyway.
        let width = if pic_width > 0 { pic_width as usize } else { width };
        let height = if pic_height > 0 { pic_height as usize } else { height };
        if (width, height) != self.configured.unwrap_or((width, height)) {
            log::info!(
                "ohos decoder: the stream is {}x{}, not the {}x{} it was configured with",
                width,
                height,
                self.configured.map_or(0, |c| c.0),
                self.configured.map_or(0, |c| c.1)
            );
        }
        // Reporting the format rather than assuming it: NV12 was requested, but a device that
        // cannot give it would otherwise be misread as one that can, and the picture would be
        // garbage with nothing in the log to say why.
        if pixel_format != 0 && pixel_format != AV_PIXEL_FORMAT_NV12 {
            bail!(
                "the decoder is producing pixel format {} rather than NV12, which this module \
                 cannot read; the device may only offer Surface output",
                pixel_format
            );
        }

        // Both keys are optional, and a codec that omits them means 'as configured'.
        let picture = Picture {
            width,
            height,
            stride: if stride > 0 { stride as usize } else { width },
            slice_height: if slice_height > 0 {
                slice_height as usize
            } else {
                height
            },
        };
        log::info!(
            "ohos decoder: {}x{}, stride {}, slice height {}",
            picture.width, picture.height, picture.stride, picture.slice_height
        );
        self.picture = Some(picture);
        Ok(picture)
    }

    /// The decoded picture's size, as the platform reports it.
    ///
    /// Distinct from the configured size: a decoder told 1920x1080 will report whatever the stream
    /// really is here. These are the keys the platform documents for exactly this.
    fn picture_size_from_description(&self) -> Option<(usize, usize)> {
        let description = unsafe { OH_VideoDecoder_GetOutputDescription(self.codec) };
        if description.is_null() {
            return None;
        }
        let mut width: i32 = 0;
        let mut height: i32 = 0;
        unsafe {
            OH_AVFormat_GetIntValue(description, OH_MD_KEY_VIDEO_PIC_WIDTH, &mut width);
            OH_AVFormat_GetIntValue(description, OH_MD_KEY_VIDEO_PIC_HEIGHT, &mut height);
            OH_AVFormat_Destroy(description);
        }
        (width > 0 && height > 0).then_some((width as usize, height as usize))
    }

    /// Throw the codec away so the next frame builds a new one.
    fn reset(&mut self) {
        if !self.codec.is_null() {
            unsafe {
                OH_VideoDecoder_Stop(self.codec);
                OH_VideoDecoder_Destroy(self.codec);
            }
            self.codec = std::ptr::null_mut();
        }
        self.configured = None;
        self.picture = None;
    }

    /// Pull the frame size out of the stream's own parameter set.
    ///
    /// It has to come from the stream: the decoder is configured before it has seen anything, and
    /// nothing in the call chain that creates one knows the peer's resolution.
    fn frame_size(&self, data: &[u8]) -> Option<(usize, usize)> {
        match self.format {
            CodecFormat::H265 => h265::frame_size(data),
            CodecFormat::H264 => h264::frame_size(data),
            // AV1, VP9 and VP8 carry their size in their own headers rather than in a parameter set
            // of this shape, and this parser does not read those. Their decoders are configured from
            // the fallback size below, and the platform reports the real one back if it differs.
            _ => None,
        }
    }
}

impl Drop for OhosDecoder {
    fn drop(&mut self) {
        self.reset();
    }
}

/// Copy one NV12 picture into rgb, packed to the picture's own width.
///
/// NV12 is a full-size Y plane followed by a half-height plane of interleaved U and V, both with
/// the same row stride, which is the framebuffer's and not the width. The copy packs every row to
/// `width` bytes, so everything downstream can index the result as a plain rectangle.
///
/// ### Why the picture is handed on as NV12
///
/// Converting to RGBA here was measured at 33-46ms per frame for a 2560x1440 stream on a desktop
/// CPU -- more than the 33ms a 30fps stream allows, before the two full-size copies that followed
/// it. The picture is therefore handed on as NV12 and converted where it is drawn, at the size it
/// is drawn: a 2560x1440 desktop fitted into a phone's surface covers under a million pixels, so
/// most of a full-size conversion was spent on pixels that were then thrown away.
///
/// Everything that reads `rgb.raw` on this target expects that layout; the conversion itself lives
/// in flutter/ohos/native/src/blit.rs.
fn nv12_pack(data: &[u8], picture: &Picture, rgb: &mut ImageRgb) -> ResultType<()> {
    let (width, height) = (picture.width, picture.height);
    let stride = picture.stride;
    if width == 0 || height == 0 || width % 2 != 0 || height % 2 != 0 {
        bail!(
            "decoded picture is {}x{}, which is not a chroma-subsampled size",
            width,
            height
        );
    }
    // The chroma plane starts after the luma plane padded to the slice height, and holds one row
    // per two luma rows at the same stride.
    let chroma_start = stride * picture.slice_height;
    let needed = chroma_start + (height / 2) * stride;
    if data.len() < needed {
        bail!(
            "decoded picture is {} bytes but {}x{} with stride {} needs {}",
            data.len(),
            width,
            height,
            stride,
            needed
        );
    }

    if rgb.w != width || rgb.h != height {
        rgb.w = width;
        rgb.h = height;
    }
    let luma_len = width * height;
    rgb.raw.resize(luma_len + luma_len / 2, 0);

    let out = rgb.raw.as_mut_slice();
    for row in 0..height {
        let src = row * stride;
        let dst = row * width;
        out[dst..dst + width].copy_from_slice(&data[src..src + width]);
    }
    // One chroma row serves two luma rows, and holds one interleaved pair per picture column.
    for row in 0..height / 2 {
        let src = chroma_start + row * stride;
        let dst = luma_len + row * width;
        out[dst..dst + width].copy_from_slice(&data[src..src + width]);
    }
    Ok(())
}

/// Reading a frame's dimensions out of the bitstream.
///
/// Both parsers do the same two things: walk the Annex-B start codes to find the parameter set, and
/// read a handful of fields out of it. Only the fields needed for the size are read, so most of
/// each syntax structure is stepped over rather than interpreted.
mod bitreader {
    /// Reads the variable-length codes the H.26x parameter sets are written in.
    pub struct BitReader<'a> {
        data: &'a [u8],
        /// Position in bits from the start of the data.
        pos: usize,
    }

    impl<'a> BitReader<'a> {
        pub fn new(data: &'a [u8]) -> Self {
            Self { data, pos: 0 }
        }

        pub fn bit(&mut self) -> Option<u32> {
            let byte = self.data.get(self.pos / 8)?;
            let bit = (byte >> (7 - (self.pos % 8))) & 1;
            self.pos += 1;
            Some(bit as u32)
        }

        pub fn bits(&mut self, count: usize) -> Option<u32> {
            let mut value = 0u32;
            for _ in 0..count {
                value = (value << 1) | self.bit()?;
            }
            Some(value)
        }

        /// Step over syntax this parser has no use for.
        pub fn skip(&mut self, count: usize) {
            self.pos += count;
        }

        /// Unsigned exponential-Golomb, whose length is encoded in the leading zeros.
        pub fn ue(&mut self) -> Option<u32> {
            let mut zeros = 0usize;
            while self.bit()? == 0 {
                zeros += 1;
                if zeros > 32 {
                    return None;
                }
            }
            if zeros == 0 {
                return Some(0);
            }
            Some((1u32 << zeros) - 1 + self.bits(zeros)?)
        }

        /// Signed exponential-Golomb, which maps the unsigned code onto a signed value.
        pub fn se(&mut self) -> Option<i32> {
            let value = self.ue()?;
            let half = (value as i32 + 1) / 2;
            Some(if value % 2 == 0 { -half } else { half })
        }
    }
}

/// Splits an Annex-B byte stream into its NAL units, as (header byte, whole unit).
fn nal_units(data: &[u8]) -> Vec<(u8, &[u8])> {
    let mut starts: Vec<(usize, usize)> = Vec::new();
    let mut i = 0;
    while i + 2 < data.len() {
        if data[i] == 0 && data[i + 1] == 0 {
            if data[i + 2] == 1 {
                starts.push((i, 3));
                i += 3;
                continue;
            }
            if i + 3 < data.len() && data[i + 2] == 0 && data[i + 3] == 1 {
                starts.push((i, 4));
                i += 4;
                continue;
            }
        }
        i += 1;
    }

    let mut units = Vec::new();
    for (n, (start, prefix)) in starts.iter().enumerate() {
        let body_start = start + prefix;
        let body_end = starts.get(n + 1).map_or(data.len(), |(next, _)| *next);
        if body_start >= body_end {
            continue;
        }
        let body = &data[body_start..body_end];
        units.push((body[0], body));
    }
    units
}

/// Undo the emulation-prevention bytes, which exist to keep start codes out of the payload.
fn unescape(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len());
    let mut zeros = 0;
    for &byte in data {
        if zeros >= 2 && byte == 3 {
            zeros = 0;
            continue;
        }
        if byte == 0 {
            zeros += 1;
        } else {
            zeros = 0;
        }
        out.push(byte);
    }
    out
}

/// H.264, whose parameter set is NAL type 7 (SPS).
mod h264 {
    use super::bitreader::BitReader;
    use super::{nal_units, unescape};

    /// Profiles that carry the extra chroma and scaling fields before the size.
    const HIGH_PROFILES: [u8; 13] = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135];

    pub fn frame_size(data: &[u8]) -> Option<(usize, usize)> {
        for (kind, body) in nal_units(data) {
            // The NAL header is one byte: forbidden_zero(1) nal_ref_idc(2) nal_unit_type(5).
            if kind & 0x1f != 7 {
                continue;
            }
            if let Some(size) = parse(body) {
                return Some(size);
            }
        }
        None
    }

    fn parse(nal: &[u8]) -> Option<(usize, usize)> {
        if nal.len() < 4 {
            return None;
        }
        let rbsp = unescape(&nal[1..]);
        let mut r = BitReader::new(&rbsp);

        let profile_idc = r.bits(8)? as u8;
        r.skip(8); // constraint flags and reserved bits
        r.skip(8); // level_idc
        r.ue()?; // seq_parameter_set_id

        if HIGH_PROFILES.contains(&profile_idc) {
            let chroma_format_idc = r.ue()?;
            if chroma_format_idc == 3 {
                r.skip(1); // separate_colour_plane_flag
            }
            r.ue()?; // bit_depth_luma_minus8
            r.ue()?; // bit_depth_chroma_minus8
            r.skip(1); // qpprime_y_zero_transform_bypass_flag
            if r.bit()? == 1 {
                // seq_scaling_matrix_present_flag. The lists are variable-length and this parser
                // has no use for them, so it cannot safely step over them.
                return None;
            }
        }

        r.ue()?; // log2_max_frame_num_minus4
        let pic_order_cnt_type = r.ue()?;
        if pic_order_cnt_type == 0 {
            r.ue()?; // log2_max_pic_order_cnt_lsb_minus4
        } else if pic_order_cnt_type == 1 {
            r.skip(1); // delta_pic_order_always_zero_flag
            r.se()?; // offset_for_non_ref_pic
            r.se()?; // offset_for_top_to_bottom_field
            let cycle = r.ue()?;
            for _ in 0..cycle {
                r.se()?;
            }
        }

        r.ue()?; // max_num_ref_frames
        r.skip(1); // gaps_in_frame_num_value_allowed_flag

        let width_in_mbs = r.ue()? + 1;
        let height_in_map_units = r.ue()? + 1;
        let frame_mbs_only = r.bit()?;
        if frame_mbs_only == 0 {
            r.skip(1); // mb_adaptive_frame_field_flag
        }
        r.skip(1); // direct_8x8_inference_flag

        let (mut crop_left, mut crop_right, mut crop_top, mut crop_bottom) = (0u32, 0u32, 0u32, 0u32);
        if r.bit()? == 1 {
            crop_left = r.ue()?;
            crop_right = r.ue()?;
            crop_top = r.ue()?;
            crop_bottom = r.ue()?;
        }

        // The size is in macroblocks, and the cropping window trims the padded result. Chroma is
        // subsampled 4:2:0, so the cropping units are halved.
        let width = (width_in_mbs as usize).checked_mul(16)?
            .checked_sub((crop_left + crop_right) as usize * 2)?;
        let height = ((2 - frame_mbs_only) as usize)
            .checked_mul(height_in_map_units as usize)?
            .checked_mul(16)?
            .checked_sub((crop_top + crop_bottom) as usize * 2)?;
        if width == 0 || height == 0 {
            return None;
        }
        Some((width, height))
    }
}

/// H.265, whose parameter set is NAL type 33 (SPS).
mod h265 {
    use super::bitreader::BitReader;
    use super::{nal_units, unescape};

    pub fn frame_size(data: &[u8]) -> Option<(usize, usize)> {
        for (kind, body) in nal_units(data) {
            // The NAL header is two bytes: forbidden(1) type(6) layer_id(6) tid(3).
            if (kind >> 1) & 0x3f != 33 {
                continue;
            }
            if let Some(size) = parse(body) {
                return Some(size);
            }
        }
        None
    }

    fn parse(nal: &[u8]) -> Option<(usize, usize)> {
        if nal.len() < 4 {
            return None;
        }
        let rbsp = unescape(&nal[2..]);
        let mut r = BitReader::new(&rbsp);

        r.skip(4); // sps_video_parameter_set_id
        let max_sub_layers = r.bits(3)?;
        r.skip(1); // sps_temporal_id_nesting_flag

        skip_profile_tier_level(&mut r, max_sub_layers)?;

        r.ue()?; // sps_seq_parameter_set_id
        let chroma_format_idc = r.ue()?;
        if chroma_format_idc == 3 {
            r.skip(1); // separate_colour_plane_flag
        }
        // Unlike H.264 these are the sizes directly, before any cropping.
        let width = r.ue()? as usize;
        let height = r.ue()? as usize;

        // 4:2:0 crops in units of two, 4:2:2 in twos horizontally only, 4:4:4 not at all.
        let (sub_width_c, sub_height_c) = match chroma_format_idc {
            1 => (2usize, 2usize),
            2 => (2, 1),
            _ => (1, 1),
        };
        let (mut left, mut right, mut top, mut bottom) = (0usize, 0usize, 0usize, 0usize);
        if r.bit()? == 1 {
            left = r.ue()? as usize;
            right = r.ue()? as usize;
            top = r.ue()? as usize;
            bottom = r.ue()? as usize;
        }

        let width = width.checked_sub((left + right) * sub_width_c)?;
        let height = height.checked_sub((top + bottom) * sub_height_c)?;
        if width == 0 || height == 0 {
            return None;
        }
        Some((width, height))
    }

    /// Step over the profile/tier/level block, whose length depends on how many sub-layers the
    /// stream declares.
    fn skip_profile_tier_level(r: &mut BitReader, max_sub_layers_minus1: u32) -> Option<()> {
        r.skip(2); // general_profile_space
        r.skip(1); // general_tier_flag
        r.skip(5); // general_profile_idc
        r.skip(32); // general_profile_compatibility_flag
        r.skip(4); // the four source and identity flags
        r.skip(44); // general_reserved_zero_44bits
        r.skip(8); // general_level_idc

        let mut profile_present = [false; 8];
        let mut level_present = [false; 8];
        for i in 0..max_sub_layers_minus1 as usize {
            profile_present[i] = r.bit()? == 1;
            level_present[i] = r.bit()? == 1;
        }
        if max_sub_layers_minus1 > 0 {
            // Reserved bits, two per remaining sub-layer up to eight.
            for _ in max_sub_layers_minus1..8 {
                r.skip(2);
            }
        }
        for i in 0..max_sub_layers_minus1 as usize {
            if profile_present[i] {
                r.skip(88);
            }
            if level_present[i] {
                r.skip(8);
            }
        }
        Some(())
    }
}
