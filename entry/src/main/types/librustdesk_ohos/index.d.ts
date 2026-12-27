/**
 * Type declaration for the RustDesk Node-API module.
 *
 * HarmonyOS requires a module's shape to be declared before ArkTS can import the native
 * library; without this file hvigor warns that the module "is not verified" and the default
 * import resolves to undefined at runtime. Names and arities here must match the Rust
 * `#[napi]` members in flutter/ohos/native/src/lib.rs -- a mismatch is a compile error in
 * ArkTS, which is the point.
 */

export declare const bridgeVersion: () => string;

// Core / app identity
export declare const mainGetVersion: () => string;
export declare const mainGetBuildDate: () => string;
export declare const mainGetAppName: () => string;

// Local device
export declare const mainGetMyId: () => string;
export declare const mainGetUuid: () => string;

// Connection state
export declare const mainIsUsingPublicServer: () => boolean;
export declare const mainGetConnectStatus: () => string;
export declare const mainGetApiServer: () => string;
export declare const mainGetLastRemoteId: () => string;

// Peers and options
export declare const mainGetLanPeers: () => string;
export declare const mainGetNewStoredPeers: () => string;
export declare const mainGetOptionSync: (key: string) => string;

// Translates a text the core has handed the UI. The core sends its messages in English -- that
// wording is the key into its own language tables -- so every string it produces has to come
// through here before it is shown.
export declare const translate: (name: string, locale: string) => string;

// Writing options. Without these the UI could read the core's configuration but never
// change it, so a self-hosted server set in the app would never reach the core.
export declare const mainSetOption: (key: string, value: string) => void;

// Local options: this device's own settings, separate from the synchronised configuration. The
// account token lives here, which is where the core looks for it when building an authenticated
// request.
export declare const mainGetLocalOption: (key: string) => string;
export declare const mainSetLocalOption: (key: string, value: string) => void;

// Address book, favourites and per-peer data. Read from the core because the core is what the
// account syncs into and where an alias or a remembered password lives.
export declare const mainLoadAb: () => string;
export declare const mainSaveAb: (json: string) => void;
/** Favourite peer ids, as a JSON array. */
export declare const mainLoadFavPeerIds: () => string;
/** Stored peers with details; `filter` is a JSON array of ids, or empty for all. */
export declare const mainLoadPeers: (filter: string) => string;
export declare const mainSetPeerAlias: (id: string, alias: string) => void;
export declare const mainPeerExists: (id: string) => boolean;
export declare const mainPeerHasPassword: (id: string) => boolean;
/** Forget the password the core holds for a peer; see the native doc for why there are two. */
export declare const mainForgetPassword: (id: string) => void;
/**
 * Forget this device's local record of a peer: alias, note and saved password.
 *
 * The account's address book is separate and lives on the server; deleting from it goes through
 * the API, as `deleteAddressBookPeers` in AccountService does.
 */
export declare const mainRemovePeer: (id: string) => void;
/** Favourite peer ids, for rewriting the set when one is removed. */
export declare const mainGetFavPeerIds: () => string[];
/** Replace the favourite peer ids. */
export declare const mainStoreFavPeerIds: (ids: string[]) => void;
export declare const mainGetPeerOption: (id: string, key: string) => string;
export declare const mainSetPeerOption: (id: string, key: string, value: string) => void;
/** Default options: what a new session starts from, a store separate from mainGetOptionSync. */
export declare const mainGetUserDefaultOption: (key: string) => string;
export declare const mainSetUserDefaultOption: (key: string, value: string) => void;
/**
 * Ask the server which of these peers are online.
 *
 * The answer is not returned here: it is a query against the rendezvous server and arrives as an
 * event on the queue pollUiEvents drains, named `callback_query_onlines` with `onlines` and
 * `offlines` as comma-separated id lists.
 */
export declare const queryOnlines: (ids: string[]) => void;

// Core lifecycle. Must run before any other call: until it does, the core has no directory
// to write to, so the device id is regenerated each launch and nothing is persisted.
export declare const mainSetHomeDir: (home: string) => void;
/// The directory the core writes to, which is where a file browser starts.
export declare const mainGetHomeDir: () => string;
export declare const mainDeviceId: (id: string) => void;
export declare const mainDeviceName: (name: string) => void;
export declare const mainInit: (appDir: string, customClientConfig: string) => void;
export declare const mainGetAsyncStatus: () => string;
export declare const mainGetError: () => string;
export declare const mainGetTemporaryPassword: () => string;
export declare const mainUpdateTemporaryPassword: () => void;

// Sessions and video. Session ids are UUID strings; ArkTS generates one per connect.
//
// No frame crosses this boundary: the picture goes from the core straight into the XComponent's
// surface on the core's own render thread (see the video surface section below), and pollUiEvents
// carries only status.
export declare const sessionAddSync: (
  sessionId: string, id: string,
  isFileTransfer: boolean, isViewCamera: boolean, isPortForward: boolean,
  isRdp: boolean, isTerminal: boolean,
  switchUuid: string, forceRelay: boolean,
  password: string, isSharedPassword: boolean
) => string;
export declare const sessionStart: (sessionId: string, id: string) => string;
export declare const sessionClose: (sessionId: string) => void;
export declare const sessionIsConnected: (sessionId: string) => boolean;
// Answers the peer's password challenge. The peer asks after the connection is made, and the core
// waits for this before going further.
export declare const sessionLogin: (sessionId: string, osUsername: string, osPassword: string,
  password: string, remember: boolean) => void;
// Answers the peer's second-factor challenge. A different channel from sessionLogin: the code is
// not a password, and sending it as one fails every time.
export declare const sessionSend2fa: (sessionId: string, code: string, trustThisDevice: boolean) => void;
// Whether the peer offers "trust this device" for the code above.
export declare const sessionGetEnableTrustedDevices: (sessionId: string) => boolean;
export declare const pollUiEvents: () => string;

// Video surface. The XComponent hands out a surface and Rust writes frames into it directly, so
// no frame crosses this boundary -- which is why there is no per-frame call here.
export declare const videoSurfaceAttach: (surfaceId: string) => string;
export declare const videoStart: (sessionId: string, display: number) => string;
/// 0 fit, 1 fill, 2 one-to-one, 3 custom.
export declare const videoSetDisplayMode: (mode: number) => void;
/// The scale for mode 3, as a percentage. Clamped to 10..400 by the renderer.
export declare const videoSetDisplayScale: (percent: number) => void;
/// Shift the visible window over a custom-zoomed desktop by surface pixels (ignored outside mode
/// 3; clamped so the picture's own edges stop the pan).
export declare const videoSetDisplayPan: (x: number, y: number) => void;
/// The scale the last drawn frame was converted at, as a percentage of one to one. The front end
/// waits for this to become the scale it asked for before taking a pinch preview off.
export declare const videoDrawnScalePercent: () => number;
/// Forget a session id so the same id can connect again.
export declare const sessionForget: (sessionId: string) => void;
export declare const videoSurfaceDetach: () => void;

// Input. Positions are in the peer's coordinate space, which is why the display size is exposed
// first: a touch on the surface has to be scaled by displaySize / surfaceSize before it is sent.
export interface DisplaySize {
  width: number;
  height: number;
}

export declare const sessionGetDisplaySize: (sessionId: string, display: number) => DisplaySize | undefined;
export declare const sessionGetReverseMouseWheel: (sessionId: string) => string;
export declare const sessionSetReverseMouseWheel: (sessionId: string, value: string) => void;
export declare const sessionSendMouse: (sessionId: string, msg: string) => void;
export declare const sessionInputKey: (
  sessionId: string, name: string,
  down: boolean, press: boolean,
  alt: boolean, ctrl: boolean, shift: boolean, command: boolean
) => void;
export declare const sessionInputString: (sessionId: string, value: string) => void;

// Clipboard. ArkTS owns the system pasteboard, so text crosses in both directions instead of the
// core applying it -- the core's clipboard module is excluded for HarmonyOS, as for iOS.
export declare const clipboardTakePending: () => string;
export declare const clipboardSend: (text: string) => string;

// File transfer. A transfer is its own session kind, registered with sessionAddFileTransfer;
// operations after that are per-request, keyed by an actId the caller allocates, and the core
// answers with events on the UI queue rather than by returning from these calls.
/// A value the core keeps under a name, as a string. Empty when it has none.
export declare const mainGetCommonSync: (key: string) => string;
/// Write a line from the front end into the core's log, which is readable over hdc.
export declare const debugLog: (message: string) => void;
export declare const sessionAddFileTransfer: (sessionId: string, id: string, password: string) => string;
export declare const sessionSendFiles: (
  sessionId: string, actId: number, path: string, to: string,
  fileNum: number, includeHidden: boolean, isRemote: boolean, isDir: boolean
) => void;
export declare const sessionReadRemoteDir: (sessionId: string, path: string, includeHidden: boolean) => void;
/** Local listing returns synchronously; there is no round trip to wait for. */
export declare const sessionReadLocalDirSync: (sessionId: string, path: string, showHidden: boolean) => string;
export declare const sessionCreateDir: (sessionId: string, actId: number, path: string, isRemote: boolean) => void;
export declare const sessionRemoveFile: (
  sessionId: string, actId: number, path: string, fileNum: number, isRemote: boolean
) => void;
export declare const sessionCancelJob: (sessionId: string, actId: number) => void;
/** Scans the directory first and reports; the removal follows once the caller confirms. */
export declare const sessionRemoveDirAll: (
  sessionId: string, actId: number, path: string, isRemote: boolean, showHidden: boolean
) => void;
/** Remove the directory itself once the scanned files have been deleted. */
export declare const sessionRemoveDir: (
  sessionId: string, actId: number, path: string, isRemote: boolean
) => void;
export declare const sessionRenameFile: (
  sessionId: string, actId: number, path: string, newName: string, isRemote: boolean
) => void;
export declare const sessionSetConfirmOverrideFile: (
  sessionId: string, actId: number, fileNum: number,
  needOverride: boolean, remember: boolean, isUpload: boolean
) => void;

// Rendering
export declare const getNextTextureKey: () => number;

// Sessions
export declare const peerGetSessionsCount: (id: string, connType: number) => number;
export declare const sessionGetIsRecording: (sessionId: string) => boolean;
export declare const sessionGetToggleOptionSync: (sessionId: string, arg: string) => boolean;
export declare const sessionToggleOption: (sessionId: string, value: string) => void;

// Picture quality, size and displays -- what the session toolbar is built from.
export declare const sessionSetImageQuality: (sessionId: string, value: string) => void;
export declare const sessionGetImageQuality: (sessionId: string) => string;
export declare const sessionSetCustomQuality: (sessionId: string, quality: number) => void;
export declare const sessionSetCustomFps: (sessionId: string, fps: number) => void;
/// [quality, fps], or [0, 0] when the custom setting is not in use.
export declare const sessionGetCustomQuality: (sessionId: string) => number[];
// How big the peer's display is, in the peer's own pixels. The core keeps it and reports it back,
// and both the pointer overlay and the touch mapping read it.
export declare const sessionSetSize: (sessionId: string, display: number, width: number, height: number) => void;
export declare const sessionSwitchDisplay: (sessionId: string, displaysJson: string) => void;
export declare const sessionAlternativeCodecs: (sessionId: string) => string;
export declare const sessionChangeResolution: (sessionId: string, display: number, width: number, height: number) => void;
/// Ask the peer for a fresh frame -- the original client's "Refresh".
export declare const sessionRefresh: (sessionId: string, display: number) => void;
export declare const sessionPeerOption: (sessionId: string, name: string, value: string) => void;
export declare const sessionChangePreferCodec: (sessionId: string) => void;
export declare const sessionGetOption: (sessionId: string, arg: string) => string;
export declare const sessionRestartRemoteDevice: (sessionId: string) => void;
export declare const sessionLockScreen: (sessionId: string) => void;
/** Returns whether the session existed and the request was queued (not that the peer answered). */
export declare const sessionTakeScreenshot: (sessionId: string, display: number) => boolean;
export declare const sessionCtrlAltDel: (sessionId: string) => void;
export declare const sessionSwitchSides: (sessionId: string) => void;
export declare const sessionSendNote: (sessionId: string, note: string) => void;
