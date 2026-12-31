/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppLog } from '../common/AppLog';
import { preferences } from '@kit.ArkData';
import { common, contextConstant } from '@kit.AbilityKit';
import { getOption, setOption } from './RustDeskBridge';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskConfig';

/**
 * Which theme the app is drawn in.
 *
 * A number rather than a string because it is stored in preferences and compared on every launch;
 * the values are never written to the core, so they are this app's own.
 */
export enum ThemeChoice {
  /** Follow whatever the system is set to. */
  System = 0,
  Light = 1,
  Dark = 2
}

export interface ServerConfig {
  idServer: string;
  relayServer: string;
  apiServer: string;
  key: string;
  webClientUrl?: string;
}

export interface UserProfile {
  username: string;
  email: string;
  token: string;
  avatar: string;
  isLoggedIn: boolean;
  /**
   * The account's own display name, when it has one.
   *
   * The server keeps a display name apart from the login name, and shows it wherever the account
   * is presented. Empty for accounts that have never set one, which is the common case.
   */
  displayName: string;
  /** Whether the account carries administrator rights on its server. */
  isAdmin: boolean;
  /** What the account is for, when the user wrote something; the server's own "note" field. */
  note: string;
}

/** A profile with nothing in it, for a device that has never signed in. */
export function emptyProfile(): UserProfile {
  return {
    username: '', email: '', token: '', avatar: '', isLoggedIn: false,
    displayName: '', isAdmin: false, note: ''
  };
}

export interface StoredPeer {
  id: string;  username: string;
  hostname: string;
  alias: string;
  platform: string;
  lastConnectedTime: number;
  rememberedPassword?: string;
}

export class ConfigManager {
  private static instance: ConfigManager | null = null;
  private pref: preferences.Preferences | null = null;
  /**
   * The user-encrypted store that saved peer passwords live in.
   *
   * A separate file from `pref`, opened through an EL2 context; see {@link passwordStore}.
   */
  private pwdPref: preferences.Preferences | null = null;
  /** Set when the encrypted store could not be opened, so it is not retried on every read. */
  private pwdStoreFailed: boolean = false;
  private isInitialized: boolean = false;
  /** Kept so preferences can be opened lazily; see ensureInit. */
  private context: common.Context | null = null;
  private initPromise: Promise<void> | null = null;

  private constructor() {}

  /**
   * Whether the gesture guide has already been shown.
   *
   * Once per install, not once per session: the gestures are the same every time, and a card that
   * appears on every connect is one more thing to dismiss while holding a phone in landscape.
   */
  public async gestureGuideShown(): Promise<boolean> {
    await this.ensureInit();
    if (this.pref === null) {
      return true;   // No storage: never show it rather than show it on every connect.
    }
    return (await this.pref.get('gesture_guide_shown', false)) as boolean;
  }

  /** Remember that it has been shown. */
  /**
   * Whether the first-run hint on the home page has been dismissed.
   *
   * Once per install, like the gesture guide: it explains what the field is for, and a user who has
   * connected once does not need telling again.
   */
  public async homeHintShown(): Promise<boolean> {
    await this.ensureInit();
    if (this.pref === null) {
      return true;   // No storage: never show it rather than show it on every launch.
    }
    return (await this.pref.get('home_hint_shown', false)) as boolean;
  }

  /** Remember that the hint was dismissed. */
  public async markHomeHintShown(): Promise<void> {
    await this.ensureInit();
    if (this.pref === null) {
      AppLog.e(TAG, 'settings store unavailable: the hint will be shown again');
      return;
    }
    await this.pref.put('home_hint_shown', true);
    await this.pref.flush();
  }

  public async markGestureGuideShown(): Promise<void> {
    await this.ensureInit();
    if (this.pref === null) {
      return;
    }
    await this.pref.put('gesture_guide_shown', true);
    await this.pref.flush();
  }

  /**
   * A session default: the value a new session starts from.
   *
   * App policy rather than a core option. The core has a user-default map of its own
   * (mainSetUserDefaultOption), but nothing in this build applies those values to a session -- the
   * Flutter client does that itself -- so a default written there would be stored and never read.
   * Keeping them here, and applying them where a session is opened, is what makes the setting mean
   * something.
   *
   * Empty means "no opinion": the session keeps its own built-in default. Storing a copy of the
   * built-in value instead would freeze it, so a later change to that default would never reach
   * anyone who had opened this page once.
   */
  public async getSessionDefault(key: string): Promise<string> {
    await this.ensureInit();
    if (this.pref === null) {
      return '';
    }
    return (await this.pref.get('session_default_' + key, '')) as string;
  }

  /** Write a session default; see {@link getSessionDefault}. */
  public async setSessionDefault(key: string, value: string): Promise<void> {
    await this.ensureInit();
    if (this.pref === null) {
      // Said out loud: the row would otherwise keep showing the new choice while every session went
      // on starting from the old one.
      AppLog.e(TAG, 'settings store unavailable: the session default was not saved');
      return;
    }
    await this.pref.put('session_default_' + key, value);
    await this.pref.flush();
  }

  public static getInstance(): ConfigManager {
    if (!ConfigManager.instance) {
      ConfigManager.instance = new ConfigManager();
    }
    return ConfigManager.instance;
  }

  public async init(context: common.Context): Promise<void> {
    this.context = context;
    // Route through the shared attempt so the ability and the first page read do not open the
    // same preferences file twice.
    return this.ensureInit();
  }

  /**
   * Open preferences if they are not open yet.
   *
   * init() has to be called with a Context, and only the ability has one, so a reader that
   * runs before the ability got round to it would otherwise silently see nothing. Every
   * accessor awaits this first. Concurrent callers share one attempt rather than racing.
   *
   * A failed attempt is NOT cached. Caching it would mean that if getPreferences rejects once
   * -- and it can, on an early call -- the cached promise resolves, every later caller returns
   * immediately, and the process is left with no store: every read empty and every write
   * dropped, silently, for as long as it runs. Clearing the promise makes the next accessor
   * retry, so a transient failure stays transient.
   */
  private ensureInit(): Promise<void> {
    if (this.isInitialized && this.pref) {
      return Promise.resolve();
    }
    if (!this.context) {
      return Promise.resolve();
    }
    if (!this.initPromise) {
      // Hold the attempt in a local as well as in the field: the field is cleared from inside
      // the callback below, and a caller that returned the field after that happened would
      // return null and await nothing.
      const attempt = this.openStore(this.context).then((ok: boolean) => {
        // Cleared either way, so `isInitialized && pref` stays the single source of truth for
        // "the store is open". Leaving a resolved promise cached after success would mean that
        // if anything ever cleared `pref` without clearing this, ensureInit would fail its
        // first guard, hand back the stale resolved promise, and leave the store permanently
        // wedged -- every read empty and every write dropped, with no retry.
        this.initPromise = null;
        if (!ok) {
          AppLog.w(TAG, 'settings store not open; a later access will retry');
        }
      });
      this.initPromise = attempt;
      return attempt;
    }
    return this.initPromise;
  }

  /** One attempt at opening the store. Reports failure instead of swallowing it. */
  private async openStore(context: common.Context): Promise<boolean> {
    try {
      this.pref = await preferences.getPreferences(context, 'rustdesk_settings');
      this.isInitialized = true;
      return true;
    } catch (e) {
      AppLog.e(TAG, 'could not open the settings store: %{public}s', messageOf(e));
      this.pref = null;
      this.isInitialized = false;
      return false;
    }
  }

  public async getServerConfig(): Promise<ServerConfig> {
    await this.ensureInit();
    // The core is authoritative for the server settings: it is what opens connections, and
    // its values are what the rest of the app reports. Preferences are only the UI's record.
    // Preferring the core here keeps the dialog showing the server actually in use rather
    // than a stale copy.
    //
    // These bridge reads are guarded because the caller is a startup path: a module that
    // failed to load throws here, and the preference values below are still worth returning.
    // An empty result means the core is on its built-in default, i.e. the public servers.
    let coreId = '';
    let coreRelay = '';
    let coreApi = '';
    let coreKey = '';
    try {
      coreId = getOption('custom-rendezvous-server').trim();
      coreRelay = getOption('relay-server').trim();
      coreApi = getOption('api-server').trim();
      coreKey = getOption('key').trim();
    } catch (e) {
      AppLog.w(TAG, 'core options unavailable: %{public}s', messageOf(e));
    }

    if (!this.pref) {
      return {
        idServer: coreId,
        relayServer: coreRelay,
        apiServer: coreApi,
        key: coreKey,
        webClientUrl: ''
      };
    }
    const idServer = (await this.pref.get('custom_rendezvous_server', '')) as string;
    const relayServer = (await this.pref.get('relay_server', '')) as string;
    const apiServer = (await this.pref.get('api_server', '')) as string;
    const key = (await this.pref.get('key', '')) as string;
    const webClientUrl = (await this.pref.get('web_client_url', '')) as string;
    return {
      idServer: coreId.length > 0 ? coreId : idServer,
      relayServer: coreRelay.length > 0 ? coreRelay : relayServer,
      apiServer: coreApi.length > 0 ? coreApi : apiServer,
      key: coreKey.length > 0 ? coreKey : key,
      webClientUrl
    };
  }

  public async saveServerConfig(config: ServerConfig): Promise<void> {
    const id = config.idServer.trim();
    const relay = config.relayServer.trim();
    const api = config.apiServer.trim();
    const key = config.key.trim();
    const web = (config.webClientUrl || '').trim();

    // Push to the core first, and unconditionally. The core owns the settings that matter,
    // so a failure to open preferences must not also discard the user's server choice -- an
    // early return on a null pref is exactly what made saving appear to do nothing.
    //
    // Set one key at a time rather than through the bulk call. mainSetOptions assigns the
    // whole option map, so it would drop any option set elsewhere; it also skips the per-key
    // side effects that mainSetOption runs for exactly these keys. Keys are the core's own
    // names (libs/base/src/config/keys.rs); an empty value clears the option, which is how the
    // core returns to the public servers.
    setOption('custom-rendezvous-server', id);
    setOption('relay-server', relay);
    setOption('api-server', api);
    setOption('key', key);

    await this.ensureInit();
    if (!this.pref) {
      return;
    }
    await this.pref.put('custom_rendezvous_server', id);
    await this.pref.put('relay_server', relay);
    await this.pref.put('api_server', api);
    await this.pref.put('key', key);
    await this.pref.put('web_client_url', web);
    await this.pref.flush();
  }

  /**
   * The stored display theme, as a {@link ThemeChoice}.
   *
   * Kept here with the rest of the app's own settings. The core has no opinion about the theme --
   * it is a presentation choice this front end makes -- so unlike the server configuration there
   * is nothing to push into the core.
   */
  public async getThemeChoice(): Promise<number> {
    await this.ensureInit();
    if (!this.pref) {
      return ThemeChoice.System;
    }
    return (await this.pref.get('theme_choice', ThemeChoice.System)) as number;
  }

  public async saveThemeChoice(choice: number): Promise<void> {
    await this.ensureInit();
    if (!this.pref) {
      return;
    }
    await this.pref.put('theme_choice', choice);
    await this.pref.flush();
  }

  public async getMyId(): Promise<string> {
    await this.ensureInit();
    if (!this.pref) {
      return '';
    }
    return (await this.pref.get('my_id', '')) as string;
  }

  public async setMyId(id: string): Promise<void> {
    await this.ensureInit();
    if (!this.pref) {
      return;
    }
    await this.pref.put('my_id', id);
    await this.pref.flush();
  }

  // The one-time password is not stored here. It belongs to the core, which generates and
  // rotates it, and is read through mainGetTemporaryPassword. Accessors for a local
  // 'onetime_password' key used to live at this point; nothing ever wrote that key, so the row
  // could only ever show a placeholder. They are gone rather than left as a trap.

  public async getUserProfile(): Promise<UserProfile> {
    await this.ensureInit();
    if (!this.pref) {
      return emptyProfile();
    }
    const username = (await this.pref.get('user_name', '')) as string;
    const email = (await this.pref.get('user_email', '')) as string;
    // The token lives in the encrypted store, with the peer passwords: it is a bearer credential
    // for the account, and the address book it protects is the same information a saved password
    // is. Falls back to the old place when the encrypted store could not be opened.
    let token = '';
    const secure = await this.passwordStore();
    if (secure) {
      token = (await secure.get('user_token', '')) as string;
    }
    if (token.length === 0) {
      token = (await this.pref.get('user_token', '')) as string;
    }
    const avatar = (await this.pref.get('user_avatar', '')) as string;
    const displayName = (await this.pref.get('user_display_name', '')) as string;
    const isAdmin = (await this.pref.get('user_is_admin', false)) as boolean;
    const note = (await this.pref.get('user_note', '')) as string;
    const isLoggedIn = token.length > 0;
    return { username, email, token, avatar, isLoggedIn, displayName, isAdmin, note };
  }

  public async saveUserProfile(profile: UserProfile): Promise<void> {
    await this.ensureInit();
    if (!this.pref) {
      return;
    }
    await this.pref.put('user_name', profile.username);
    await this.pref.put('user_email', profile.email);
    // See getUserProfile: the token belongs in the encrypted store, not beside the display name.
    const secure = await this.passwordStore();
    if (secure) {
      await secure.put('user_token', profile.token);
      await secure.flush();
      // A plaintext copy left behind would defeat the move -- unless the two stores are the same
      // one, which is what passwordStore falls back to without EL2. Deleting it there would erase
      // the token that was just written, and the next launch would show a signed-out app.
      if (secure !== this.pref) {
        await this.pref.delete('user_token');
      }
    } else {
      await this.pref.put('user_token', profile.token);
    }
    await this.pref.flush();
    await this.pref.put('user_avatar', profile.avatar);
    await this.pref.put('user_display_name', profile.displayName);
    await this.pref.put('user_is_admin', profile.isAdmin);
    await this.pref.put('user_note', profile.note);
    await this.pref.flush();
  }

  public async clearUserProfile(): Promise<void> {
    await this.ensureInit();
    if (!this.pref) {
      return;
    }
    await this.pref.delete('user_name');
    await this.pref.delete('user_email');
    await this.pref.delete('user_token');
    await this.pref.delete('user_avatar');
    await this.pref.flush();
    // The encrypted copy is where the token actually lives; signing out has to clear it too, or
    // the next read finds a token for an account the user has left.
    const secure = await this.passwordStore();
    if (secure) {
      await secure.delete('user_token');
      await secure.flush();
    }
  }

  public async getRecentPeers(): Promise<StoredPeer[]> {
    await this.ensureInit();
    if (!this.pref) {
      return [];
    }
    const jsonStr = (await this.pref.get('recent_peers', '[]')) as string;
    try {
      return JSON.parse(jsonStr) as StoredPeer[];
    } catch {
      return [];
    }
  }

  public async addRecentPeer(peer: StoredPeer): Promise<void> {
    await this.ensureInit();
    if (!this.pref) {
      // Said out loud rather than dropped: with no store, a device the user just connected to never
      // reaches the recent list, and nothing anywhere says why. The init path logs its own failure;
      // this one names the consequence.
      AppLog.e(TAG, 'settings store unavailable: the peer just connected to will not be kept');
      return;
    }
    const peers = await this.getRecentPeers();
    const filtered = peers.filter(p => p.id !== peer.id);
    filtered.unshift(peer);
    if (filtered.length > 30) {
      filtered.pop();
    }
    await this.pref.put('recent_peers', JSON.stringify(filtered));
    await this.pref.flush();
  }

  /**
   * Remove every stored peer in one pass.
   *
   * Callers must use this rather than removing peers one at a time. Each removal is a
   * read-modify-write of the single 'recent_peers' key: read the list, filter one id, write
   * the list back. Running several of those concurrently interleaves them at their awaits, so
   * the last writer wins and ids removed by earlier writers reappear -- clearing [A,B,C] could
   * finish with entries still present. One write of an empty list cannot lose an update.
   */
  public async clearRecentPeers(): Promise<void> {
    await this.ensureInit();
    if (!this.pref) {
      return;
    }
    await this.pref.put('recent_peers', JSON.stringify([]));
    await this.pref.flush();
  }

  public async removeRecentPeer(id: string): Promise<void> {
    await this.ensureInit();
    if (!this.pref) {
      return;
    }
    const peers = await this.getRecentPeers();
    const filtered = peers.filter(p => p.id !== id);
    await this.pref.put('recent_peers', JSON.stringify(filtered));
    await this.pref.flush();
  }

  public async getPeerPassword(id: string): Promise<string> {
    const store = await this.passwordStore();
    if (!store) {
      return '';
    }
    const cleanId = id.replace(/\s+/g, '');
    const key = 'peer_pwd_' + cleanId;
    const stored = (await store.get(key, '')) as string;
    if (stored.length > 0) {
      return stored;
    }
    // A password saved before the encrypted store existed. Move it across on first read: leaving it
    // in the old file would mean the upgrade silently forgets every saved password, and deleting it
    // without copying would do the same one step later.
    await this.ensureInit();
    if (!this.pref) {
      return '';
    }
    let legacy = '';
    try {
      legacy = (await this.pref.get(key, '')) as string;
    } catch (e) {
      AppLog.w(TAG, 'could not read the old password: %{public}s', messageOf(e));
      return '';
    }
    if (legacy.length === 0) {
      return '';
    }
    // Already where it belongs: passwordStore fell back to `pref`, so the "legacy" copy just read
    // IS the store. Writing it back and then deleting the original would erase it.
    if (store === this.pref) {
      return legacy;
    }
    try {
      await store.put(key, legacy);
      await store.flush();
      // Removed only once the new copy is written: a failure between the two leaves the password
      // where it was, which is a duplicate rather than a loss.
      await this.pref.delete(key);
      await this.pref.flush();
      AppLog.i(TAG, 'moved a saved password into the encrypted store');
    } catch (e) {
      AppLog.w(TAG, 'could not move the saved password: %{public}s', messageOf(e));
    }
    return legacy;
  }

  public async savePeerPassword(id: string, pwd: string): Promise<void> {
    const store = await this.passwordStore();
    if (!store) {
      // Nothing was written: reject instead of resolving, or the caller (which clears its copy of
      // the accepted password on success) would believe it was saved and drop it.
      throw new Error('password store unavailable');
    }
    const cleanId = id.replace(/\s+/g, '');
    const key = 'peer_pwd_' + cleanId;
    if (pwd) {
      await store.put(key, pwd);
    } else {
      await store.delete(key);
    }
    await store.flush();
    // The old file must not keep a plaintext copy alongside the encrypted one -- that would defeat
    // moving them here at all.
    //
    // Not when the two are the same store, which is what passwordStore now falls back to when EL2
    // is unavailable: there the write above landed in `pref` itself, and this "cleanup" would
    // delete the password that was just saved.
    if (store === this.pref) {
      return;
    }
    await this.ensureInit();
    try {
      if (this.pref) {
        await this.pref.delete(key);
        await this.pref.flush();
      }
    } catch (e) {
      AppLog.w(TAG, 'could not clear the old password copy: %{public}s', messageOf(e));
    }
  }

  public async removePeerPassword(id: string): Promise<void> {
    await this.savePeerPassword(id, '');
  }

  /**
   * The store a peer's saved password lives in.
   *
   * Its own file, in the user's encrypted area rather than the device's. `EL1` -- what every other
   * setting here uses -- is readable as soon as the device powers on, so a copy of the settings file
   * taken from a powered-off-but-not-wiped device yields the passwords of every peer this one has
   * connected to. `EL2` is readable only after the user has unlocked once, which is the protection
   * those passwords are worth: this app is a remote-control client, and a saved password is a door
   * into someone else's machine.
   *
   * An EL2 context that will not open falls back to the ordinary store, which is what the
   * documentation here has always said it does and what the code did not do. Returning null meant
   * every reader took "no store" for "no saved password": a device whose EL2 is unavailable -- a
   * restricted user, a build without the area, an EL2 that fails while the user has not unlocked --
   * silently forgot every password on every connection, and saving one silently did nothing.
   * Degrading to where the rest of the settings live is a worse place for them than EL2 and still
   * far better than losing the feature without a word.
   */
  private async passwordStore(): Promise<preferences.Preferences | null> {
    if (this.pwdPref) {
      return this.pwdPref;
    }
    await this.ensureInit();
    if (this.pref === null) {
      return null;
    }
    if (!this.pwdStoreFailed) {
      try {
        const context = this.context;
        if (!context) {
          return null;
        }
        const secure = context.createAreaModeContext(contextConstant.AreaMode.EL2);
        this.pwdPref = await preferences.getPreferences(secure, 'rustdesk_peer_passwords');
        return this.pwdPref;
      } catch (e) {
        // Once, not on every read: the failure is a property of the device, and retrying it on
        // each keystroke-length call would turn one broken open() into a storm of them.
        AppLog.e(TAG, 'encrypted password store unavailable, using the regular one: %{public}s',
          messageOf(e));
        this.pwdStoreFailed = true;
      }
    }
    // Same file the rest of the settings use. The password is then no better protected than the
    // server address beside it, which is the trade this fallback makes and why it is logged.
    return this.pref;
  }
}
