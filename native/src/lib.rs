// RD远控 - HarmonyOS 远程桌面客户端
// Copyright (C) 2026 wenbin
// SPDX-License-Identifier: AGPL-3.0
//! Node-API bridge between the RustDesk core and ArkTS on HarmonyOS.
//!
//! HarmonyOS has no Dart isolate, so the Flutter-facing bridge in the core crate
//! (`src/flutter_ffi.rs`, built against flutter_rust_bridge) cannot be called from ArkTS.
//! Instead the core is linked into this cdylib and re-exported as N-API members, which
//! ArkTS imports directly:
//!
//! ```ts
//! import bridge from 'librustdesk_ohos.so';
//! bridge.bridgeVersion();
//! bridge.mainGetVersion();
//! bridge.mainGetMyId();
//! ```
//!
//! ### How exports are wrapped
//!
//! Only exports taking and returning plain N-API-compatible types are wrapped here; for
//! those, the `passthrough!` macro keeps each one a single line and makes it obvious at a
//! glance which core functions have been surfaced. The rest of `flutter_ffi` needs a
//! deliberate shape decision rather than a mechanical rewrite:
//!
//! - functions returning `SyncReturn<T>`: the value has to be unwrapped, not passed
//!   through. `SyncReturn` is a flutter_rust_bridge type meaning "return this
//!   synchronously instead of as a Future"; N-API has no such wrapper.
//! - functions taking `StreamSink`: these are event channels, which ohos replaces with
//!   its own delivery path rather than a NAPI callback argument.
//! - functions taking `SessionID` as a UUID string: these need a decision on how ArkTS
//!   identifies a session.
//!
//! See flutter/ohos/PLAN.md for the P2 breakdown.

#[macro_use]
extern crate napi_derive_ohos;

mod blit;
mod surface;

/// Surface core functions through the bridge unchanged.
///
/// The core's exports keep their `flutter_ffi` names, and the `js_name` attribute maps
/// them to the lowerCamelCase ArkTS expects.
macro_rules! passthrough_string {
    ($( $rust_name:ident => $js_name:literal ),* $(,)?) => {
        $(
            #[napi(js_name = $js_name)]
            pub fn $rust_name() -> String {
                librustdesk::flutter_ffi::$rust_name()
            }
        )*
    };
}

/// Identity of the bridge itself, for smoke-testing that the module loaded and that
/// ArkTS can call across the boundary.
#[napi]
pub fn bridge_version() -> String {
    env!("CARGO_PKG_VERSION").to_owned()
}

// --- the core's version -------------------------------------------------------

/// The core's version. Confirms the core is linked in and callable, not merely present
/// in the dependency graph.
#[napi(js_name = "mainGetVersion")]
pub fn main_get_version() -> String {
    librustdesk::flutter_ffi::main_get_version()
}

/// Build date of the linked core, useful for confirming which artifact a device runs.
#[napi(js_name = "mainGetBuildDate")]
pub fn main_get_build_date() -> String {
    librustdesk::flutter_ffi::main_get_build_date()
}

// --- local device -------------------------------------------------------------

/// The local device's RustDesk ID -- the value a peer types to reach this device.
#[napi(js_name = "mainGetMyId")]
pub fn main_get_my_id() -> String {
    librustdesk::flutter_ffi::main_get_my_id()
}

/// The local device's machine UUID, which the ID derives from.
#[napi(js_name = "mainGetUuid")]
pub fn main_get_uuid() -> String {
    librustdesk::flutter_ffi::main_get_uuid()
}

// --- booleans the UI polls ----------------------------------------------------

/// Whether the session is going through the public rendezvous/relay servers.
#[napi(js_name = "mainIsUsingPublicServer")]
pub fn main_is_using_public_server() -> bool {
    librustdesk::flutter_ffi::main_is_using_public_server()
}

// --- strings the UI polls -----------------------------------------------------

passthrough_string! {
    main_get_app_name        => "mainGetAppName",
    main_get_connect_status  => "mainGetConnectStatus",
    main_get_api_server      => "mainGetApiServer",
    main_get_last_remote_id  => "mainGetLastRemoteId",
    main_get_lan_peers       => "mainGetLanPeers",
    main_get_new_stored_peers => "mainGetNewStoredPeers",
}

// --- SyncReturn family --------------------------------------------------------
//
// These core exports return `SyncReturn<T>`, which is flutter_rust_bridge's marker for
// "hand this back synchronously rather than as a Future" -- it carries no data of its
// own, it is a `SyncReturn<T>(pub T)` newtype. N-API has no equivalent concept: a NAPI
// function returning a plain value is already synchronous. So the bridge unwraps with
// `.0` and exposes the bare payload.
//
// Each macro below adds one parameter, because writing `$arg:ident` handling inline is
// less clear than naming the arities actually in use.

/// `fn() -> SyncReturn<String>`
macro_rules! sync_string_0 {
    ($( $rust_name:ident => $js_name:literal ),* $(,)?) => {
        $(
            #[napi(js_name = $js_name)]
            pub fn $rust_name() -> String {
                librustdesk::flutter_ffi::$rust_name().0
            }
        )*
    };
}

/// `fn(String) -> SyncReturn<String>`
macro_rules! sync_string_1 {
    ($( $rust_name:ident => $js_name:literal ),* $(,)?) => {
        $(
            #[napi(js_name = $js_name)]
            pub fn $rust_name(arg: String) -> String {
                librustdesk::flutter_ffi::$rust_name(arg).0
            }
        )*
    };
}

/// `fn(String, String) -> SyncReturn<String>`
macro_rules! sync_string_2 {
    ($( $rust_name:ident => $js_name:literal ),* $(,)?) => {
        $(
            #[napi(js_name = $js_name)]
            pub fn $rust_name(first: String, second: String) -> String {
                librustdesk::flutter_ffi::$rust_name(first, second).0
            }
        )*
    };
}

/// Texts the core hands the UI to display, keyed by name.
///
/// The core does not translate its own messages. It sends them as their English wording -- which
/// doubles as the lookup key in its language tables -- and expects the front end to translate them.
/// The Flutter client does that through this function; without it this port showed the raw English
/// key, so a Chinese device reported "Do you want to enter again?" verbatim.
sync_string_2! {
    translate => "translate",
}

/// Options and identity reads that the Flutter side takes synchronously.
sync_string_0! {
}

/// ...and the same reads keyed by an argument.
sync_string_1! {
    main_get_option_sync => "mainGetOptionSync",
}

/// The next texture key the renderer wants to register an XComponent surface under.
/// Plain i32, so it needs no unwrapping helper beyond `.0`.
#[napi(js_name = "getNextTextureKey")]
pub fn get_next_texture_key() -> i32 {
    librustdesk::flutter_ffi::get_next_texture_key().0
}

/// How many live sessions a peer has. `usize` maps to a NAPI number.
#[napi(js_name = "peerGetSessionsCount")]
pub fn peer_get_sessions_count(id: String, conn_type: i32) -> u32 {
    librustdesk::flutter_ffi::peer_get_sessions_count(id, conn_type).0 as u32
}

// --- session family -----------------------------------------------------------
//
// The core identifies a session by `SessionID`, which is `uuid::Uuid`. ArkTS has no
// equivalent type, so the agreed representation is the canonical hyphenated UUID string
// -- the same value the Flutter side carries, which keeps logs and any cross-referencing
// identical between the two front ends.
//
// A malformed id is a programming error on the caller's side, not a recoverable state, but
// panicking across the N-API boundary would abort the app. So parsing failures are turned
// into the same value the core uses for "this session does not exist": the functions below
// all look the id up and return their negative result when nothing matches.

/// Parse the ArkTS-facing session id, or `None` if it is not a UUID.
fn parse_session(id: &str) -> Option<uuid::Uuid> {
    uuid::Uuid::parse_str(id).ok()
}

/// Whether the session is currently being recorded.
#[napi(js_name = "sessionGetIsRecording")]
pub fn session_get_is_recording(session_id: String) -> bool {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_get_is_recording(id).0,
        None => false,
    }
}

/// Read a boolean session toggle by name.
#[napi(js_name = "sessionGetToggleOptionSync")]
pub fn session_get_toggle_option_sync(session_id: String, arg: String) -> bool {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_get_toggle_option_sync(id, arg).0,
        None => false,
    }
}

/// Flip a boolean session toggle by name.
///
/// A toggle rather than a setter, which is the core's own shape: the caller reads the value with
/// the call above and flips it only when it is not already what it wants. Several of these carry
/// meaning to the peer -- "show-remote-cursor" is what makes it send its pointer at all -- and the
/// ones that do have to be set before the session logs in, since they travel in the login request.
#[napi(js_name = "sessionToggleOption")]
pub fn session_toggle_option(session_id: String, value: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_toggle_option(id, value);
    }
}

// --- picture quality, size and displays ---------------------------------------
//
// The controls the original client's session toolbar is built from. Thin hooks: the core decides
// what each one means, and the front end only has to offer them.

/// Set the picture quality by the core's own name: best, balanced, low or custom.
#[napi(js_name = "sessionSetImageQuality")]
pub fn session_set_image_quality(session_id: String, value: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_set_image_quality(id, value);
    }
}

/// The picture quality in force, empty when unknown.
#[napi(js_name = "sessionGetImageQuality")]
pub fn session_get_image_quality(session_id: String) -> String {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_get_image_quality(id).unwrap_or_default(),
        None => String::new(),
    }
}

/// Set the custom quality, a percentage the core asks the peer to encode at.
#[napi(js_name = "sessionSetCustomQuality")]
pub fn session_set_custom_quality(session_id: String, quality: i32) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_set_custom_image_quality(id, quality);
    }
}

/// Set the frame rate for a custom quality. The core clamps it to what the peer allows.
#[napi(js_name = "sessionSetCustomFps")]
pub fn session_set_custom_fps(session_id: String, fps: i32) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_set_custom_fps(id, fps);
    }
}

/// The custom quality and frame rate in force, or [0, 0] when the custom setting is not in use.
#[napi(js_name = "sessionGetCustomQuality")]
pub fn session_get_custom_quality(session_id: String) -> Vec<i32> {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_get_custom_image_quality(id)
            .unwrap_or_else(|| vec![0, 0]),
        None => vec![0, 0],
    }
}

/// Tell the core how big the peer's `display` is, in the peer's own pixels.
///
/// Not the size of the surface showing it: the original client passes the display's width and
/// height out of the peer info it was sent (see `_updateSessionWidthHeight` in
/// flutter/lib/models/model.dart), and the core stores them against the display so the front end
/// can read them back. Every sibling port calls this and this one never did, and the cost was not
/// obvious: the pointer overlay and the touch mapping both need this size, and this port was
/// recovering it from the decoded frame's dimensions instead of being told.
#[napi(js_name = "sessionSetSize")]
pub fn session_set_size(session_id: String, display: u32, width: u32, height: u32) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_set_size(
            id,
            display as usize,
            width as usize,
            height as usize,
        );
    }
}

/// Switch which of the peer's displays is being shown, as a JSON array of display indices.
#[napi(js_name = "sessionSwitchDisplay")]
pub fn session_switch_display(session_id: String, displays_json: String) {
    let Some(id) = parse_session(&session_id) else {
        return;
    };
    let displays: Vec<i32> = serde_json::from_str(&displays_json).unwrap_or_default();
    if !displays.is_empty() {
        librustdesk::flutter_ffi::session_switch_display(false, id, displays);
    }
}

/// Which codecs the peer can also be asked for, as JSON. Empty when unknown.
#[napi(js_name = "sessionAlternativeCodecs")]
pub fn session_alternative_codecs(session_id: String) -> String {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_alternative_codecs(id),
        None => String::new(),
    }
}

/// Ask the peer to send a fresh frame for a display.
///
/// How a session recovers a picture left stale by a dropped frame or a peer that paused its
/// encoder. The original client offers it as "Refresh".
#[napi(js_name = "sessionRefresh")]
pub fn session_refresh(session_id: String, display: u32) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_refresh(id, display as usize);
    }
}

/// Set one of the peer's options by the core's own name.
#[napi(js_name = "sessionPeerOption")]
pub fn session_peer_option(session_id: String, name: String, value: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_peer_option(id, name, value);
    }
}

/// Renegotiate the codec from whatever preference has been set.
///
/// Paired with the call above for the codec: setting the name records what was asked for, and this
/// tells the core to renegotiate with it. The original client pairs them the same way.
#[napi(js_name = "sessionChangePreferCodec")]
pub fn session_change_prefer_codec(session_id: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_change_prefer_codec(id);
    }
}

/// Read a session option by the core's own name. Empty when unset or unknown.
#[napi(js_name = "sessionGetOption")]
pub fn session_get_option(session_id: String, arg: String) -> String {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_get_option(id, arg).unwrap_or_default(),
        None => String::new(),
    }
}

/// Ask the peer to lock its own screen.
///
/// The original client's "Insert Lock". The peer does the locking, so this needs nothing of its own
/// beyond the session being able to send input.
#[napi(js_name = "sessionLockScreen")]
pub fn session_lock_screen(session_id: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_lock_screen(id);
    }
}

/// Send Ctrl+Alt+Del to the peer.
///
/// Not expressible as three latched modifiers followed by Del. Windows only treats the combination
/// as a secure attention sequence when it arrives through a path it trusts, and the peer recognises
/// it by the core's own `CtrlAltDel` key rather than by three key events happening to overlap. The
/// desktop client has a dedicated entry for the same reason.
#[napi(js_name = "sessionCtrlAltDel")]
pub fn session_ctrl_alt_del(session_id: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_ctrl_alt_del(id);
    }
}

/// Ask the peer to capture its screen and save it. The peer decides where the file goes.
///
/// Returns whether the session existed and the request was handed to its job queue; the peer's
/// later answer is not part of this call.
#[napi(js_name = "sessionTakeScreenshot")]
pub fn session_take_screenshot(session_id: String, display: u32) -> bool {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_take_screenshot(id, display as usize)
    } else {
        false
    }
}

/// Ask for the two sides to swap roles: the peer starts controlling this device.
#[napi(js_name = "sessionSwitchSides")]
pub fn session_switch_sides(session_id: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_switch_sides(id);
    }
}

/// Send a note to the peer, which shows it to whoever is sitting there.
#[napi(js_name = "sessionSendNote")]
pub fn session_send_note(session_id: String, note: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_send_note(id, note);
    }
}

/// Ask the peer to restart itself.
#[napi(js_name = "sessionRestartRemoteDevice")]
pub fn session_restart_remote_device(session_id: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_restart_remote_device(id);
    }
}

/// Ask the peer to change the resolution of one of its displays.
#[napi(js_name = "sessionChangeResolution")]
pub fn session_change_resolution(session_id: String, display: i32, width: i32, height: i32) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_change_resolution(id, display, width, height);
    }
}

// --- writing options ----------------------------------------------------------
//
// Without these the app could read the core's configuration but never change it, so
// anything the UI collected -- a self-hosted server above all -- stayed in the ArkTS store
// and never reached the component that actually opens connections.

/// Set one core option, by the core's own key name.
///
/// Keys are the ones in libs/base/src/config/keys.rs, e.g. `custom-rendezvous-server`,
/// `relay-server`, `api-server`, `key`.
#[napi(js_name = "mainSetOption")]
pub fn main_set_option(key: String, value: String) {
    librustdesk::flutter_ffi::main_set_option(key, value)
}

// --- local options ------------------------------------------------------------
//
// A separate store from the global options. It holds this device's own settings -- where the
// account token goes, for instance -- without those becoming part of the synchronised
// configuration.
//
// The account token lives here because that is where the core and the desktop client look for it
// when they build an authenticated request. The front end signs in over HTTP, so it has to put the
// token somewhere the rest of the app will find it, and this is that place.

/// Read a local option, empty when unset.
#[napi(js_name = "mainGetLocalOption")]
pub fn main_get_local_option(key: String) -> String {
    librustdesk::flutter_ffi::main_get_local_option(key).0
}

/// Set a local option.
#[napi(js_name = "mainSetLocalOption")]
pub fn main_set_local_option(key: String, value: String) {
    librustdesk::flutter_ffi::main_set_local_option(key, value)
}

// --- core lifecycle -----------------------------------------------------------
//
// The core has to be told who it is and where it may write before anything else works. Until
// this sequence runs, Config::path() resolves against a directory that was never set, so the
// device id is regenerated on every launch and no option or peer is ever persisted -- the
// settings UI writes values that the next process cannot find. The order below is the one the
// Flutter side uses (flutter/lib/models/native_model.dart): identity and directories first,
// then init.

/// Directory the core may write its configuration and data to.
#[napi(js_name = "mainSetHomeDir")]
pub fn main_set_home_dir(home: String) {
    librustdesk::flutter_ffi::main_set_home_dir(home)
}

/// Directory the core may write its configuration and data to.
///
/// Read back because the file transfer needs somewhere to start, and an empty path is not a
/// directory: the core's own reader rejects it, so a browser that opened on nothing would show an
/// error rather than a listing.
#[napi(js_name = "mainGetHomeDir")]
pub fn main_get_home_dir() -> String {
    librustdesk::flutter_ffi::main_get_home_dir()
}

/// This device's id, as decided by the host application before the core starts.
#[napi(js_name = "mainDeviceId")]
pub fn main_device_id(id: String) {
    librustdesk::flutter_ffi::main_device_id(id)
}

/// This device's display name.
#[napi(js_name = "mainDeviceName")]
pub fn main_device_name(name: String) {
    librustdesk::flutter_ffi::main_device_name(name)
}

/// Start the core.
///
/// `app_dir` is the application's data directory; it becomes the base for every path the core
/// resolves, and `custom_client_config` is left empty for the built-in client configuration.
/// Call this after the setters above and before any other API.
#[napi(js_name = "mainInit")]
pub fn main_init(app_dir: String, custom_client_config: String) {
    librustdesk::flutter_ffi::main_init(app_dir, custom_client_config)
}

/// The core's asynchronous job status, which the UI polls while starting up.
#[napi(js_name = "mainGetAsyncStatus")]
pub fn main_get_async_status() -> String {
    librustdesk::flutter_ffi::main_get_async_status()
}

/// The last error the core recorded, empty when there is none.
#[napi(js_name = "mainGetError")]
pub fn main_get_error() -> String {
    librustdesk::flutter_ffi::main_get_error()
}

/// This device's one-time password: the short code a peer may use instead of the permanent one.
///
/// Read from the core rather than kept by the app, because the core is what generates and
/// rotates it. The UI previously read a preferences key that nothing ever wrote, so the field
/// could only ever show a placeholder.
#[napi(js_name = "mainGetTemporaryPassword")]
pub fn main_get_temporary_password() -> String {
    librustdesk::flutter_ffi::main_get_temporary_password()
}

/// Rotate the one-time password, invalidating the previous one.
#[napi(js_name = "mainUpdateTemporaryPassword")]
pub fn main_update_temporary_password() {
    librustdesk::flutter_ffi::main_update_temporary_password()
}

// --- sessions and video -------------------------------------------------------
//
// The connection and its picture. Session ids are UUID strings, as everywhere else in this
// bridge; ArkTS generates one per connect and uses it for every later call.

/// Register a session for `id`. Empty string on success, otherwise the failure message.
///
/// `password` is the peer's password and `isSharedPassword` marks it as the peer's one-time
/// password rather than its permanent one. The remaining flags select the kind of session; the
/// ordinary remote-desktop case leaves them all false.
#[napi(js_name = "sessionAddSync")]
pub fn session_add_sync(
    session_id: String,
    id: String,
    is_file_transfer: bool,
    is_view_camera: bool,
    is_port_forward: bool,
    is_rdp: bool,
    is_terminal: bool,
    switch_uuid: String,
    force_relay: bool,
    password: String,
    is_shared_password: bool,
) -> String {
    let Some(session_id) = parse_session(&session_id) else {
        return "invalid session id".to_owned();
    };
    // conn_token is optional and unused by the mobile clients.
    librustdesk::flutter_ffi::session_add_sync(
        session_id,
        id,
        is_file_transfer,
        is_view_camera,
        is_port_forward,
        is_rdp,
        is_terminal,
        switch_uuid,
        force_relay,
        password,
        is_shared_password,
        None,
    )
    .0
}

/// Start connecting. Empty string on success, otherwise the failure message.
#[napi(js_name = "sessionStart")]
pub fn session_start(session_id: String, id: String) -> String {
    let Some(session_id) = parse_session(&session_id) else {
        return "invalid session id".to_owned();
    };
    librustdesk::flutter_ffi::session_start_ohos(session_id, id)
}

/// Answer a session's password challenge.
///
/// The peer asks for a password after the connection is made, not before, and the core holds the
/// attempt open until one of these arrives -- a wrong password, a missing one, or a second factor.
/// Without this the session stopped at the challenge with no way to reply.
///
/// The OS account fields belong to the peer's own login screen, which this client does not drive;
/// they are empty here. `remember` is passed through to the core, which is what makes the password
/// usable for the next connection.
#[napi(js_name = "sessionLogin")]
pub fn session_login(
    session_id: String,
    os_username: String,
    os_password: String,
    password: String,
    remember: bool,
) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_login(session_id, os_username, os_password, password, remember);
    }
}

/// Whether the peer with two-step verification offers "trust this device".
///
/// False when the peer does not offer it, in which case a "trust this device" checkbox in the
/// prompt would be a control that moves and changes nothing.
#[napi(js_name = "sessionGetEnableTrustedDevices")]
pub fn session_get_enable_trusted_devices(session_id: String) -> bool {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_get_enable_trusted_devices(id).0,
        None => false,
    }
}

/// Answer a session's second-factor challenge.
///
/// A separate channel from `sessionLogin`, and not interchangeable with it: the peer that wants a
/// code has already accepted the password, and the code travels in its own message. Sending it as
/// a password fails every time -- the peer compares it against the password it already has, and
/// the attempt ends there. The core has always had this entry point; the bridge simply never
/// exposed it, which made a peer with two-step verification impossible to reach.
///
/// `trustThisDevice` asks the peer to remember this machine's hardware id so the code is not
/// needed again; the core only honours it when the peer has trusted devices enabled.
#[napi(js_name = "sessionSend2fa")]
pub fn session_send_2fa(session_id: String, code: String, trust_this_device: bool) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_send2fa(session_id, code, trust_this_device);
    }
}

/// Close a session and forget it, so the same id can be used again.
#[napi(js_name = "sessionClose")]
pub fn session_close(session_id: String) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_close(session_id);
        librustdesk::flutter_ffi::session_forget_ohos(session_id);
    }
}


/// Drain the core's UI events, as a JSON array of short strings.
///
/// HarmonyOS has no Dart stream to receive these, so the front end polls for them. They carry
/// status only -- the picture never travels this way, it goes into the surface from the render
/// thread (see surface.rs) -- so a missed poll costs a notification and nothing more.
#[napi(js_name = "pollUiEvents")]
pub fn poll_ui_events() -> String {
    librustdesk::flutter_ffi::ohos_poll_ui_events()
}

// --- video surface ------------------------------------------------------------
//
// ArkUI's XComponent hands out a surface, and the frames go straight into it from Rust. Nothing
// crosses this boundary per frame -- see src/surface.rs for why.

/// Bind the surface an XComponent created. Empty string on success, or the failure message.
///
/// `surfaceId` is the decimal string from `XComponentController.getXComponentSurfaceId()`.
#[napi(js_name = "videoSurfaceAttach")]
pub fn video_surface_attach(surface_id: String) -> String {
    surface::attach(&surface_id)
}

/// How the desktop is fitted into the surface: 0 fit, 1 fill, 2 one-to-one.
///
/// The renderer owns the scaling, so the front end can only tell it which of the three to use.
/// Takes effect on the next frame and survives a detach and reattach, so a mode chosen before the
/// surface exists is not lost.
#[napi(js_name = "videoSetDisplayMode")]
pub fn video_set_display_mode(mode: u32) {
    surface::set_display_mode(mode as usize);
}

/// The scale for display mode 3, as a percentage. Clamped to 10..400 by the renderer.
///
/// Only meaningful with that mode: the other three are shapes rather than sizes, and a scale that
/// silently overrode them would make the mode the user picked look like it had not been applied.
#[napi(js_name = "videoSetDisplayScale")]
pub fn video_set_display_scale(percent: u32) {
    surface::set_display_scale(percent as usize);
}

/// The scale the last drawn frame was converted at, as a percentage of one to one.
///
/// A pinch is previewed by stretching the frame already on screen, and the stretch must come off
/// when a frame at the new scale has been drawn -- this is the only way the front end can know.
#[napi(js_name = "videoDrawnScalePercent")]
pub fn video_drawn_scale_percent() -> u32 {
    surface::drawn_scale_percent().min(u32::MAX as usize) as u32
}

/// Shift the visible window over a custom-zoomed desktop by `(x, y)` surface pixels.
///
/// Ignored outside the custom display mode. The renderer clamps the offset to the picture's own
/// edges and redraws the cached frame, so panning costs no network round trip.
#[napi(js_name = "videoSetDisplayPan")]
pub fn video_set_display_pan(x: i32, y: i32) {
    surface::set_display_pan(x, y);
}

/// Render the session's display into the attached surface until stopped.
///
/// Empty string on success. Frames are not returned to ArkTS: the render loop lives in Rust so
/// that a frame is written straight into the surface buffer rather than copied out and back.
#[napi(js_name = "videoStart")]
pub fn video_start(session_id: String, display: u32) -> String {
    surface::start(session_id, display as usize)
}

/// Whether a HarmonyOS session currently has a live connection.
#[napi(js_name = "sessionIsConnected")]
pub fn session_is_connected(session_id: String) -> bool {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_is_connected_ohos(id).0,
        None => false,
    }
}

/// Forget a session id, so the same id can be connected again.
///
/// The core starts a connection once per session id. "Reconnect" reuses the id deliberately -- it
/// keeps the window and everything else this page holds -- so the core has to be told the id is new
/// again, or the start is silently ignored and the page waits for a connection nobody dialled.
#[napi(js_name = "sessionForget")]
pub fn session_forget(session_id: String) {
    if let Some(id) = parse_session(&session_id) {
        // Only the start bookkeeping is reset. The session object itself is kept: it is the one a
        // new connection on this id needs, and forgetting it would leave `sessionStart` with
        // nothing to start.
        librustdesk::flutter_ffi::session_forget_ohos(id);
    }
}

/// Release the surface and stop rendering. Call when the XComponent goes away.
#[napi(js_name = "videoSurfaceDetach")]
pub fn video_surface_detach() {
    surface::detach()
}

// --- input --------------------------------------------------------------------
//
// What the user's touch becomes on the peer. Position is in the peer's own coordinate space,
// which is why the display size is exposed first: the caller scales a touch on the surface by
// size / surfaceSize before sending it.

/// The peer's display size, or null before the peer has announced it.
#[napi(object)]
pub struct DisplaySize {
    pub width: u32,
    pub height: u32,
}

/// Read the peer's display size for `display`.
#[napi(js_name = "sessionGetDisplaySize")]
pub fn session_get_display_size(session_id: String, display: u32) -> Option<DisplaySize> {
    let session_id = parse_session(&session_id)?;
    let raw = librustdesk::flutter_ffi::session_get_display_size(session_id, display as usize);
    if raw.is_empty() {
        return None;
    }
    let parsed: serde_json::Value = serde_json::from_str(&raw).ok()?;
    Some(DisplaySize {
        width: parsed["width"].as_u64().unwrap_or(0) as u32,
        height: parsed["height"].as_u64().unwrap_or(0) as u32,
    })
}

/// Send a mouse event. `msg` is the core's own JSON contract.
///
/// The shape the core expects, all values as strings:
/// - move:    `{"type":"mousemove","x":"<px>","y":"<px>","buttons":"0"}`
/// - button:  `{"type":"mousedown"|"mouseup","buttons":"left"|"right"|"wheel"}`
/// - wheel:   `{"type":"wheel","y":"<ticks>"}`
/// - relative: `{"type":"move_relative","x":"<dx>","y":"<dy>"}`
///
/// and any of `ctrl`, `shift`, `alt`, `command` set to `"true"` when that modifier is held.
#[napi(js_name = "sessionSendMouse")]
pub fn session_send_mouse(session_id: String, msg: String) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_send_mouse(session_id, msg);
    }
}

/// Whether the peer's mouse wheel is inverted for this session, as the core stores it.
///
/// Not a session toggle, despite sitting with the rest in the original's settings list: it has a
/// pair of calls of its own, and asking for it through the toggle only edits the client's own config
/// without telling the peer anything. Returns "Y", "N", or "" when the session has never said.
#[napi(js_name = "sessionGetReverseMouseWheel")]
pub fn session_get_reverse_mouse_wheel(session_id: String) -> String {
    match parse_session(&session_id) {
        Some(id) => librustdesk::flutter_ffi::session_get_reverse_mouse_wheel_sync(id).0,
        None => None,
    }
    .unwrap_or_default()
}

/// Invert the peer's mouse wheel, or stop inverting it.
#[napi(js_name = "sessionSetReverseMouseWheel")]
pub fn session_set_reverse_mouse_wheel(session_id: String, value: String) {
    if let Some(id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_set_reverse_mouse_wheel(id, value);
    }
}

/// Send a key event by name.
///
/// `name` is the core's key name (`"KeyA"`, `"Return"`, `"Shift"`, ...). `press` sends a
/// complete press-and-release, which is what a soft keyboard should use; `down` alone is for
/// physical keys that report their own releases.
#[napi(js_name = "sessionInputKey")]
pub fn session_input_key(
    session_id: String,
    name: String,
    down: bool,
    press: bool,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_input_key(
            session_id, name, down, press, alt, ctrl, shift, command,
        );
    }
}

/// Send a run of text, for a soft keyboard or a paste.
///
/// Preferred over per-key events for typed text: it is a single message, and the core tells the
/// peer the text rather than a sequence of keys, so it is not affected by the peer's layout.
#[napi(js_name = "sessionInputString")]
pub fn session_input_string(session_id: String, value: String) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_input_string(session_id, value);
    }
}

// Note: the core also exports `session_enter_or_leave`, which tells the peer whether the pointer
// is inside the remote view. It is deliberately not exposed. Its body on this platform is gated
// out for mobile targets -- the same as android and ios -- so it would compile, be callable, and
// do nothing, which is worse than not having it: the peer's cursor handling would look handled
// while never being told anything.

// --- clipboard ----------------------------------------------------------------
//
// The system pasteboard is read and written from ArkTS, because that is where the platform API
// lives. The core's own clipboard module is excluded for HarmonyOS, exactly as for iOS, so text
// crosses in both directions instead of the core applying it itself.

/// Take clipboard text the peer has sent, or an empty string when there is nothing new.
///
/// Taken rather than read: the caller writes it to the pasteboard, and returning the same value
/// again would keep re-applying a clipboard the user may since have replaced.
#[napi(js_name = "clipboardTakePending")]
pub fn clipboard_take_pending() -> String {
    librustdesk::flutter_ffi::clipboard_take_pending()
}

/// Send this device's clipboard text to the peer.
///
/// Empty string on success, otherwise why it could not be sent. The usual reason is that there is
/// no session, which is not worth showing the user.
#[napi(js_name = "clipboardSend")]
pub fn clipboard_send(text: String) -> String {
    librustdesk::flutter_ffi::clipboard_send(text)
}

// --- file transfer ------------------------------------------------------------
//
// A file transfer is a session of its own kind, not a mode of a remote-desktop one: registering
// it with isFileTransfer makes the core negotiate the file protocol instead of the video one.
// Operations after that are per-request, each identified by an `actId` the front end allocates,
// and the core answers with events on the UI queue rather than by returning here.

/// Write a line from the front end into the core's log.
///
/// The front end has hilog and hilog is not readable here: filtering by tag and dumping the buffer
/// both came back empty for this app's own lines, so a diagnostic written that way is a diagnostic
/// nobody can read. The core's log file is readable over hdc, and this is how a line from ArkTS
/// reaches it. Temporary by nature -- for diagnosing a fault, not for production logging.
#[napi(js_name = "debugLog")]
pub fn debug_log(message: String) {
    log::warn!("ohos arkts: {}", message);
}

/// A value the core keeps under a name, as a string. Empty when it has none.
///
/// A grab bag, and the core's own: one of its entries is the next file-transfer job id, which is
/// why a transfer cannot be started without this.
#[napi(js_name = "mainGetCommonSync")]
pub fn main_get_common_sync(key: String) -> String {
    librustdesk::flutter_ffi::main_get_common_sync(key).0
}

/// Register a file-transfer session. Empty string on success, otherwise the failure message.
#[napi(js_name = "sessionAddFileTransfer")]
pub fn session_add_file_transfer(session_id: String, id: String, password: String) -> String {
    let Some(session_id) = parse_session(&session_id) else {
        return "invalid session id".to_owned();
    };
    librustdesk::flutter_ffi::session_add_sync(
        session_id,
        id,
        // isFileTransfer -- this is what makes it a file transfer rather than a desktop session.
        true,
        false,
        false,
        false,
        false,
        String::new(),
        false,
        password,
        false,
        None,
    )
    .0
}

/// Send one file or directory to the peer, or ask for it.
///
/// One entry per call, and the parameters are what the original passes
/// (`file_model.dart`, the loop over `transferJobs`):
///
/// * `path` is the full path of the entry being sent, not the directory it lives in;
/// * `to` is the destination **including the entry's own name**, not the directory to put it in;
/// * `fileNum` is 0 -- an earlier note here said it was a count the core needed, which was wrong,
///   and a caller that passed the entry's position in a listing was sending nonsense;
/// * `actId` is a job id of its own **per entry**, taken from the core's counter;
/// * `isDir` says whether the entry is a directory, which decides whether the core recurses.
///
/// `is_remote` is which side the files are on: true means they are on the peer and are being
/// fetched, false means they are here and are being sent.
#[napi(js_name = "sessionSendFiles")]
pub fn session_send_files(
    session_id: String,
    act_id: i32,
    path: String,
    to: String,
    file_num: i32,
    include_hidden: bool,
    is_remote: bool,
    is_dir: bool,
) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_send_files(
            session_id, act_id, path, to, file_num, include_hidden, is_remote, is_dir,
        );
    }
}

/// List a directory on the peer. The reply arrives as an event, not as a return value.
#[napi(js_name = "sessionReadRemoteDir")]
pub fn session_read_remote_dir(session_id: String, path: String, include_hidden: bool) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_read_remote_dir(session_id, path, include_hidden);
    }
}

/// List a local directory, returned directly as JSON.
///
/// Local listing is synchronous on this side, unlike the remote one: there is no round trip to
/// wait for, which is why it has its own call rather than sharing the event path.
#[napi(js_name = "sessionReadLocalDirSync")]
pub fn session_read_local_dir_sync(session_id: String, path: String, show_hidden: bool) -> String {
    let Some(session_id) = parse_session(&session_id) else {
        return String::new();
    };
    librustdesk::flutter_ffi::session_read_local_dir_sync(session_id, path, show_hidden)
}

/// Create a directory on the peer, or locally, depending on `isRemote`.
#[napi(js_name = "sessionCreateDir")]
pub fn session_create_dir(session_id: String, act_id: i32, path: String, is_remote: bool) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_create_dir(session_id, act_id, path, is_remote);
    }
}

/// Delete a file on the peer, or locally, depending on `isRemote`.
#[napi(js_name = "sessionRemoveFile")]
pub fn session_remove_file(session_id: String, act_id: i32, path: String, file_num: i32, is_remote: bool) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_remove_file(session_id, act_id, path, file_num, is_remote);
    }
}

/// Cancel one transfer job by its id.
///
/// The job is removed from the core's tables and the peer is told to stop; without this the only
/// way out of a transfer was to leave the page and close the whole session.
#[napi(js_name = "sessionCancelJob")]
pub fn session_cancel_job(session_id: String, act_id: i32) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_cancel_job(session_id, act_id);
    }
}

/// Delete a directory and everything in it.
///
/// The core scans the directory first and reports what it found, then removes it once the front
/// end confirms -- so this starts a two-step operation rather than deleting immediately.
#[napi(js_name = "sessionRemoveDirAll")]
pub fn session_remove_dir_all(session_id: String, act_id: i32, path: String, is_remote: bool, show_hidden: bool) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_read_dir_to_remove_recursive(
            session_id, act_id, path, is_remote, show_hidden,
        );
    }
}

/// Remove the now-empty directory after its scanned files have been deleted.
///
/// `sessionRemoveDirAll` only scans; the front end deletes each scanned file and calls this once
/// they are gone. Remote peers receive a recursive RemoveDir; locally the empty tree is removed.
#[napi(js_name = "sessionRemoveDir")]
pub fn session_remove_dir(session_id: String, act_id: i32, path: String, is_remote: bool) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_remove_all_empty_dirs(session_id, act_id, path, is_remote);
    }
}

/// Rename a file on the peer, or locally, depending on `isRemote`.
#[napi(js_name = "sessionRenameFile")]
pub fn session_rename_file(session_id: String, act_id: i32, path: String, new_name: String, is_remote: bool) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_rename_file(session_id, act_id, path, new_name, is_remote);
    }
}

/// Answer the peer's request to overwrite an existing destination file.
///
/// The core asks rather than deciding, so without an answer a transfer that collides with an
/// existing file waits indefinitely. `remember` applies the answer to the rest of the batch
/// instead of asking again for every file.
#[napi(js_name = "sessionSetConfirmOverrideFile")]
pub fn session_set_confirm_override_file(
    session_id: String,
    act_id: i32,
    file_num: i32,
    need_override: bool,
    remember: bool,
    is_upload: bool,
) {
    if let Some(session_id) = parse_session(&session_id) {
        librustdesk::flutter_ffi::session_set_confirm_override_file(
            session_id, act_id, file_num, need_override, remember, is_upload,
        );
    }
}

// --- peers and the address book -----------------------------------------------
//
// Read from the core rather than kept in ArkTS. The address book is the core's: it is what the
// account syncs into, it is where an alias or a remembered password lives, and any of them changed
// elsewhere in the app has to be visible here. A second copy in ArkTS would be a second truth.
//
// The book is stored under the application's own directory, which resolves correctly now that
// Config::path handles this platform -- before that fix its writes went nowhere.

/// The address book as JSON: `{access_token, ab_entries:[...]}`.
///
/// Empty string when there is none. The entries carry the peer id, its alias, the account's tags
/// and the device's platform, so this is the whole book rather than just a list of ids.
#[napi(js_name = "mainLoadAb")]
pub fn main_load_ab() -> String {
    librustdesk::flutter_ffi::main_load_ab()
}

/// Replace the stored address book.
///
/// The account's book is fetched over HTTP by the front end -- it holds the login and talks to the
/// API server -- and then handed here, which is also how the desktop client does it. The core
/// stores it so aliases, tags and remembered passwords survive a restart.
#[napi(js_name = "mainSaveAb")]
pub fn main_save_ab(json: String) {
    librustdesk::flutter_ffi::main_save_ab(json)
}

/// Favourited peer ids, as a JSON array.
///
/// The core also has a `main_load_fav_peers`, but it returns nothing and pushes its answer onto
/// Flutter's global event stream, which HarmonyOS has no channel for. This reads the same store
/// and returns it, so the call fits the synchronous shape the rest of this bridge uses.
#[napi(js_name = "mainLoadFavPeerIds")]
pub fn main_load_fav_peer_ids() -> String {
    serde_json::to_string(&librustdesk::flutter_ffi::main_get_fav()).unwrap_or_default()
}

/// Stored peers with their details, as a JSON array.
///
/// `filter` is a JSON array of peer ids to restrict the result to, or an empty array for all of
/// them. That is also how the favourites list is built -- the same call with the favourite ids --
/// rather than a separate code path. Each entry carries id, alias, username, hostname and
/// platform.
#[napi(js_name = "mainLoadPeers")]
pub fn main_load_peers(filter: String) -> String {
    librustdesk::flutter_ffi::main_load_recent_peers_for_ab(filter)
}

/// Set the local name for a peer.
#[napi(js_name = "mainSetPeerAlias")]
pub fn main_set_peer_alias(id: String, alias: String) {
    librustdesk::flutter_ffi::main_set_peer_alias(id, alias)
}

/// Whether a peer is known to the core -- in the address book, favourited or recent.
#[napi(js_name = "mainPeerExists")]
pub fn main_peer_exists(id: String) -> bool {
    librustdesk::flutter_ffi::main_peer_exists(id)
}

/// Whether a password is stored for a peer, so the UI can tell "connect" from "connect and ask".
#[napi(js_name = "mainPeerHasPassword")]
pub fn main_peer_has_password(id: String) -> bool {
    librustdesk::flutter_ffi::main_peer_has_password(id)
}

/// Forget the password the core holds for a peer.
///
/// The password exists in two places and this clears one of them. The core keeps it in
/// `PeerConfig::password` -- that is what `main_peer_has_password` reports, and what the key glyph
/// on a device card means -- while this app keeps its own copy under a preferences key that the
/// session actually sends. Forgetting only the app's copy left the glyph showing a password that
/// was no longer there. The caller clears both.
#[napi(js_name = "mainForgetPassword")]
pub fn main_forget_password(id: String) {
    librustdesk::flutter_ffi::main_forget_password(id)
}

/// Forget everything stored against a peer on this device: its alias, note and saved password.
///
/// This is the local half of "remove this device". It touches only this device's own store; the
/// account's address book lives on the server and is deleted through the API (see
/// `AccountService.deleteAddressBookPeers`), exactly as the desktop client splits the two. The app
/// is a client, not a host, so there is nothing else about the peer to forget here.
#[napi(js_name = "mainRemovePeer")]
pub fn main_remove_peer(id: String) {
    librustdesk::flutter_ffi::main_remove_peer(id)
}

/// The favourited peer ids.
///
/// Needed as a read so a favourite can be removed by rewriting the list: the core's
/// `main_store_fav` replaces the whole set, and the HarmonyOS client has no global event stream to
/// learn the current set from.
#[napi(js_name = "mainGetFavPeerIds")]
pub fn main_get_fav_peer_ids() -> Vec<String> {
    librustdesk::flutter_ffi::main_get_fav()
}

/// Replace the favourited peer ids.
#[napi(js_name = "mainStoreFavPeerIds")]
pub fn main_store_fav_peer_ids(ids: Vec<String>) {
    librustdesk::flutter_ffi::main_store_fav(ids)
}

/// A per-peer option. Keys are the core's, as with the global options.
#[napi(js_name = "mainGetPeerOption")]
pub fn main_get_peer_option(id: String, key: String) -> String {
    librustdesk::flutter_ffi::main_get_peer_option(id, key)
}

/// Ask the server which of these peers are online.
///
/// The answer does not come back from this call: it is a query against the rendezvous server, so
/// it arrives as an event on the queue the front end already polls, named
/// `callback_query_onlines` with `onlines` and `offlines` as comma-separated id lists. The Flutter
/// client receives the same payload through its global event stream.
/// Hand the query to the core's presence thread; the answer arrives as an event.
///
/// Nothing is returned on purpose: ArkTS cannot use an answer that comes later, and the ids are
/// already validated by the caller.
#[napi(js_name = "queryOnlines")]
pub fn query_onlines(ids: Vec<String>) {
    librustdesk::flutter_ffi::query_onlines(ids)
}
/// Set a per-peer option.
#[napi(js_name = "mainSetPeerOption")]
pub fn main_set_peer_option(id: String, key: String, value: String) {
    librustdesk::flutter_ffi::main_set_peer_option(id, key, value)
}

/// Read a *default* option: the value a new session starts from.
///
/// A separate store from the one `mainGetOptionSync` reads, and not interchangeable with it. The
/// core's `default_disable_clipboard()` and friends are `UserDefaultConfig::read(key) == "Y"`, so
/// a setting written through `mainSetOption` is never seen by a new session -- it looks saved and
/// changes nothing. This is the call the desktop client's settings page uses for the same reason.
#[napi(js_name = "mainGetUserDefaultOption")]
pub fn main_get_user_default_option(key: String) -> String {
    librustdesk::flutter_ffi::main_get_user_default_option(key).0
}

/// Write a default option; see `main_get_user_default_option`.
#[napi(js_name = "mainSetUserDefaultOption")]
pub fn main_set_user_default_option(key: String, value: String) {
    librustdesk::flutter_ffi::main_set_user_default_option(key, value)
}
