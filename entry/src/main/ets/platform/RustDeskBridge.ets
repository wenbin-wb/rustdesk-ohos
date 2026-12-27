/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * Typed facade over the RustDesk Node-API bridge.
 *
 * The Rust core (librustdesk.so) plus its N-API wrapper are built by
 * flutter/ohos/build_bridge.ps1 into `librustdesk_ohos.so`, which HarmonyOS loads from
 * entry/src/main/libs/arm64-v8a. That module's members are Rust `#[napi]` functions, so
 * their names and types are fixed on the other side; this file mirrors them once, with
 * types, so pages and components never touch the raw import.
 *
 * Only the functions the bridge currently exports are declared. Keeping the interface
 * exact means a name or arity drift shows up as a compile error here rather than as a
 * failure at runtime on device.
 */

import nativeModule from 'librustdesk_ohos.so';
import { i18n } from '@kit.LocalizationKit';

/** The peer's display size, in the peer's own pixels. */
export interface DisplaySize {
  width: number;
  height: number;
}

/** Shape of the module built from flutter/ohos/native/src/lib.rs. */
interface RustDeskNative {
  // --- module identity -------------------------------------------------------
  bridgeVersion(): string;

  // --- core / app identity ---------------------------------------------------
  mainGetVersion(): string;
  mainGetBuildDate(): string;
  mainGetAppName(): string;

  // --- local device ----------------------------------------------------------
  /** This device's RustDesk ID, i.e. what a peer types to reach it. */
  mainGetMyId(): string;
  mainGetUuid(): string;

  // --- connection state ------------------------------------------------------
  mainIsUsingPublicServer(): boolean;
  mainGetConnectStatus(): string;
  mainGetApiServer(): string;
  mainGetLastRemoteId(): string;

  // --- peers and options -----------------------------------------------------
  /** Serialised JSON: peers discovered on the LAN. */
  mainGetLanPeers(): string;
  /** Serialised JSON: the stored address book. */
  mainGetNewStoredPeers(): string;
  mainGetOptionSync(key: string): string;
  mainSetOption(key: string, value: string): void;
  mainGetLocalOption(key: string): string;
  mainSetLocalOption(key: string, value: string): void;
  mainLoadAb(): string;
  mainSaveAb(json: string): void;
  mainLoadFavPeerIds(): string;
  mainLoadPeers(filter: string): string;
  mainSetPeerAlias(id: string, alias: string): void;
  mainPeerExists(id: string): boolean;
  mainPeerHasPassword(id: string): boolean;
  /** Forget the password the core holds for a peer. The app keeps its own copy separately. */
  mainForgetPassword(id: string): void;
  /**
   * Forget this device's local record of a peer: alias, note and saved password.
   *
   * The account's address book is separate and lives on the server; deleting from it goes through
   * the API, as `deleteAddressBookPeers` in AccountService does.
   */
  mainRemovePeer(id: string): void;
  /** The favourited peer ids, so one can be removed by rewriting the set. */
  mainGetFavPeerIds(): string[];
  /** Replace the favourited peer ids. */
  mainStoreFavPeerIds(ids: string[]): void;
  mainGetPeerOption(id: string, key: string): string;
  mainSetPeerOption(id: string, key: string, value: string): void;
  /** Default options: what a new session starts from. A different store from mainGetOptionSync. */
  mainGetUserDefaultOption(key: string): string;
  mainSetUserDefaultOption(key: string, value: string): void;
  queryOnlines(ids: string[]): void;
  mainSetHomeDir(home: string): void;
  mainGetHomeDir(): string;
  mainDeviceId(id: string): void;
  mainDeviceName(name: string): void;
  mainInit(appDir: string, customClientConfig: string): void;
  mainGetAsyncStatus(): string;
  mainGetError(): string;
  mainGetTemporaryPassword(): string;
  mainUpdateTemporaryPassword(): void;

  sessionAddSync(
    sessionId: string, id: string,
    isFileTransfer: boolean, isViewCamera: boolean, isPortForward: boolean,
    isRdp: boolean, isTerminal: boolean,
    switchUuid: string, forceRelay: boolean,
    password: string, isSharedPassword: boolean
  ): string;
  sessionStart(sessionId: string, id: string): string;
  sessionClose(sessionId: string): void;
  sessionIsConnected(sessionId: string): boolean;
  pollUiEvents(): string;
  /**
   * Supply the password for a session the peer has challenged.
   *
   * Distinct from the password given at connect time: that one is what the user typed before the
   * session existed, while this is the answer to a challenge the peer issues once it does -- a
   * wrong password, a missing one, or a second factor. The core holds the login attempt open until
   * one of these arrives.
   */
  sessionLogin(sessionId: string, osUsername: string, osPassword: string, password: string,
    remember: boolean): void;
  /**
   * Answer a second-factor challenge.
   *
   * Not a password, and not a substitute for {@link sessionLogin}: the peer that asks for a code
   * has already accepted the password, and the code travels in its own message. See
   * `sessionSend2fa` below.
   */
  sessionSend2fa(sessionId: string, code: string, trustThisDevice: boolean): void;
  /** Whether the peer offers "trust this device" for the code above. */
  sessionGetEnableTrustedDevices(sessionId: string): boolean;
  /**
   * Translate a text the core produced.
   *
   * The core does not translate its own messages: it sends them in English, which doubles as the
   * key into its language tables, and expects the front end to look them up. Every string it hands
   * over -- dialog titles and bodies, toasts -- has to come through here or it shows in English.
   */
  translate(name: string, locale: string): string;
  videoSurfaceAttach(surfaceId: string): string;
  videoStart(sessionId: string, display: number): string;
  videoSetDisplayMode(mode: number): void;
  videoSetDisplayScale(percent: number): void;
  videoSetDisplayPan(x: number, y: number): void;
  videoDrawnScalePercent(): number;
  sessionForget(sessionId: string): void;
  videoSurfaceDetach(): void;
  sessionGetDisplaySize(sessionId: string, display: number): DisplaySize | undefined;
  sessionGetReverseMouseWheel(sessionId: string): string;
  sessionSetReverseMouseWheel(sessionId: string, value: string): void;
  sessionSendMouse(sessionId: string, msg: string): void;
  sessionInputKey(
    sessionId: string, name: string,
    down: boolean, press: boolean,
    alt: boolean, ctrl: boolean, shift: boolean, command: boolean
  ): void;
  sessionInputString(sessionId: string, value: string): void;
  clipboardTakePending(): string;
  clipboardSend(text: string): string;
  mainGetCommonSync(key: string): string;
  debugLog(message: string): void;
  sessionAddFileTransfer(sessionId: string, id: string, password: string): string;
  sessionSendFiles(sessionId: string, actId: number, path: string, to: string,
                   fileNum: number, includeHidden: boolean, isRemote: boolean,
                   isDir: boolean): void;
  sessionReadRemoteDir(sessionId: string, path: string, includeHidden: boolean): void;
  sessionReadLocalDirSync(sessionId: string, path: string, showHidden: boolean): string;
  sessionCreateDir(sessionId: string, actId: number, path: string, isRemote: boolean): void;
  sessionRemoveFile(sessionId: string, actId: number, path: string, fileNum: number, isRemote: boolean): void;
  sessionCancelJob(sessionId: string, actId: number): void;
  sessionRemoveDirAll(sessionId: string, actId: number, path: string, isRemote: boolean, showHidden: boolean): void;
  sessionRemoveDir(sessionId: string, actId: number, path: string, isRemote: boolean): void;
  sessionRenameFile(sessionId: string, actId: number, path: string, newName: string, isRemote: boolean): void;
  sessionSetConfirmOverrideFile(sessionId: string, actId: number, fileNum: number,
                                needOverride: boolean, remember: boolean, isUpload: boolean): void;

  // --- rendering -------------------------------------------------------------
  /** Next texture key to register an XComponent surface under. */
  getNextTextureKey(): number;

  // --- sessions --------------------------------------------------------------
  peerGetSessionsCount(id: string, connType: number): number;
  sessionGetIsRecording(sessionId: string): boolean;
  sessionGetToggleOptionSync(sessionId: string, arg: string): boolean;
  sessionToggleOption(sessionId: string, value: string): void;
  sessionSetImageQuality(sessionId: string, value: string): void;
  sessionGetImageQuality(sessionId: string): string;
  sessionSetCustomQuality(sessionId: string, quality: number): void;
  sessionSetCustomFps(sessionId: string, fps: number): void;
  sessionGetCustomQuality(sessionId: string): number[];
  sessionSetSize(sessionId: string, display: number, width: number, height: number): void;
  sessionSwitchDisplay(sessionId: string, displaysJson: string): void;
  sessionAlternativeCodecs(sessionId: string): string;
  sessionChangeResolution(sessionId: string, display: number, width: number, height: number): void;
  sessionRefresh(sessionId: string, display: number): void;
  sessionPeerOption(sessionId: string, name: string, value: string): void;
  sessionChangePreferCodec(sessionId: string): void;
  sessionGetOption(sessionId: string, arg: string): string;
  sessionRestartRemoteDevice(sessionId: string): void;
  sessionLockScreen(sessionId: string): void;
  sessionTakeScreenshot(sessionId: string, display: number): boolean;
  sessionCtrlAltDel(sessionId: string): void;
  sessionSwitchSides(sessionId: string): void;
  sessionSendNote(sessionId: string, note: string): void;
}

const native: RustDeskNative = nativeModule as RustDeskNative;

/**
 * Read this device's RustDesk ID.
 *
 * Returns an empty string if the core has no ID yet, which is the case before the core is
 * initialised. Callers should treat that as "not ready" rather than as an error.
 */
export function getMyId(): string {
  return native.mainGetMyId();
}

/**
 * This device's hardware uuid.
 *
 * What the account server uses to tell one device from another, and what the sign-in request
 * carries. Read from the core rather than generated, so the server keeps a single view of this
 * device instead of seeing a new one on every launch.
 */
export function getUuid(): string {
  return native.mainGetUuid();
}

/** The core's version, e.g. for an about panel. */
export function getCoreVersion(): string {
  return native.mainGetVersion();
}

/** The bridge's own version, for confirming which .so a device is running. */
export function getBridgeVersion(): string {
  return native.bridgeVersion();
}

/** Build date of the linked core. */
export function getCoreBuildDate(): string {
  return native.mainGetBuildDate();
}

/** Product name as the core reports it. */
export function getAppName(): string {
  return native.mainGetAppName();
}

/** Whether the session is routed through the public rendezvous/relay servers. */
export function isUsingPublicServer(): boolean {
  return native.mainIsUsingPublicServer();
}

/**
 * Serialised connection status.
 *
 * Has no caller, and it should not get one back without a change on the core side first. On
 * HarmonyOS `main_get_connect_status` returns `{"status_num":N}` -- a JSON object, because the
 * mobile branch reports a number rather than the desktop's prose. The session page used to pass
 * that straight to the status line as if it were a sentence, and the comment there claimed the
 * core's wording was "English", which was true of the desktop branch and of nothing this build
 * runs. It was also dead twice over: the guard was `!statusReported`, and the first frame sets
 * that flag, so the line had already been replaced before this could ever run.
 *
 * Kept rather than deleted because removing it means changing the native export too, and this
 * checkout has no Rust toolchain to rebuild and verify the module against.
 */
export function getConnectStatus(): string {
  return native.mainGetConnectStatus();
}

/** The configured API server. */
export function getApiServer(): string {
  return native.mainGetApiServer();
}

/** The last remote ID this device connected to. */
export function getLastRemoteId(): string {
  return native.mainGetLastRemoteId();
}

/**
 * Serialised address book of stored peers.
 *
 * No caller. Kept because removing it means dropping the native export too, and this checkout has
 * no Rust toolchain to rebuild and verify the module against; the surface check counts the three
 * layers, so they have to move together. See getConnectStatus for the same situation.
 */
export function getStoredPeers(): string {
  return native.mainGetNewStoredPeers();
}

/** Serialised list of peers discovered on the LAN. */
export function getLanPeers(): string {
  return native.mainGetLanPeers();
}

/**
 * Peers discovered on the local network, parsed.
 *
 * Discovery is the core's: it listens for RustDesk's LAN announcements. The list is read from the
 * core's store rather than held here, so it reflects what the core currently knows rather than a
 * snapshot taken when the page was built.
 */
export interface LanPeer {
  id: string;
  username: string;
  hostname: string;
  platform: string;
}

export function getLanPeerList(): LanPeer[] {
  const raw = native.mainGetLanPeers();
  if (!raw || raw.length === 0) {
    return [];
  }
  try {
    const parsed = JSON.parse(raw) as LanPeer[];
    return parsed ? parsed : [];
  } catch (e) {
    return [];
  }
}

/**
 * Read one core option by key.
 *
 * The key vocabulary is the core's, e.g. `custom-rendezvous-server`, `relay-server`,
 * `api-server`, `key`. See libs/base/src/config/keys.rs for the authoritative list.
 */
export function getOption(key: string): string {
  return native.mainGetOptionSync(key);
}

/**
 * Write one core option.
 *
 * Deliberately the only option writer exposed. The bridge also has a bulk call, which assigns
 * the core's entire option map rather than merging and skips the per-key side effects below --
 * using it once would silently drop any option set elsewhere. Callers set one key at a time.
 *
 * Keys are the core's own option names (libs/base/src/config/keys.rs). An empty value clears
 * the option, which is how the core returns to its built-in default.
 */
export function setOption(key: string, value: string): void {
  native.mainSetOption(key, value);
}

/**
 * Read a default option: the value a new session starts from.
 *
 * A different store from {@link getOption}, and not interchangeable with it. The core derives a
 * session's starting state from `UserDefaultConfig` -- `default_disable_clipboard()` is
 * `UserDefaultConfig::read("disable_clipboard") == "Y"` -- so writing through {@link setOption}
 * looks saved and changes nothing about the next session. The desktop client's settings page uses
 * this pair for its own defaults for exactly that reason.
 *
 * Keys here use the core's own spelling, which differs between the two stores: this one has
 * `disable_clipboard`, the global option has `disable-clipboard`.
 */
export function getUserDefaultOption(key: string): string {
  return native.mainGetUserDefaultOption(key);
}

/** Write a default option; see {@link getUserDefaultOption}. */
export function setUserDefaultOption(key: string, value: string): void {
  native.mainSetUserDefaultOption(key, value);
}

// --- local options ------------------------------------------------------------

/** Read a local option: this device's own settings, not the synchronised configuration. */
export function getLocalOption(key: string): string {
  return native.mainGetLocalOption(key);
}

/** Set a local option. */
export function setLocalOption(key: string, value: string): void {
  native.mainSetLocalOption(key, value);
}

/**
 * The account token's key in the local options.
 *
 * Named here rather than repeated as a literal: the core and the desktop client look for the
 * token under this exact key when they build an authenticated request, and a typo would look like
 * "the account is signed in but every request is unauthorised".
 */
export const LOCAL_OPTION_ACCESS_TOKEN = 'access_token';

// --- address book -------------------------------------------------------------

/**
 * One entry in the account's address book.
 *
 * Every field is optional, and that is not defensive typing: the core serialises these structures
 * with `skip_serializing_if = "String::is_empty"`, so an empty field is *absent* from the JSON it
 * returns rather than present and empty. Declaring them as required would be a lie the compiler
 * believes and the runtime does not -- reading `.length` on one that happens to be empty is a
 * thrown exception, which is how this was found.
 */
export interface AbPeer {
  id?: string;
  username?: string;
  hostname?: string;
  alias?: string;
  platform?: string;
  tags?: string[];
  /** The stored peer password, which the account keeps so a connect need not ask for it. */
  password?: string;
  /** The peer's public key hash, used to pin the connection. */
  hash?: string;
  loginName?: string;
  forceAlwaysRelay?: boolean;
  /** Whether this peer is favourited, as the core stores it. */
  favorite?: boolean;
}

/** A stored peer as the core reports it. Omitted-when-empty, as above. */
export interface StoredPeerInfo {
  id?: string;
  username?: string;
  hostname?: string;
  alias?: string;
  platform?: string;
}

/** The address book as the core holds it. Omitted-when-empty, as above. */
export interface AddressBook {
  access_token?: string;
  ab_entries?: AbEntry[];
}

export interface AbEntry {
  guid?: string;
  name?: string;
  /** The tag names this book defines. */
  tags?: string[];
  /**
   * Tag colours as a JSON object of name to a 32-bit ARGB integer.
   *
   * A string rather than a map because that is the form the core stores and the desktop client
   * writes, so a book synced here reads identically there.
   */
  tag_colors?: string;
  peers?: AbPeer[];
}

/**
 * The address book the core has stored.
 *
 * This is the account's book once it has been synced -- see {@link saveAddressBook}. Empty
 * entries mean nothing has been synced yet, which is what a fresh install looks like.
 */
export function loadAddressBook(): AddressBook {
  const raw = native.mainLoadAb();
  if (!raw || raw.length === 0) {
    return { access_token: '', ab_entries: [] };
  }
  try {
    const parsed = JSON.parse(raw) as AddressBook;
    if (!parsed.ab_entries) {
      parsed.ab_entries = [];
    }
    return parsed;
  } catch (e) {
    return { access_token: '', ab_entries: [] };
  }
}

/**
 * Store the address book in the core.
 *
 * The front end fetches it over HTTP, because it holds the login and knows the API server; the
 * core keeps it so aliases, tags and remembered passwords survive a restart. The desktop client
 * does the same thing through the same call.
 */
export function saveAddressBook(book: AddressBook): void {
  native.mainSaveAb(JSON.stringify(book));
}

/** Favourite peer ids. */
export function loadFavouritePeerIds(): string[] {
  const raw = native.mainLoadFavPeerIds();
  if (!raw || raw.length === 0) {
    return [];
  }
  try {
    return JSON.parse(raw) as string[];
  } catch (e) {
    return [];
  }
}

/**
 * Stored peers with their details.
 *
 * `ids` restricts the result; pass an empty array for all of them. Favourites are this same call
 * with the favourite ids rather than a separate path.
 */
export function loadStoredPeers(ids: string[]): StoredPeerInfo[] {
  const raw = native.mainLoadPeers(JSON.stringify(ids));
  if (!raw || raw.length === 0) {
    return [];
  }
  try {
    return JSON.parse(raw) as StoredPeerInfo[];
  } catch (e) {
    return [];
  }
}

/** Set the local name for a peer. */
export function setPeerAlias(id: string, alias: string): void {
  native.mainSetPeerAlias(id, alias);
}

/** Whether a peer is known to the core at all. */
export function peerExists(id: string): boolean {
  return native.mainPeerExists(id);
}

/** Whether a password is stored for a peer, so the UI can skip asking for one. */
export function peerHasPassword(id: string): boolean {
  return native.mainPeerHasPassword(id);
}

/**
 * Forget the password the core holds for a peer.
 *
 * There are two copies: the core's `PeerConfig::password` -- which is what {@link peerHasPassword}
 * reports and what the key glyph means -- and this app's own preferences entry, which is the one a
 * session actually sends. Forgetting has to clear both, and only this one was reachable before.
 */
export function forgetPeerPassword(id: string): void {
  try {
    native.mainForgetPassword(id);
  } catch (e) {
    // As above: a session that is already gone has nothing to forget.
  }
}

/**
 * Forget this device's local record of a peer: alias, note and saved password.
 *
 * Only the local half. The account's address book is stored on the server, so removing a device
 * from it goes through the API -- see `deleteAddressBookPeers` in AccountService. The desktop
 * client splits the two the same way, by which list the row came from.
 */
export function removePeer(id: string): void {
  native.mainRemovePeer(id);
}

/** The favourited peer ids. */
export function getFavouritePeerIds(): string[] {
  return native.mainGetFavPeerIds();
}

/** Replace the favourited peer ids. */
export function storeFavouritePeerIds(ids: string[]): void {
  native.mainStoreFavPeerIds(ids);
}

/** A per-peer option. */
export function getPeerOption(id: string, key: string): string {
  return native.mainGetPeerOption(id, key);
}

/** Set a per-peer option. */
export function setPeerOption(id: string, key: string, value: string): void {
  native.mainSetPeerOption(id, key, value);
}
/**
 * Ask the server which of these peers are online.
 *
 * Nothing comes back from this call: it is a query against the rendezvous server, so the answer
 * arrives as an event on the queue {@link pollUiEvents} drains, named `callback_query_onlines`
 * with `onlines` and `offlines` as comma-separated id lists. The Flutter client receives the same
 * payload through its global event stream.
 */
export function queryOnlines(ids: string[]): void {
  native.queryOnlines(ids);
}

/**
 * Start the core.
 *
 * Must run once, before any other bridge call, or the core has no directory to write to and
 * nothing it stores survives the process: the device id is regenerated on every launch and
 * saved options are not found again. The order within is the one the Flutter client uses --
 * directories and identity first, then init.
 *
 * @param appDir the application's own data directory, from the ability context.
 * @param deviceName a display name; shown as this device's name to peers.
 */
export function initCore(appDir: string, deviceName: string): void {
  native.mainSetHomeDir(appDir);
  // DEVICE_ID is written but not read anywhere in the core today; an empty value leaves it at
  // its default, and the real id comes from the core's own generated id. Passed for parity
  // with the Flutter init sequence in case that changes.
  native.mainDeviceId('');
  native.mainDeviceName(deviceName);
  native.mainInit(appDir, '');
}

/** The core's asynchronous job status, polled while starting up. */
export function getAsyncStatus(): string {
  return native.mainGetAsyncStatus();
}

/** The last error the core recorded, empty when there is none. */
export function getLastError(): string {
  return native.mainGetError();
}

/** This device's one-time password. Empty until the core has generated one. */
export function getTemporaryPassword(): string {
  return native.mainGetTemporaryPassword();
}

/** Invalidate the current one-time password and generate a new one. */
export function updateTemporaryPassword(): void {
  native.mainUpdateTemporaryPassword();
}

// --- sessions and video -------------------------------------------------------

/** What went wrong, or empty on success. The core reports failures as strings. */
export type CoreResult = string;

/**
 * Register a session with the core.
 *
 * `password` authorises the connection; `isSharedPassword` says it is the peer's one-time
 * password rather than its permanent one.
 */
export function sessionAdd(sessionId: string, id: string,
                           password: string, isSharedPassword: boolean): CoreResult {
  return native.sessionAddSync(
    sessionId, id,
    false, false, false, false, false,
    '', false,
    password, isSharedPassword
  );
}

/** Start connecting. Returns what went wrong, or empty on success. */
export function sessionStart(sessionId: string, id: string): CoreResult {
  return native.sessionStart(sessionId, id);
}

/** Close the session and release it, so the same id can be used again. */
export function sessionClose(sessionId: string): void {
  native.sessionClose(sessionId);
}

/** Whether a session currently has a live peer connection (HarmonyOS). */
export function sessionIsConnected(sessionId: string): boolean {
  try {
    return native.sessionIsConnected(sessionId);
  } catch (e) {
    return false;
  }
}

/**
 * Answer a session's password challenge.
 *
 * Called when the core reports that the peer wants a password: it holds the attempt open until one
 * of these arrives, so without this a wrong password simply stops the connection with nothing the
 * user can do about it.
 *
 * `remember` is passed through to the core, which is what makes the password usable for the next
 * connection; this app does not store it itself.
 */
export function sessionLogin(sessionId: string, password: string, remember: boolean): void {
  // The OS account fields belong to the peer's own login screen, which this client does not drive.
  native.sessionLogin(sessionId, '', '', password, remember);
}

/**
 * Answer the peer's second-factor challenge with a code.
 *
 * The peer that asks for this has already accepted the password, and it verifies the code against
 * its own second factor -- not against the password. Sending a code through {@link sessionLogin}
 * therefore fails every time, which is what made a peer with two-step verification unreachable.
 *
 * `trustThisDevice` asks the peer to remember this machine, so the next connection skips the code;
 * the peer only honours it when it offers the option, which is what
 * {@link sessionGetEnableTrustedDevices} answers.
 */
export function sessionSend2fa(sessionId: string, code: string, trustThisDevice: boolean): void {
  native.sessionSend2fa(sessionId, code, trustThisDevice);
}

/**
 * Whether the peer offers to remember this device after a second factor.
 *
 * Read through a guard: it is only ever called to decide whether to draw a checkbox, and a peer
 * that has not got that far -- or a bridge that cannot answer -- should hide the option rather
 * than take the session down.
 */
export function sessionGetEnableTrustedDevices(sessionId: string): boolean {
  try {
    return native.sessionGetEnableTrustedDevices(sessionId);
  } catch (e) {
    return false;
  }
}

/**
 * Translate a text the core produced.
 *
 * The core hands its messages over in English and leaves the lookup to the front end -- that
 * wording is the key into its language tables. Passing the device's language through gives the same
 * result the Flutter client shows. An unknown locale falls back inside the core, so this needs no
 * guarding of its own beyond the bridge call itself.
 */
export function translateCore(name: string): string {
  try {
    return native.translate(name, deviceLanguage());
  } catch (e) {
    // A message is not worth a crash: the untranslated text is still readable.
    return name;
  }
}

/**
 * The device's language, in the form the core's tables are keyed by.
 *
 * HarmonyOS reports tags like "zh-Hans-CN"; the core's resolver wants "zh-cn" or "zh-tw" for
 * Chinese and a bare code otherwise. Anything it does not recognise it resolves to English itself,
 * so only the Chinese split -- which it cannot infer from the tag alone, since both are "zh" --
 * needs deciding here.
 */
let cachedLanguage: string = '';
function deviceLanguage(): string {
  if (cachedLanguage.length > 0) {
    return cachedLanguage;
  }
  let tag = '';
  try {
    tag = i18n.System.getSystemLanguage();
  } catch (e) {
    tag = '';
  }
  const lower = tag.toLowerCase();
  if (lower.startsWith('zh')) {
    // Traditional is written as zh-Hant / zh-TW / zh-HK; everything else Chinese is simplified.
    const traditional = lower.includes('hant') || lower.includes('tw') || lower.includes('hk');
    cachedLanguage = traditional ? 'zh-tw' : 'zh-cn';
  } else {
    cachedLanguage = lower.split('-')[0];
  }
  return cachedLanguage;
}

/**
 * Which screen the core's UI events are being drained for.
 *
 * Nothing reads this, and nothing on the core side knows it exists: `ohos_take_ui_events` takes
 * the whole queue with no notion of an owner, and there is no native call that would carry one.
 * So these are not a contract with the core -- they are a record, kept because the bus still
 * reports who is in front and that is worth being able to read back in a log.
 *
 * It used to arbitrate between three screens that each drained the queue on their own timer:
 * whoever ran first took everything, so an open session lost its events to the address book's
 * poll. That arbitration is gone with the per-page polling; the bus owns the queue now and hands
 * each event to the subscribers in front-to-back order itself.
 *
 * It is deliberately NOT consulted for that order. The bus knows its subscribers; asking this
 * stack would mean the two could disagree, and one list deciding nothing is better than two
 * lists deciding different things.
 */
let eventOwnerStack: string[] = [];

/** Claim the queue for a screen. Called by the event bus, not by pages. */
export function pushEventOwner(owner: string): void {
  eventOwnerStack.push(owner);
}

/**
 * Give the claim back.
 *
 * A stack rather than a single value: a file page can be opened on top of a session, and when it
 * closes the session is still in front. The last match is removed, so a screen that is opened twice
 * does not take the claim with it the first time it closes.
 */
export function popEventOwner(owner: string): void {
  const at = eventOwnerStack.lastIndexOf(owner);
  if (at >= 0) {
    eventOwnerStack.splice(at, 1);
  }
}

/**
 * Forget a session id, so the same id can connect again.
 *
 * The core starts a connection once per id. Reconnecting reuses the id on purpose -- it keeps the
 * rest of the page's state -- so the core has to be told first, or the start is ignored and the
 * page waits for a connection nobody dialled.
 */
export function forgetSession(sessionId: string): void {
  try {
    native.sessionForget(sessionId);
  } catch (e) {
    // As above.
  }
}

/** Drain the core's UI events. They carry status only; the picture comes from the surface. */
export function pollUiEvents(): string[] {
  const raw = native.pollUiEvents();
  if (!raw || raw.length === 0) {
    return [];
  }
  try {
    return JSON.parse(raw) as string[];
  } catch (e) {
    return [];
  }
}

/**
 * Bind the surface an XComponent created and start drawing into it.
 *
 * Returns what went wrong, or empty on success. Frames do not come back through ArkTS -- the
 * core writes them straight into the surface -- so this is the whole per-session video setup.
 */
export function videoAttachAndStart(surfaceId: string, sessionId: string, display: number): CoreResult {
  const err = native.videoSurfaceAttach(surfaceId);
  if (err.length > 0) {
    return err;
  }
  return native.videoStart(sessionId, display);
}

/**
 * How the desktop is fitted into the surface.
 *
 * The renderer scales, so these are its three answers rather than a scale factor the front end
 * computes: it is the only side that knows the frame's size and the surface buffer's at once.
 */
export const DISPLAY_FIT = 0;
export const DISPLAY_FILL = 1;
export const DISPLAY_ORIGINAL = 2;
/** A scale the user chose. Only this one reads the scale set by setDisplayScale. */
export const DISPLAY_CUSTOM = 3;

/** The scale for DISPLAY_CUSTOM, as a percentage. 100 is one to one. */
export function setDisplayScale(percent: number): void {
  try {
    native.videoSetDisplayScale(percent);
  } catch (e) {
    // As above.
  }
}

/**
 * Shift the visible window over a custom-zoomed desktop by surface pixels.
 *
 * Only meaningful in DISPLAY_CUSTOM: the renderer ignores it in the other fits and clamps it to
 * the picture's own edges. The cached frame is redrawn, so no frame has to arrive from the peer.
 */
export function setDisplayPan(x: number, y: number): void {
  try {
    native.videoSetDisplayPan(Math.round(x), Math.round(y));
  } catch (e) {
    // As above.
  }
}

/**
 * The scale, in percent, that the frame currently on screen was converted at.
 *
 * The front end stretches that frame to preview a pinch, and the stretch must come off when a frame
 * at the new scale arrives -- otherwise the picture snaps back to the old size for a moment. This
 * is the only signal that says it has. Returns 0 when the renderer is unreachable, which reads as
 * "not yet" rather than as a wrong answer.
 */
export function drawnScalePercent(): number {
  try {
    return native.videoDrawnScalePercent();
  } catch (e) {
    return 0;
  }
}

/** Choose how the desktop is fitted. Takes effect on the next frame. */
export function setDisplayMode(mode: number): void {
  try {
    native.videoSetDisplayMode(mode);
  } catch (e) {
    // A mode that did not apply leaves the previous one in place, which still draws.
  }
}

/** Stop drawing and release the surface. */
export function videoDetach(): void {
  native.videoSurfaceDetach();
}

// --- input --------------------------------------------------------------------

/** The peer's display size, or undefined until the peer announces it. */
export function getDisplaySize(sessionId: string, display: number): DisplaySize | undefined {
  return native.sessionGetDisplaySize(sessionId, display);
}

// --- session options ----------------------------------------------------------

/**
 * Whether a session option is on.
 *
 * The names are the core's own, the same set the original client's settings page uses:
 * `show-remote-cursor`, `view-only`, `disable-audio`, `disable-clipboard`, `privacy-mode`,
 * `i444`, `reverse-mouse-wheel` and the rest.
 */
export function getToggleOption(sessionId: string, name: string): boolean {
  try {
    return native.sessionGetToggleOptionSync(sessionId, name);
  } catch (e) {
    return false;
  }
}

/**
 * Flip a session option, and report what it became.
 *
 * The core exposes a toggle rather than a setter, so the value is read back rather than assumed:
 * asking for something already set would turn it off. Reading back also means the caller's state
 * cannot drift from the core's.
 */
export function toggleOption(sessionId: string, name: string): boolean {
  try {
    native.sessionToggleOption(sessionId, name);
    return native.sessionGetToggleOptionSync(sessionId, name);
  } catch (e) {
    return getToggleOption(sessionId, name);
  }
}

// --- picture quality, size and displays ---------------------------------------

/** The quality names the core knows, and what each means to it. */
export const QUALITY_BEST = 'best';
export const QUALITY_BALANCED = 'balanced';
export const QUALITY_LOW = 'low';
export const QUALITY_CUSTOM = 'custom';

/** The quality in force, or empty before the core has one. */
export function getImageQuality(sessionId: string): string {
  try {
    return native.sessionGetImageQuality(sessionId);
  } catch (e) {
    return '';
  }
}

/** Ask for a quality by name. The core applies it to the live session. */
export function setImageQuality(sessionId: string, value: string): void {
  try {
    native.sessionSetImageQuality(sessionId, value);
  } catch (e) {
    // A quality that did not apply is not worth failing a session over.
  }
}

/**
 * The custom quality and its frame rate, as [quality, fps].
 *
 * The two travel together because the core treats them as one setting: choosing a custom quality
 * without a rate leaves the rate at whatever it was, and the dialog that edits them shows both.
 */
export function getCustomQuality(sessionId: string): number[] {
  try {
    const v = native.sessionGetCustomQuality(sessionId);
    return v.length >= 2 ? v : [0, 0];
  } catch (e) {
    return [0, 0];
  }
}

export function setCustomQuality(sessionId: string, quality: number): void {
  try {
    native.sessionSetCustomQuality(sessionId, quality);
  } catch (e) {
    // As above.
  }
}

export function setCustomFps(sessionId: string, fps: number): void {
  try {
    native.sessionSetCustomFps(sessionId, fps);
  } catch (e) {
    // As above.
  }
}

/**
 * Tell the core how big the peer's display is, in the peer's own pixels.
 *
 * The core keeps it and reports it back through getDisplaySize, which the pointer overlay and the
 * touch mapping both read. The size is the peer's, not the surface's: the original client passes
 * the display's width and height out of the peer info it was sent.
 *
 * No caller: the surface reports the size itself through its own callbacks, and the session page
 * reads it back with getDisplaySize. Kept for the same reason as getStoredPeers.
 */
export function setSurfaceSize(sessionId: string, display: number, width: number, height: number): void {
  try {
    native.sessionSetSize(sessionId, display, width, height);
  } catch (e) {
    // As above.
  }
}

/** Switch which of the peer's displays is shown. */
export function switchDisplay(sessionId: string, displays: number[]): void {
  try {
    native.sessionSwitchDisplay(sessionId, JSON.stringify(displays));
  } catch (e) {
    // As above.
  }
}

/** Which codecs the peer can also be asked for, as a JSON object. Empty when unknown. */
export function getAlternativeCodecs(sessionId: string): string {
  try {
    return native.sessionAlternativeCodecs(sessionId);
  } catch (e) {
    return '';
  }
}

// --- file transfer ------------------------------------------------------------
//
// A file transfer is its own session, not a mode of a remote desktop: it has its own connection,
// its own id (the `actId` these take) and its own events. Nothing here draws anything -- this is
// the layer between the core and whatever browser is built on top of it.

/**
 * The directory the core writes to.
 *
 * Where a file browser starts. An empty path is not a directory -- the core's own reader rejects
 * it -- so a browser that opened on nothing would show an error rather than a listing.
 */
export function getHomeDir(): string {
  try {
    return native.mainGetHomeDir();
  } catch (e) {
    return '';
  }
}

/**
 * Write a diagnostic line into the core's log.
 *
 * The front end's own log is not readable from outside, so a line written with hilog cannot be seen
 * when something has to be diagnosed on a device. This reaches the core's log file, which
 * `hdc file recv` can read. For diagnosing a fault, not for logging in production.
 */
export function debugLog(message: string): void {
  try {
    native.debugLog(message);
  } catch (e) {
    // A diagnostic that cannot be written is not worth throwing over.
  }
}

/**
 * The next file-transfer job id.
 *
 * Generated by the core and handed out one at a time -- it keeps the counter, not the caller --
 * and every operation on a transfer names the job it belongs to. Asking twice gives two different
 * ids, so one is taken per transfer and kept.
 */
export function nextTransferJobId(): number {
  try {
    const raw = native.mainGetCommonSync('transfer-job-id');
    const id = Number.parseInt(raw, 10);
    return Number.isFinite(id) && id > 0 ? id : 1;
  } catch (e) {
    return 1;
  }
}

/**
 * Open a file-transfer session to a peer. Empty string on success.
 *
 * Separate from the desktop session on purpose: the core treats it as a different connection type,
 * so it gets its own id and its own events.
 */
export function addFileTransferSession(sessionId: string, id: string, password: string): string {
  try {
    return native.sessionAddFileTransfer(sessionId, id, password);
  } catch (e) {
    return String(e);
  }
}

/** Ask for a directory on the peer. The listing arrives as a `file_dir` event. */
export function readRemoteDir(sessionId: string, path: string, includeHidden: boolean): void {
  try {
    native.sessionReadRemoteDir(sessionId, path, includeHidden);
  } catch (e) {
    // As above.
  }
}

/**
 * List a directory on this device. Returned rather than delivered as an event.
 *
 * The two panes disagree here because the core does: a local listing is a synchronous answer, and a
 * remote one is a round trip that has to come back on the event queue.
 */
export function readLocalDir(sessionId: string, path: string, showHidden: boolean): string {
  try {
    return native.sessionReadLocalDirSync(sessionId, path, showHidden);
  } catch (e) {
    return '';
  }
}

/**
 * Send files, or ask for them, depending on the direction.
 *
 * `isRemote` is which side the files are on: remote means downloading them to here, local means
 * uploading them there.
 */
export function sendFiles(sessionId: string, actId: number, path: string, to: string,
                          fileNum: number, includeHidden: boolean, isRemote: boolean,
                          isDir: boolean): void {
  try {
    native.sessionSendFiles(sessionId, actId, path, to, fileNum, includeHidden, isRemote, isDir);
  } catch (e) {
    // As above.
  }
}

/** Create a directory, on the peer or here. */
export function createDir(sessionId: string, actId: number, path: string, isRemote: boolean): void {
  try {
    native.sessionCreateDir(sessionId, actId, path, isRemote);
  } catch (e) {
    // As above.
  }
}

/** Delete a file, on the peer or here. */
export function removeFile(sessionId: string, actId: number, path: string, fileNum: number,
                           isRemote: boolean): void {
  try {
    native.sessionRemoveFile(sessionId, actId, path, fileNum, isRemote);
  } catch (e) {
    // As above.
  }
}

/** Stop one transfer job. The core tells the peer and drops the job from both sides. */
export function cancelJob(sessionId: string, actId: number): void {
  try {
    native.sessionCancelJob(sessionId, actId);
  } catch (e) {
    // As above.
  }
}

/** Delete a directory and everything in it. */
export function removeDirAll(sessionId: string, actId: number, path: string, isRemote: boolean,
                             showHidden: boolean): void {
  try {
    native.sessionRemoveDirAll(sessionId, actId, path, isRemote, showHidden);
  } catch (e) {
    // As above.
  }
}

/** Remove the directory itself once all of its scanned files are gone. */
export function removeDir(sessionId: string, actId: number, path: string, isRemote: boolean): void {
  try {
    native.sessionRemoveDir(sessionId, actId, path, isRemote);
  } catch (e) {
    // As above.
  }
}

/** Rename an entry, on the peer or here. */
export function renameFile(sessionId: string, actId: number, path: string, newName: string,
                           isRemote: boolean): void {
  try {
    native.sessionRenameFile(sessionId, actId, path, newName, isRemote);
  } catch (e) {
    // As above.
  }
}

/**
 * Answer a "this file already exists" question from the core.
 *
 * `remember` is what stops the peer asking again for every remaining file, which is the difference
 * between one dialog and one per file in a large transfer.
 */
export function confirmOverrideFile(sessionId: string, actId: number, fileNum: number,
                                    needOverride: boolean, remember: boolean,
                                    isUpload: boolean): void {
  try {
    native.sessionSetConfirmOverrideFile(sessionId, actId, fileNum, needOverride, remember, isUpload);
  } catch (e) {
    // As above.
  }
}

/** Ask the peer for a fresh frame. The original client's "Refresh". */
export function refreshVideo(sessionId: string, display: number): void {
  try {
    native.sessionRefresh(sessionId, display);
  } catch (e) {
    // As above.
  }
}

/**
 * A session option the peer reads, by the core's own name. Empty when unset.
 *
 * Named apart from the app-level getOption above: the two read different stores, and one name for
 * both would make a call site impossible to read.
 */
export function getSessionOption(sessionId: string, name: string): string {
  try {
    return native.sessionGetOption(sessionId, name);
  } catch (e) {
    return '';
  }
}

/**
 * Ask for a codec by name, then renegotiate.
 *
 * The two calls are one operation: the first records the preference, the second is what makes the
 * core act on it. Separating them leaves the preference set and the stream unchanged.
 */
export function setCodecPreference(sessionId: string, codec: string): void {
  try {
    native.sessionPeerOption(sessionId, 'codec-preference', codec);
    native.sessionChangePreferCodec(sessionId);
  } catch (e) {
    // As above.
  }
}

/** Ask the peer to lock its own screen. */
export function lockRemoteScreen(sessionId: string): void {
  try {
    native.sessionLockScreen(sessionId);
  } catch (e) {
    // As above.
  }
}

/**
 * Ask the peer to capture its screen. The peer decides where the file goes.
 *
 * Returns whether the request reached the core; the peer's answer arrives later, so this is not
 * a promise that a file was written.
 */
export function takeScreenshot(sessionId: string, display: number): boolean {
  try {
    return native.sessionTakeScreenshot(sessionId, display);
  } catch (e) {
    return false;
  }
}

/** Ask for the two sides to swap roles: the peer starts controlling this device. */
export function switchSides(sessionId: string): void {
  try {
    native.sessionSwitchSides(sessionId);
  } catch (e) {
    // As above.
  }
}

/**
 * Send Ctrl+Alt+Del to the peer.
 *
 * Its own call rather than three latched modifiers and a Del: Windows treats the combination
 * differently from the same three keys pressed by a program, and the peer recognises the core's
 * dedicated key. See `sessionCtrlAltDel` in the native module.
 */
export function sendCtrlAltDel(sessionId: string): void {
  try {
    native.sessionCtrlAltDel(sessionId);
  } catch (e) {
    // As above.
  }
}

/** Send a note to the peer, which shows it to whoever is sitting there. */
export function sendNote(sessionId: string, note: string): void {
  try {
    native.sessionSendNote(sessionId, note);
  } catch (e) {
    // As above.
  }
}

/** Ask the peer to restart itself. The user has to confirm first; this does not ask. */
export function restartRemoteDevice(sessionId: string): void {
  try {
    native.sessionRestartRemoteDevice(sessionId);
  } catch (e) {
    // As above.
  }
}

/** Ask the peer to change the resolution of one of its displays. */
export function changeResolution(sessionId: string, display: number, width: number, height: number): void {
  try {
    native.sessionChangeResolution(sessionId, display, width, height);
  } catch (e) {
    // As above.
  }
}

/**
 * Turn a session option on if it is off, leaving it alone otherwise.
 *
 * For the options that have to be set before the session logs in and whose default is off --
 * `show-remote-cursor` is one, and without it the peer never sends its pointer.
 *
 * No caller: syncRemoteCursor in the session page does the read-then-toggle itself. Kept for the
 * same reason as getStoredPeers -- the native export cannot be dropped here.
 */
export function ensureToggleOption(sessionId: string, name: string): boolean {
  if (getToggleOption(sessionId, name)) {
    return true;
  }
  return toggleOption(sessionId, name);
}

/**
 * Whether the peer's mouse wheel is inverted, as a switch.
 *
 * Its own pair of calls rather than the session toggle: the core keeps this one in a field of its
 * own, and going through the toggle would edit the client's config without ever telling the peer.
 */
export function getReverseMouseWheel(sessionId: string): boolean {
  try {
    return native.sessionGetReverseMouseWheel(sessionId) === 'Y';
  } catch (e) {
    return false;
  }
}

/** Invert the peer's mouse wheel, or stop inverting it. */
export function setReverseMouseWheel(sessionId: string, on: boolean): void {
  try {
    native.sessionSetReverseMouseWheel(sessionId, on ? 'Y' : 'N');
  } catch (e) {
    // A session that has gone away has nothing to set.
  }
}

/** Send a mouse message in the core's own JSON shape. Prefer RemoteInput, which builds them. */
export function sendMouse(sessionId: string, msg: string): void {
  native.sessionSendMouse(sessionId, msg);
}

/** Send a key event by the core's key name. */
export function inputKey(sessionId: string, name: string, down: boolean, press: boolean,
                         alt: boolean, ctrl: boolean, shift: boolean, command: boolean): void {
  native.sessionInputKey(sessionId, name, down, press, alt, ctrl, shift, command);
}

/** Send a run of typed text, which does not depend on the peer's keyboard layout. */
export function inputString(sessionId: string, value: string): void {
  native.sessionInputString(sessionId, value);
}

// --- clipboard ----------------------------------------------------------------

/**
 * Take clipboard text the peer has sent, or an empty string when there is nothing new.
 *
 * Taken rather than read: the caller writes it to the pasteboard, and getting the same value
 * again would keep re-applying a clipboard the user may since have replaced.
 */
export function clipboardTakePending(): string {
  return native.clipboardTakePending();
}

/**
 * Send this device's clipboard text to the peer.
 *
 * Empty string on success. The usual failure is having no session, which is not worth showing.
 */
export function clipboardSend(text: string): string {
  return native.clipboardSend(text);
}

/** Whether the given session is currently being recorded. */
export function isSessionRecording(sessionId: string): boolean {
  return native.sessionGetIsRecording(sessionId);
}

/**
 * How many live sessions a peer has.
 *
 * `connType` is the core's own connection-type code; 0 covers the ordinary remote-desktop
 * case, which is the only one the UI asks about today.
 */
export function peerGetSessionsCount(id: string, connType: number): number {
  return native.peerGetSessionsCount(id, connType);
}

/** Next texture key for registering an XComponent surface. */
export function getNextTextureKey(): number {
  return native.getNextTextureKey();
}
