//! What this device can actually decode.
//!
//! The rest of the codebase decides this from build-time features: if vpx was linked, VP9 is
//! available; if the hardware backend compiled, H.264 is. That works where the formats are a
//! property of the binary. On HarmonyOS they are a property of the DEVICE -- the platform decoder
//! is reached through a MIME type and answers for itself -- so the question has to be asked at
//! runtime.
//!
//! The platform documents both halves of that answer, in AVCodec支持的格式:
//!
//!   > 通过MIME类型创建解码器时，如果系统平台支持硬件解码，系统平台会优先创建硬件解码器实例；
//!   > 如果系统平台不支持或者硬件解码器资源不足时，系统平台会创建软件解码器实例；
//!   > 如果系统平台无对应解码能力，会创建解码器实例失败。
//!
//! So a MIME type is supported if a capability instance exists for it, and that single query covers
//! hardware and software both. Decoding is not a list of formats this port does or does not link.

use std::os::raw::{c_char, c_void};

use hbb_common::log;

use crate::CodecFormat;

/// Whether a capability is a hardware one. Only used for logging: both kinds decode.
const AVCODEC_CATEGORY_HARDWARE: i32 = 0;
const AVCODEC_CATEGORY_SOFTWARE: i32 = 1;

extern "C" {
    fn OH_AVCodec_GetCapability(mime: *const c_char, is_encoder: bool) -> *mut c_void;
    fn OH_AVCodec_GetCapabilityByCategory(
        mime: *const c_char,
        is_encoder: bool,
        category: i32,
    ) -> *mut c_void;
    fn OH_AVCapability_GetName(capability: *mut c_void) -> *const c_char;

    static OH_AVCODEC_MIMETYPE_VIDEO_AVC: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_HEVC: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_AV1: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_VP9: *const c_char;
    static OH_AVCODEC_MIMETYPE_VIDEO_VP8: *const c_char;
}

fn mime_of(format: CodecFormat) -> *const c_char {
    unsafe {
        match format {
            CodecFormat::H264 => OH_AVCODEC_MIMETYPE_VIDEO_AVC,
            CodecFormat::H265 => OH_AVCODEC_MIMETYPE_VIDEO_HEVC,
            CodecFormat::AV1 => OH_AVCODEC_MIMETYPE_VIDEO_AV1,
            CodecFormat::VP9 => OH_AVCODEC_MIMETYPE_VIDEO_VP9,
            CodecFormat::VP8 => OH_AVCODEC_MIMETYPE_VIDEO_VP8,
            CodecFormat::Unknown => std::ptr::null(),
        }
    }
}

/// Whether the device can decode this format at all.
pub fn is_supported(format: CodecFormat) -> bool {
    let mime = mime_of(format);
    if mime.is_null() {
        return false;
    }
    let capability = unsafe { OH_AVCodec_GetCapability(mime, false) };
    !capability.is_null()
}

/// Whether the device has a hardware decoder of this format specifically.
pub fn has_hardware(format: CodecFormat) -> bool {
    let mime = mime_of(format);
    if mime.is_null() {
        return false;
    }
    let capability =
        unsafe { OH_AVCodec_GetCapabilityByCategory(mime, false, AVCODEC_CATEGORY_HARDWARE) };
    !capability.is_null()
}

/// Whether the device has a software decoder of this format specifically.
pub fn has_software(format: CodecFormat) -> bool {
    let mime = mime_of(format);
    if mime.is_null() {
        return false;
    }
    let capability =
        unsafe { OH_AVCodec_GetCapabilityByCategory(mime, false, AVCODEC_CATEGORY_SOFTWARE) };
    !capability.is_null()
}

/// The decoder the platform would create for this format, by name, for the log.
pub fn decoder_name(format: CodecFormat) -> String {
    let mime = mime_of(format);
    if mime.is_null() {
        return String::new();
    }
    let capability = unsafe { OH_AVCodec_GetCapability(mime, false) };
    if capability.is_null() {
        return String::new();
    }
    let name = unsafe { OH_AVCapability_GetName(capability) };
    if name.is_null() {
        return String::new();
    }
    unsafe { std::ffi::CStr::from_ptr(name) }
        .to_string_lossy()
        .into_owned()
}

/// Log what this device offers, exactly once per process.
///
/// Called from the negotiation, which runs on every stream and on every reconnect; the answer
/// cannot change while the app is running, so it is worth one line rather than one per session.
pub fn log_capabilities_once() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(log_capabilities);
}

/// Log what this device offers.
///
/// Worth having in the log rather than only in the negotiation: when a stream arrives in a format
/// the device cannot decode, this is the line that says whether the device never had it or whether
/// the negotiation asked for the wrong one.
pub fn log_capabilities() {
    for format in [
        CodecFormat::H264,
        CodecFormat::H265,
        CodecFormat::AV1,
        CodecFormat::VP9,
        CodecFormat::VP8,
    ] {
        if !is_supported(format) {
            log::info!("ohos video: {format:?} is not supported by this device");
            continue;
        }
        let name = decoder_name(format);
        log::info!(
            "ohos video: {format:?} -> \"{name}\" (hardware: {}, software: {})",
            has_hardware(format),
            has_software(format)
        );
    }
}
