// RD远控 - HarmonyOS 远程桌面客户端
// Copyright (C) 2026 wenbin
// SPDX-License-Identifier: AGPL-3.0
//! Renders the core's decoded frames into the HarmonyOS surface an XComponent provides.
//!
//! Why this exists rather than an ArkTS-side image: ArkUI's `PixelMap` has no way to signal that
//! its contents were changed, so mutating one in place does not redraw, and building a new one
//! per frame costs a full `width * height * 4` allocation -- about 8 MB per frame at 1080p. An
//! XComponent hands out a surface instead, and the frame is written straight into the buffer
//! behind it. That is also the route the reference HarmonyOS client takes.
//!
//! The whole loop lives here rather than in ArkTS: ArkTS attaches the surface and asks for the
//! stream to start, and from then on frames go from the core to the screen without crossing the
//! N-API boundary at all.
//!
//! ### Buffer contract
//!
//! A surface buffer's `stride` is a multiple the graphics stack chooses and is not necessarily
//! `width * 4`, so rows are copied one at a time into the buffer rather than as a single block.
//! Assuming otherwise shears the image.
//!
//! Every requested buffer must be flushed or the surface stalls, and the fence returned by the
//! request has to be handed back on flush. A failure between the two would leave the buffer
//! outstanding forever, so the copy and the flush are kept adjacent with no early return between
//! them.

use std::os::raw::{c_int, c_void};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use crate::blit::{self, ViewRect};

/// `NativeWindowOperation::SET_FORMAT`: SET_BUFFER_GEOMETRY, GET_BUFFER_GEOMETRY, GET_FORMAT, then
/// this.
const SET_FORMAT: c_int = 3;
/// `NATIVEBUFFER_PIXEL_FMT_RGBA_8888`, counted from `CLUT8 = 0` in buffer_common.h.
const PIXEL_FMT_RGBA_8888: c_int = 12;

/// How long to wait between polls when the core has no new frame. Frames arrive at the video
/// stream's rate, so this only bounds the latency of noticing one.
const POLL_INTERVAL: Duration = Duration::from_millis(4);

/// The longest the loop will wait between polls once it has been idle for a while.
///
/// Four milliseconds is right for a live picture: the frame it is waiting for may be due now, and
/// anything slower is visible as lag. But the loop also runs while nothing is arriving at all -- a
/// peer whose desktop is idle sends nothing, and this thread then woke 250 times a second to find
/// an empty queue for minutes at a time. On a phone that is a core kept warm for no picture.
///
/// So the wait backs off while the queue stays empty. The first empty poll still waits 4ms, which
/// is what matters: a stream that is running never waits longer than one frame. Only a poll that
/// finds nothing after an earlier empty poll doubles, so the ramp starts one frame in, not at
/// connect.
const POLL_MAX: Duration = Duration::from_millis(32);

/// How often the render loop re-reads which display the core is filling.
///
/// A switch already costs the peer a re-capture, so this only has to be fast enough not to be the
/// thing the user notices -- and asking every four milliseconds was a lock, an allocation and a map
/// lookup a few hundred times a second for an answer that almost never changes.
const DISPLAY_CHECK_INTERVAL: Duration = Duration::from_millis(200);

// mmap(2) arguments, for the fallback path that maps the surface buffer itself.
const PROT_READ: c_int = 1;
const PROT_WRITE: c_int = 2;
const MAP_SHARED: c_int = 1;
/// What mmap returns on failure, and what errno is set alongside.
const MAP_FAILED: *mut c_void = usize::MAX as *mut c_void;

// Field types follow native_window/external_window.h exactly rather than approximately. Both
// structs are passed by value across the FFI boundary, so a mismatch is an ABI mismatch, not a
// narrowing warning.
#[repr(C)]
struct Rect {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
}

/// Dirty region handed to lock/flush. A null `rects` means "the whole buffer changed", which is
/// what a video frame always is.
#[repr(C)]
struct Region {
    rects: *mut Rect,
    rect_number: i32,
}

/// Mirrors `BufferHandle` from native_window/buffer_handle.h. Only the leading fields are read;
/// the trailing flexible array is deliberately omitted, and the struct is only ever used through
/// a pointer the graphics stack owns.
#[repr(C)]
struct BufferHandle {
    fd: c_int,
    width: c_int,
    stride: c_int,
    height: c_int,
    size: c_int,
    format: c_int,
    usage: u64,
    vir_addr: *mut c_void,
    key: c_int,
    phy_addr: u64,
    reserve_fds: u32,
    reserve_ints: u32,
}

extern "C" {
    fn OH_NativeWindow_CreateNativeWindowFromSurfaceId(
        surface_id: u64,
        window: *mut *mut c_void,
    ) -> c_int;
    fn OH_NativeWindow_NativeWindowHandleOpt(window: *mut c_void, code: c_int, ...) -> c_int;
    fn OH_NativeWindow_GetBufferHandleFromNative(buffer: *mut c_void) -> *mut BufferHandle;
    // Two ways to obtain a surface buffer this code can write into from the CPU.
    //
    // LockBuffer is the modern one, purpose-built for it: the header says the pair "supports
    // rendering images directly through memory read and write on the CPU".
    fn OH_NativeWindow_LockBuffer(
        window: *mut c_void,
        region: Region,
        buffer: *mut *mut c_void,
    ) -> c_int;
    fn OH_NativeWindow_UnlockAndFlushBuffer(window: *mut c_void) -> c_int;
    // RequestBuffer is the older one and does NOT map the buffer: its handle comes back with a null
    // virAddr, which is what "buffer has no mapped address" was. The platform's NativeWindow guide
    // shows the caller mapping it with mmap, writing, then unmapping -- the one complete worked
    // example of this task -- so it is kept as the fallback rather than assumed equivalent.
    fn OH_NativeWindow_NativeWindowRequestBuffer(
        window: *mut c_void,
        buffer: *mut *mut c_void,
        fence_fd: *mut c_int,
    ) -> c_int;
    fn OH_NativeWindow_NativeWindowFlushBuffer(
        window: *mut c_void,
        buffer: *mut c_void,
        fence_fd: c_int,
        region: Region,
    ) -> c_int;
    fn mmap(
        addr: *mut c_void,
        length: usize,
        prot: c_int,
        flags: c_int,
        fd: c_int,
        offset: i64,
    ) -> *mut c_void;
    fn munmap(addr: *mut c_void, length: usize) -> c_int;
    // OH_NativeWindow_NativeObjectReference/_Unreference are deliberately absent: they manage the
    // *window*'s reference count against a concurrent XComponent teardown, and this code keeps the
    // window alive itself, holding it from attach to detach.
    fn OH_NativeWindow_DestroyNativeWindow(window: *mut c_void) -> c_int;
}

/// What the render thread is drawing and where.
struct RenderTarget {
    /// `OHNativeWindow *`, owned by this struct until `detach`.
    window: *mut c_void,
    /// Whether the buffer format has been asked for already, so it is not asked for every frame.
    format_set: bool,
    session_id: String,
    display: usize,
}

// The raw window pointer is only ever used from the render thread, and the Mutex below is what
// enforces that. Nothing else may touch it.
unsafe impl Send for RenderTarget {}

lazy_static::lazy_static! {
    static ref TARGET: Mutex<Option<RenderTarget>> = Mutex::new(None);
}

static RENDERING: AtomicBool = AtomicBool::new(false);

/// How the desktop is fitted into the surface.
///
/// Three answers to the same question, because a phone screen and a desktop are different shapes
/// and there is no single right way to reconcile them: letterbox keeps the whole desktop and
/// leaves margins, fill uses the whole screen and cuts the overflow, and one-to-one shows the
/// desktop's own pixels and lets the edges fall outside.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum DisplayMode {
    /// The whole desktop, scaled to fit, centred. The default.
    Fit,
    /// The whole screen, scaled to cover, centred, with the overflow cropped.
    Fill,
    /// The desktop's own pixels, centred, with whatever does not fit falling outside.
    Original,
    /// A scale the user chose, centred. The original client's "scale custom".
    Custom,
}

static DISPLAY_MODE: AtomicUsize = AtomicUsize::new(DisplayMode::Fit as usize);

/// The user's scale for `DisplayMode::Custom`, as a percentage. 100 is one to one.
static DISPLAY_SCALE_PERCENT: AtomicUsize = AtomicUsize::new(100);

/// Pan of the custom-zoomed desktop in surface pixels, as signed x and y.
///
/// The picture is centred and this shifts the visible window over it so that a trackpad user can
/// walk to the edge of a zoomed desktop and keep going. It is ignored outside the custom mode:
/// the other modes are shapes fitted to the screen and have nothing to pan.
static DISPLAY_PAN_X: AtomicUsize = AtomicUsize::new(0);
static DISPLAY_PAN_Y: AtomicUsize = AtomicUsize::new(0);

/// Shift the visible window over the zoomed desktop by this many surface pixels.
pub fn set_display_pan(x: i32, y: i32) {
    DISPLAY_PAN_X.store(x as isize as usize, Ordering::SeqCst);
    DISPLAY_PAN_Y.store(y as isize as usize, Ordering::SeqCst);
}

fn display_pan() -> (i32, i32) {
    if display_mode() != DisplayMode::Custom {
        return (0, 0);
    }
    (
        DISPLAY_PAN_X.load(Ordering::SeqCst) as isize as i32,
        DISPLAY_PAN_Y.load(Ordering::SeqCst) as isize as i32,
    )
}

/// Set how the desktop is fitted. Takes effect on the next frame.
pub fn set_display_mode(mode: usize) {
    DISPLAY_MODE.store(mode.min(3), Ordering::SeqCst);
    if display_mode() != DisplayMode::Custom {
        DISPLAY_PAN_X.store(0, Ordering::SeqCst);
        DISPLAY_PAN_Y.store(0, Ordering::SeqCst);
    }
}

/// The scale, as a percentage of one to one, that the last drawn frame was converted at.
///
/// The front end needs one fact it cannot see otherwise: whether what is on screen was drawn with
/// the scale it just asked for. A pinch is previewed by stretching the frame that is already there
/// -- a compositor transform, which costs nothing -- and the stretch has to come off when a frame at
/// the new scale arrives. One update earlier and the picture snaps back to the old size for a
/// moment before jumping to the new one, which is the "it bounces when I let go" report.
static DRAWN_PERCENT: AtomicUsize = AtomicUsize::new(0);

/// The scale the last drawn frame used, as a percentage.
pub fn drawn_scale_percent() -> usize {
    DRAWN_PERCENT.load(Ordering::SeqCst)
}

/// The last picture handed to the surface, kept so a scale change can be drawn again at once.
///
/// Without it a new scale only appears when the peer sends its next frame, and a desktop that is
/// sitting still sends none: the pinch would be shown stretched for a round trip and then snap
/// sharp. Keeping one frame means the renderer can convert the picture it already has, which costs
/// one blit and no network at all.
struct CachedFrame {
    data: Vec<u8>,
    width: usize,
    height: usize,
}

lazy_static::lazy_static! {
    static ref LAST_FRAME: Mutex<Option<CachedFrame>> = Mutex::new(None);
}

/// Draw the cached picture again, if there is one. Used when the scale or the fit changed.
fn redraw_cached() -> bool {
    let guard = match LAST_FRAME.lock() {
        Ok(g) => g,
        Err(_) => return false,
    };
    match guard.as_ref() {
        Some(frame) => match draw(&frame.data, frame.width, frame.height) {
            Ok(()) => {
                DRAWN_PERCENT.store(DISPLAY_SCALE_PERCENT.load(Ordering::SeqCst), Ordering::SeqCst);
                true
            }
            Err(e) => {
                log::warn!("video redraw failed: {}", e);
                false
            }
        },
        None => false,
    }
}

/// Set the scale used by `DisplayMode::Custom`, as a percentage.
pub fn set_display_scale(percent: usize) {
    // Clamped rather than trusted: a zero or a wild value would divide the picture away, and the
    // original client's own range is what these numbers come from.
    DISPLAY_SCALE_PERCENT.store(percent.clamp(10, 400), Ordering::SeqCst);
}

/// How the desktop is currently fitted.
fn display_mode() -> DisplayMode {
    match DISPLAY_MODE.load(Ordering::SeqCst) {
        1 => DisplayMode::Fill,
        2 => DisplayMode::Original,
        3 => DisplayMode::Custom,
        _ => DisplayMode::Fit,
    }
}

/// Whether a surface has been attached and not yet detached.
pub fn is_attached() -> bool {
    TARGET.lock().map(|t| t.is_some()).unwrap_or(false)
}

/// Attach the surface an XComponent handed out.
///
/// `surface_id` is the decimal string ArkTS gets from `XComponentController.getXComponentSurfaceId()`,
/// not a raw number, because that is the only form ArkUI exposes. Returns an empty string on
/// success or a message describing the failure.
pub fn attach(surface_id: &str) -> String {
    let id: u64 = match surface_id.trim().parse() {
        Ok(v) => v,
        Err(_) => return format!("surfaceId is not a number: {:?}", surface_id),
    };
    if id == 0 {
        return "surfaceId is zero".to_owned();
    }
    let mut guard = match TARGET.lock() {
        Ok(g) => g,
        Err(_) => return "render target lock poisoned".to_owned(),
    };
    // A second attach without a detach would leak the first window. Taken out here but destroyed
    // after the lock is released: the destroy is a graphics call, and the render thread is waiting
    // for this same lock to draw.
    let replaced = guard.take();
    let mut window: *mut c_void = std::ptr::null_mut();
    let rc = unsafe { OH_NativeWindow_CreateNativeWindowFromSurfaceId(id, &mut window) };
    if rc != 0 || window.is_null() {
        return format!("CreateNativeWindowFromSurfaceId failed: rc={}", rc);
    }
    *guard = Some(RenderTarget {
        window,
        format_set: false,
        session_id: String::new(),
        display: 0,
    });
    drop(guard);
    if let Some(old) = replaced {
        destroy_window(old.window);
    }
    // Whatever a deferred detach was waiting to destroy is the window just taken above; leaving the
    // flag raised would make the render thread destroy this new one on its next pass.
    DESTROY_PENDING.store(false, Ordering::SeqCst);
    String::new()
}

/// Whether a window is waiting to be destroyed because the render thread had the lock.
///
/// `detach` runs on the UI thread and the render thread holds the same lock for the length of a
/// frame -- which includes a call into the graphics stack that can wait for a buffer to come back.
/// Waiting for that on the UI thread is how a rotation or a page exit turns into a freeze, so the
/// destroy is handed to whoever holds the lock when it is free. Losing one window for a moment is
/// survivable; blocking the UI thread is not.
static DESTROY_PENDING: AtomicBool = AtomicBool::new(false);

/// Destroy a window's native handle. Never called with the target lock held.
fn destroy_window(window: *mut c_void) {
    if !window.is_null() {
        unsafe { OH_NativeWindow_DestroyNativeWindow(window) };
    }
}

/// How the last frame's time split between the three phases that make it up.
///
/// The pixel loop is what an optimisation would normally look at, and it is not necessarily where
/// the time goes: locking a graphics buffer and handing it back to the compositor are calls into the
/// platform, and on this device they can cost more than the conversion inside them. Logged apart so
/// the next attempt is aimed at the part that actually costs.
static PHASE_ACQUIRE_US: AtomicUsize = AtomicUsize::new(0);
static PHASE_WRITE_US: AtomicUsize = AtomicUsize::new(0);
static PHASE_RELEASE_US: AtomicUsize = AtomicUsize::new(0);

/// The last frame's split, in microseconds.
fn last_phases() -> (usize, usize, usize) {
    (
        PHASE_ACQUIRE_US.load(Ordering::SeqCst),
        PHASE_WRITE_US.load(Ordering::SeqCst),
        PHASE_RELEASE_US.load(Ordering::SeqCst),
    )
}

/// The surface buffer's size in pixels, as of the last frame that was written into it.
///
/// Recorded rather than asked for: the size only exists once a buffer has been locked, and asking
/// again just to log it would lock one more buffer per log line.
static SURFACE_W: AtomicUsize = AtomicUsize::new(0);
static SURFACE_H: AtomicUsize = AtomicUsize::new(0);

/// The last known surface buffer size, or zeros before the first frame.
fn surf_size() -> (usize, usize) {
    (
        SURFACE_W.load(Ordering::SeqCst),
        SURFACE_H.load(Ordering::SeqCst),
    )
}

/// Take the current target out, if the lock is free right now.
fn try_take_target() -> Option<RenderTarget> {
    match TARGET.try_lock() {
        Ok(mut guard) => guard.take(),
        Err(_) => None,
    }
}

/// Do a deferred destroy if one is outstanding and the lock happens to be free.
fn service_pending_destroy() {
    if !DESTROY_PENDING.swap(false, Ordering::SeqCst) {
        return;
    }
    match try_take_target() {
        Some(target) => destroy_window(target.window),
        // Still busy: leave it for the next call. The render thread calls this once more on its way
        // out, which is the last moment anybody can.
        None => DESTROY_PENDING.store(true, Ordering::SeqCst),
    }
}

/// Release the surface. Safe to call when nothing is attached.
pub fn detach() {
    stop();
    // Raised before the attempt, so a render thread that is finishing right now still sees it.
    DESTROY_PENDING.store(true, Ordering::SeqCst);
    match try_take_target() {
        Some(target) => {
            DESTROY_PENDING.store(false, Ordering::SeqCst);
            destroy_window(target.window);
        }
        None => {
            log::info!("video: surface release deferred to the render thread");
        }
    }
    // The cached picture and the drawn-scale marker belong to the session that just ended. Leaving
    // them set made the next session believe a frame had already been drawn (firstFrame -> true at
    // once, the "connecting" cover gone) and let a scale/pan redraw put the PREVIOUS desktop back
    // on the new surface -- the "every connection opens showing the last session's final picture"
    // report. Clear both here, the single point where a session is torn down.
    DRAWN_PERCENT.store(0, Ordering::SeqCst);
    if let Ok(mut cache) = LAST_FRAME.lock() {
        *cache = None;
    }
}

/// Render `session_id`'s display into the attached surface until [`stop`] is called.
///
/// Returns an empty string on success. The thread polls the core rather than being pushed to:
/// the core has no hook to call into ArkTS, and a frame is a large buffer that should not be
/// copied through the N-API boundary per frame.
pub fn start(session_id: String, display: usize) -> String {
    if !is_attached() {
        return "no surface attached".to_owned();
    }
    if RENDERING.swap(true, Ordering::SeqCst) {
        return "already rendering".to_owned();
    }
    {
        let mut guard = match TARGET.lock() {
            Ok(g) => g,
            Err(_) => {
                RENDERING.store(false, Ordering::SeqCst);
                return "render target lock poisoned".to_owned();
            }
        };
        if let Some(t) = guard.as_mut() {
            t.session_id = session_id.clone();
            t.display = display;
            // Ask for the format again: a rebuilt surface may be a different one.
            t.format_set = false;
        }
    }

    let session = match uuid::Uuid::parse_str(&session_id) {
        Ok(u) => u,
        Err(_) => {
            RENDERING.store(false, Ordering::SeqCst);
            return "invalid session id".to_owned();
        }
    };

    std::thread::Builder::new()
        .name("ohos-video".to_owned())
        .spawn(move || render_loop(session, display))
        .map(|_| String::new())
        .unwrap_or_else(|e| {
            RENDERING.store(false, Ordering::SeqCst);
            format!("could not start the render thread: {}", e)
        })
}

/// Stop rendering. The thread notices on its next poll and exits.
pub fn stop() {
    RENDERING.store(false, Ordering::SeqCst);
}

fn render_loop(session_id: uuid::Uuid, mut display: usize) {
    log::info!(
        "video render loop started for session {}, display {}",
        session_id,
        display
    );
    let mut skipped_for_size = 0usize;
    let mut drawn = 0usize;
    let mut next_display_check = std::time::Instant::now();
    // The (mode, scale, pan x, pan y) the picture on screen was converted with. A change can be
    // drawn from the cached frame alone, which is what makes a pinch or an edge pan appear at once
    // and stay sharp.
    let mut drawn_with: (usize, usize, (i32, i32)) = (usize::MAX, usize::MAX, (0, 0));
    // Grows while the queue stays empty; see POLL_MAX.
    let mut idle_wait: Duration = POLL_INTERVAL;
    while RENDERING.load(Ordering::SeqCst) {
        service_pending_destroy();
        // Follow the display the core is actually filling. Switching displays rewrites which index
        // the peer's frames arrive under, and nothing tells this loop: it would go on asking for
        // the display it started on, get nothing, and leave the picture frozen on the last frame
        // it had. Asking each time is what makes a switch take effect here -- but not on every
        // iteration: that is two locks and an allocation a few hundred times a second, for an
        // answer that only changes when somebody switches display.
        let now = std::time::Instant::now();
        if now >= next_display_check {
            next_display_check = now + DISPLAY_CHECK_INTERVAL;
            if let Some(current) = librustdesk::flutter::ohos_current_display(&session_id) {
                if current != display {
                    log::info!("video: display switched from {} to {}, following", display, current);
                    display = current;
                }
            }
        }
        let view_now = (
            DISPLAY_MODE.load(Ordering::SeqCst),
            DISPLAY_SCALE_PERCENT.load(Ordering::SeqCst),
            display_pan(),
        );
        // A new scale or fit with no new picture: convert the one that is already here. This is the
        // whole point of caching a frame -- a pinch no longer has to wait for the peer to send
        // anything, so it does not go stretched-and-blurred and then snap sharp.
        if view_now != drawn_with && redraw_cached() {
            drawn_with = view_now;
            // A repaint is a picture too, and a pinch must not follow a backed-off cadence.
            idle_wait = POLL_INTERVAL;
        }
        let frame = librustdesk::flutter::ohos_take_rgba(&session_id, display);
        match frame {
            Some(frame) if !frame.data.is_empty() && frame.width > 0 && frame.height > 0 => {
                // A picture arrived: go straight back to the fast cadence for the next one.
                idle_wait = POLL_INTERVAL;
                drawn += 1;
                if drawn == 1 || drawn % 60 == 0 {
                    log::info!(
                        "video draw: frame {} is {}x{} ({} bytes)",
                        drawn,
                        frame.width,
                        frame.height,
                        frame.data.len()
                    );
                }
                // Keep a copy: the core recycles its buffer, and a scale change has to be drawable
                // without waiting for the peer's next frame. The copy reuses the buffer it already
                // has -- one 3 MB allocation and free per frame is memory traffic that competes with
                // the blit for the same cache and bandwidth, for no benefit at all.
                if let Ok(mut cache) = LAST_FRAME.lock() {
                    let same_shape = match cache.as_ref() {
                        Some(cached) => {
                            cached.width == frame.width
                                && cached.height == frame.height
                                && cached.data.len() == frame.data.len()
                        }
                        None => false,
                    };
                    if same_shape {
                        if let Some(cached) = cache.as_mut() {
                            cached.data.copy_from_slice(&frame.data);
                        }
                    } else {
                        *cache = Some(CachedFrame {
                            data: frame.data.clone(),
                            width: frame.width,
                            height: frame.height,
                        });
                    }
                }
                let started = std::time::Instant::now();
                let just_drawn = draw(&frame.data, frame.width, frame.height);
                if let Err(e) = &just_drawn {
                    // A draw failure is usually a transient surface problem (a resize, or the
                    // window going away). Drop the frame and keep going rather than tearing the
                    // loop down; the next frame will tell us if the surface is really gone.
                    log::warn!("video draw failed: {}", e);
                }
                if just_drawn.is_ok() {
                    // Only a frame that reached the surface counts, and what matters is the scale
                    // it was converted at: the front end waits for this value to become the scale
                    // it asked for before dropping a pinch preview.
                    DRAWN_PERCENT.store(
                        DISPLAY_SCALE_PERCENT.load(Ordering::SeqCst),
                        Ordering::SeqCst,
                    );
                    // What this frame was actually stored as -- NOT the view_now read before the
                    // draw: a pan can move while the blit is running. Recording that newer value
                    // would lose the move and leave the picture at the previous offset. Keeping
                    // view_now makes the next iteration see the difference and redraw from cache.
                    drawn_with = view_now;
                }
                // How long one frame costs on this device. It is the ceiling on how fast the picture
                // can follow a pinch, since every new scale is a full conversion -- so it is the
                // number to look at before deciding where a zoom improvement has to go.
                let elapsed = started.elapsed();
                if drawn == 1 || drawn % 60 == 0 {
                    let (dst_w, dst_h) = surf_size();
                    let (acq_us, write_us, rel_us) = last_phases();
                    log::info!(
                        "video draw: frame {} took {:.1} ms ({} threads, {}x{} -> {}x{}, scale {:.2};                          lock {:.1} + convert {:.1} + flush {:.1} ms)",
                        drawn,
                        elapsed.as_secs_f64() * 1000.0,
                        crate::surface::render_threads(),
                        frame.width,
                        frame.height,
                        dst_w,
                        dst_h,
                        DISPLAY_SCALE_PERCENT.load(Ordering::SeqCst) as f64 / 100.0,
                        acq_us as f64 / 1000.0,
                        write_us as f64 / 1000.0,
                        rel_us as f64 / 1000.0
                    );
                }
                // Give the buffer back whether or not the draw succeeded: holding it back would
                // make the core's decoder allocate a new picture-sized buffer for every frame, and
                // not releasing it at all would stop the stream.
                librustdesk::flutter::ohos_recycle_rgba(&session_id, display, frame.data);
            }
            Some(frame) => {
                // A frame the core decoded but that cannot be drawn because its size is unknown.
                // Silent before, which is why a black screen had no explanation in the log.
                skipped_for_size += 1;
                if skipped_for_size == 1 || skipped_for_size % 60 == 0 {
                    log::warn!(
                        "video draw: skipped {} frame(s), latest is {}x{} with {} bytes",
                        skipped_for_size,
                        frame.width,
                        frame.height,
                        frame.data.len()
                    );
                }
                librustdesk::flutter::ohos_recycle_rgba(&session_id, display, frame.data);
                std::thread::sleep(idle_wait);
                idle_wait = (idle_wait * 2).min(POLL_MAX);
            }
            _ => {
                std::thread::sleep(idle_wait);
                idle_wait = (idle_wait * 2).min(POLL_MAX);
            }
        }
    }
    // Last chance to release a window that detach could not take: from here on this thread is the
    // only one that will ever hold the lock again.
    service_pending_destroy();
    log::info!("video render loop stopped for session {}", session_id);
}

/// Write one frame into the surface.
fn draw(data: &[u8], width: usize, height: usize) -> Result<(), String> {
    let mut guard = TARGET.lock().map_err(|_| "lock poisoned".to_owned())?;
    let target = guard.as_mut().ok_or_else(|| "no surface".to_owned())?;
    if target.window.is_null() {
        return Err("surface window is null".to_owned());
    }

    // The format is a preference -- RGBA_8888 is what this writes -- and a surface that refuses it
    // will refuse it every frame, so it is asked for once.
    //
    // The buffer geometry is deliberately NOT changed. It used to be set to the picture's size, so
    // that the compositor did the scaling and the CPU only had to copy a full-size picture. That
    // traded a cheap CPU resample for a full-size conversion of every picture pixel, which is the
    // expensive half of the work: a 2560x1440 desktop fitted onto a phone covers under a million
    // pixels, and converting 3.7 million to reach them costs four times as much. With the buffer at
    // the size ArkUI gave it, the picture is scaled as it is converted -- see blit.rs -- and the
    // compositor draws the result one to one.
    if !target.format_set {
        let rc = unsafe {
            OH_NativeWindow_NativeWindowHandleOpt(target.window, SET_FORMAT, PIXEL_FMT_RGBA_8888)
        };
        if rc != 0 {
            log::warn!("video: could not set the surface format (rc={})", rc);
        }
        target.format_set = true;
    }

    // From here the buffer is outstanding and MUST be released on every path.
    let phase = std::time::Instant::now();
    let acquired = acquire(target.window)?;
    let acquired_at = std::time::Instant::now();
    let copied = write_frame(&acquired, data, width, height);
    let written_at = std::time::Instant::now();
    let released = acquired.release(target.window);
    let released_at = std::time::Instant::now();
    // Recorded before the error paths: a frame that failed still spent its time somewhere.
    PHASE_ACQUIRE_US.store(acquired_at.duration_since(phase).as_micros() as usize, Ordering::SeqCst);
    PHASE_WRITE_US.store(written_at.duration_since(acquired_at).as_micros() as usize, Ordering::SeqCst);
    PHASE_RELEASE_US.store(released_at.duration_since(written_at).as_micros() as usize, Ordering::SeqCst);
    copied?;
    released
}

/// A surface buffer that has been made writable from the CPU.
struct Acquired {
    buffer: *mut c_void,
    addr: *mut u8,
    stride: usize,
    width: usize,
    height: usize,
    /// Bytes the buffer actually holds, so a write can never run past it.
    len: usize,
    /// The mapping this code made, when it had to make one, so it can be undone.
    mapped: Option<(*mut c_void, usize)>,
    /// Which call produced it, for the log.
    method: &'static str,
}

/// A region that means "the whole buffer changed", which a video frame always is.
const WHOLE_BUFFER: Region = Region {
    rects: std::ptr::null_mut(),
    rect_number: 0,
};

impl Acquired {
    fn release(self, window: *mut c_void) -> Result<(), String> {
        // Unmapped before the buffer goes back, so the consumer never sees a live mapping.
        if let Some((addr, len)) = self.mapped {
            unsafe { munmap(addr, len) };
        }
        // The flush is what returns the buffer to the queue; there is nothing to unreference. The
        // platform's NativeWindow guide is explicit that NativeObjectReference and
        // NativeObjectUnreference are for the *window* -- "对 window 进行手动引用计数" -- not for a
        // buffer, so passing one here would have had the graphics stack decrement a count on an
        // object that is not a window, on every frame.
        let rc = unsafe {
            match self.method {
                "locked" => OH_NativeWindow_UnlockAndFlushBuffer(window),
                _ => OH_NativeWindow_NativeWindowFlushBuffer(window, self.buffer, -1, WHOLE_BUFFER),
            }
        };
        if rc != 0 {
            return Err(format!("{}: flush failed: rc={}", self.method, rc));
        }
        Ok(())
    }
}

/// Obtain a writable surface buffer, by the new call and then by the documented old one.
///
/// Both are tried because they are not interchangeable and this code cannot tell from here which
/// one this device's surface accepts: LockBuffer maps the buffer for CPU access itself, while
/// RequestBuffer leaves it to the caller to mmap. Whichever works first is reported in the log, so
/// a device that only accepts one of them says so rather than failing silently.
fn acquire(window: *mut c_void) -> Result<Acquired, String> {
    unsafe {
        let mut buffer: *mut c_void = std::ptr::null_mut();
        let rc = OH_NativeWindow_LockBuffer(window, WHOLE_BUFFER, &mut buffer);
        if rc == 0 && !buffer.is_null() {
            let handle = OH_NativeWindow_GetBufferHandleFromNative(buffer);
            if !handle.is_null() && !(*handle).vir_addr.is_null() {
                return Ok(Acquired {
                    buffer,
                    addr: (*handle).vir_addr as *mut u8,
                    stride: (*handle).stride as usize,
                    width: (*handle).width as usize,
                    height: (*handle).height as usize,
                    len: (*handle).size as usize,
                    mapped: None,
                    method: "locked",
                });
            }
            // Taken but unusable. Given back before trying the other path, or the surface runs out
            // of buffers after a handful of frames.
            OH_NativeWindow_UnlockAndFlushBuffer(window);
        }

        let mut buffer: *mut c_void = std::ptr::null_mut();
        let mut fence_fd: c_int = -1;
        let rc = OH_NativeWindow_NativeWindowRequestBuffer(window, &mut buffer, &mut fence_fd);
        if rc != 0 || buffer.is_null() {
            return Err(format!("no surface buffer: lock and request both failed (rc={rc})"));
        }
        let handle = OH_NativeWindow_GetBufferHandleFromNative(buffer);
        if handle.is_null() || (*handle).fd < 0 {
            // Returned to the queue the same way a drawable buffer is; leaking it would starve the
            // surface after a few frames.
            OH_NativeWindow_NativeWindowFlushBuffer(window, buffer, -1, WHOLE_BUFFER);
            return Err("requested buffer has no file descriptor to map".to_owned());
        }
        let (fd, stride, width, height) = (
            (*handle).fd,
            (*handle).stride as usize,
            (*handle).width as usize,
            (*handle).height as usize,
        );
        // The guide maps bufferHandle->size bytes; fall back to the geometry when a buffer leaves
        // that field zero rather than refusing to map it.
        let len = match (*handle).size {
            size if size > 0 => size as usize,
            _ => stride.saturating_mul(height),
        };
        if len == 0 {
            OH_NativeWindow_NativeWindowFlushBuffer(window, buffer, -1, WHOLE_BUFFER);
            return Err("requested buffer has no size to map".to_owned());
        }
        // The guide passes the handle's own virAddr as the mapping hint; null lets the kernel
        // choose, which is what the hint amounts to when the address is not already reserved.
        let addr = mmap(
            std::ptr::null_mut(),
            len,
            PROT_READ | PROT_WRITE,
            MAP_SHARED,
            fd,
            0,
        );
        if addr == MAP_FAILED {
            OH_NativeWindow_NativeWindowFlushBuffer(window, buffer, -1, WHOLE_BUFFER);
            return Err("mmap of the surface buffer failed".to_owned());
        }
        Ok(Acquired {
            buffer,
            addr: addr as *mut u8,
            stride,
            width,
            height,
            len,
            mapped: Some((addr, len)),
            method: "mapped",
        })
    }
}

/// Draw one picture into the surface buffer, scaled and centred for the display mode.
///
/// The picture arrives as NV12 and is converted here: this is the only place that knows how large
/// it will be drawn, and a desktop is almost always larger than the area it is shown in. See
/// blit.rs for the arithmetic and for why the conversion moved here.
///
/// The touch mapping in the ArkTS front end has to apply the same rectangle -- see
/// `desktopRect` in platform/RemoteInput.ets, which computes it from the same numbers.
fn write_frame(acq: &Acquired, data: &[u8], width: usize, height: usize) -> Result<(), String> {
    if width == 0 || height == 0 || acq.width == 0 || acq.height == 0 {
        return Err(format!(
            "degenerate sizes: picture {}x{}, buffer {}x{}",
            width, height, acq.width, acq.height
        ));
    }
    // Never write past what the buffer holds. The stride is the graphics stack's choice, so the
    // usable size is its own width/stride/height and not anything derived from the picture.
    let need = acq
        .stride
        .checked_mul(acq.height)
        .ok_or("buffer size overflow")?;
    // A buffer that does not report a size is not thereby too small: some do not fill it in, and
    // refusing to draw on that basis would have been a black screen caused by a missing field. The
    // reported size is honoured when there is one, and the stride and height are the backstop.
    if acq.stride < acq.width * 4 || (acq.len > 0 && need > acq.len) {
        return Err(format!(
            "buffer too small: stride {} for width {}, {} bytes for {}x{}",
            acq.stride, acq.width, acq.len, acq.width, acq.height
        ));
    }

    SURFACE_W.store(acq.width, Ordering::SeqCst);
    SURFACE_H.store(acq.height, Ordering::SeqCst);
    let scale = display_scale(width, height, acq.width, acq.height)
        .ok_or("the surface has no usable size")?;
    let pan = display_pan();
    let view = ViewRect::new_with_pan(width, height, acq.width, acq.height, scale, pan.0, pan.1)
        .ok_or_else(|| {
            format!(
                "cannot place a {}x{} picture at scale {}",
                width, height, scale
            )
        })?;
    let dst: &mut [u8] = unsafe { std::slice::from_raw_parts_mut(acq.addr, need) };
    blit::render(
        data,
        width,
        height,
        dst,
        acq.stride,
        acq.width,
        acq.height,
        &view,
        render_threads(),
    )
}

/// How many surface pixels one picture pixel covers, for the display mode in force.
///
/// Fit is not fill: the surface is whatever the XComponent's layout is -- on a phone a portrait
/// page -- while the peer's desktop is landscape, so filling it squashed the desktop into a
/// portrait shape. Fit scales by the smaller of the two ratios and leaves the rest black.
fn display_scale(src_w: usize, src_h: usize, dst_w: usize, dst_h: usize) -> Option<f64> {
    if src_w == 0 || src_h == 0 {
        return None;
    }
    let width = dst_w as f64 / src_w as f64;
    let height = dst_h as f64 / src_h as f64;
    let scale = match display_mode() {
        // The whole desktop fits inside the surface, margins and all.
        DisplayMode::Fit => width.min(height),
        // The surface is covered and what overhangs is cut, at the desktop's own shape.
        DisplayMode::Fill => width.max(height),
        // One desktop pixel to one surface pixel, however little that leaves showing.
        DisplayMode::Original => 1.0,
        // What the user asked for, which may be larger or smaller than one to one.
        DisplayMode::Custom => DISPLAY_SCALE_PERCENT.load(Ordering::SeqCst) as f64 / 100.0,
    };
    scale.is_finite().then_some(scale)
}

/// How many threads to convert and scale one picture with.
///
/// The work is per output pixel and independent, so it splits cleanly; blit::render caps it at
/// what a phone actually gains from. A machine that will not say how many cores it has gets one.
/// Read once: the answer cannot change, and asking is a file read.
fn render_threads() -> usize {
    static CORES: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
    *CORES.get_or_init(|| {
        std::thread::available_parallelism()
            .map(|cores| cores.get())
            .unwrap_or(1)
    })
}
