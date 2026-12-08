/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ConfigManager, UserProfile } from './ConfigStorage';
import {
  getApiServer, setLocalOption, getLocalOption, LOCAL_OPTION_ACCESS_TOKEN,
  saveAddressBook, getUuid, AddressBook, AbEntry, AbPeer
} from './RustDeskBridge';
// The personal book's name, defined once in common/BookNames.ets. It is a contract with the core --
// a book named anything else is treated as a shared one -- so it must not also exist here as a
// second literal that can drift from it.
import { PERSONAL_BOOK } from '../common/BookNames';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskAccount';

/**
 * The account: signing in, and the address book that comes with it.
 *
 * The core is not signed in by this. Signing in is HTTP against the API server, which is what the
 * desktop client does and the reason this lives in ArkTS at all -- ArkTS holds the login and knows
 * the server address. What the core is given is the *result*: the token, stored under the key the
 * core and the rest of the app read when they build an authenticated request, and the fetched
 * address book written into the core's store so aliases, tags and remembered passwords survive a
 * restart.
 *
 * That split is what was missing before. The old code signed in and kept the token to itself, so
 * the book was never fetched and the account's entries never appeared no matter who was signed in.
 *
 * Written as functions rather than a class of statics: ArkTS rejects `this` inside a static method,
 * and these have no state to hang on a class anyway.
 */

export interface LoginResult {
  success: boolean;
  /**
   * What to tell the user.
   *
   * A resource where this file has its own wording, so it is shown in the user's language; a plain
   * string where the server supplied the words, since that text is the server's and is the only
   * description of what it did not like.
   */
  message: ResourceStr;
  user?: UserProfile;
  /** Set when the server wants a second factor, so the caller can ask for the code. */
  requires2fa?: boolean;
  /** Set when the server wants an email verification code. */
  requiresVerification?: boolean;
  /** The intermediate token a second-factor or verification step is presented with. */
  secret?: string;
}

/**
 * The body of a login request.
 *
 * Every field is optional because the second step sends the same credentials again with two
 * additions, and the server reads whichever of the two code fields is present.
 */
interface LoginBody {
  username?: string;
  password?: string;
  id?: string;
  uuid?: string;
  autoLogin?: boolean;
  type?: string;
  /** An authenticator (TOTP) code. */
  tfaCode?: string;
  /** A code the server emailed. */
  verificationCode?: string;
  /** What ties a second-step code to the login it belongs to. */
  secret?: string;
}

/**
 * The code from a login's second step.
 *
 * A server can answer a correct password with "I need one more thing", and there are two kinds:
 * an authenticator code (`tfa`) and an emailed code (`email`). Both are proved the same way -- the
 * code plus the `secret` from the first response -- but they travel in different fields, so which
 * one is being answered has to be carried rather than inferred from the code's shape.
 */
export interface LoginStep {
  kind: 'tfa' | 'email';
  code: string;
  /** The `secret` the first response returned. */
  secret: string;
}

export interface SyncResult {
  success: boolean;
  message: ResourceStr;
  peers: number;
  /**
   * The server refused the token rather than failing.
   *
   * A 401 is not a network problem and not a server that is too old: it means the stored token is
   * no longer accepted, so every later request will fail the same way until the user signs in
   * again. Nothing in the app acted on that before -- the app went on claiming to be signed in
   * and every sync failed with a generic message the user could do nothing about.
   */
  unauthorized?: boolean;
}

/**
 * A replied HTTP response before it is interpreted.
 *
 * The body is kept as text rather than parsed here because each endpoint has its own shape, and
 * ArkTS has no indexable type to hand a generic object around in -- so each caller parses into the
 * interface it expects.
 */
interface TextReply {
  ok: boolean;
  status: number;
  text: string;
}

interface AccountUser {
  name?: string;
  display_name?: string;
  email?: string;
  avatar?: string;
  note?: string;
  is_admin?: boolean;
}

/** The login reply, as the API server sends it. */
interface LoginResponseBody {
  access_token?: string;
  type?: string;
  tfa_type?: string;
  secret?: string;
  error?: string;
  user?: AccountUser;
}

/**
 * `/api/currentUser`, as the API server sends it.
 *
 * The same shape the desktop client's UserPayload parses: the login name, the display name the
 * user chose, the avatar, and what the account is allowed to do. `status` is -1 for an unverified
 * account, 0 for a disabled one and 1 for a normal one.
 */
interface CurrentUserReply {
  name?: string;
  display_name?: string;
  avatar?: string;
  email?: string;
  note?: string;
  is_admin?: boolean;
  status?: number;
  error?: string;
}

/** Any reply carrying an error string. */
interface ErrorReply {
  error?: string;
}

/** What removing devices from a book came to. */
export interface DeleteResult {
  success: boolean;
  /** A resource where this file has its own wording, or the server's own message. */
  message: ResourceStr;
}

/** `/api/ab/personal` */
interface PersonalBookReply {
  guid?: string;
  error?: string;
}

/** `/api/ab/shared/profiles`, one entry. */
interface SharedProfile {
  guid?: string;
  name?: string;
}

/**
 * `/api/ab/peers`, one peer.
 *
 * Flat, not nested: this endpoint returns the peer's fields at the top level, including the alias
 * the user gave it. The `info` object that nests `username` and `device_name` belongs to the
 * rendezvous peer payload -- a different endpoint with a different shape. The two are easy to
 * conflate, and doing so yields peers with an id and nothing else.
 */
interface ServerPeer {
  id?: string;
  username?: string;
  hostname?: string;
  /** The name the user gave this device in their address book. */
  alias?: string;
  platform?: string;
  tags?: string[];
  /** The stored peer password, which the server keeps so other clients can use it. */
  password?: string;
  /** The peer's public key hash, used to pin the connection. */
  hash?: string;
  loginName?: string;
  forceAlwaysRelay?: boolean;
}

/**
 * A tag as the account defines it.
 *
 * The account names its tags and gives each a colour; a device refers to them by name. Without
 * fetching these the names on a device are all that is known, and every tag would have to be
 * coloured by guesswork.
 */
interface ServerTag {
  name?: string;
  /** The tag's colour as a 32-bit ARGB integer, which is how the desktop client reads it. */
  color?: number;
}

/**
 * The paged shape every address-book list endpoint uses.
 *
 * `total` is the count across all pages, which is what tells the caller whether to ask again, and
 * `data` is this page. Both list endpoints return this, so one interface covers them.
 */
interface PagedReply<T> {
  total?: number;
  data?: T[];
  error?: string;
}

/** `/api/ab/shared/profiles` */
type SharedProfilesReply = PagedReply<SharedProfile>;

/** `/api/ab/peers` */
type PeersReply = PagedReply<ServerPeer>;

/** The page size the desktop client uses; the server caps and defaults its own. */
const PAGE_SIZE = 100;
/** A ceiling on pages, so a server reporting a nonsense total cannot spin this forever. */
const MAX_PAGES = 50;

/**
 * Sign in, then adopt the account's address book.
 *
 * The book is fetched before this returns, so a caller that navigates to a list on success sees the
 * account's entries rather than an empty list that fills in a moment later.
 */
export async function login(
  account: string,
  password: string,
  apiServerOverride?: string,
  /** The code from a second step, when the server asked for one. See LoginStep. */
  step?: LoginStep
): Promise<LoginResult> {
  if (!account.trim() || !password.trim()) {
    return { success: false, message: $r('app.string.account_need_credentials') };
  }

  const base = await resolveApiServer(apiServerOverride);
  if (!base) {
    return { success: false, message: $r('app.string.account_no_server') };
  }

  let id = '';
  let uuid = '';
  try {
    id = await ConfigManager.getInstance().getMyId();
    // The account server identifies a device by this, and it is what the desktop client sends.
    // Read from the core rather than generated here, so the server keeps one view of this device;
    // a generated value would look like a new device on every launch.
    uuid = getUuid();
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'device identity unavailable: %{public}s', messageOf(e));
  }

  // The two-step fields travel with the same credentials on the second call.
  //
  // The server remembers the half-finished login against `secret`, which the first response
  // returned; the code is what proves the second factor. The two kinds use different field names
  // -- `tfaCode` for an authenticator, `verificationCode` for an emailed code -- and sending one
  // in the other's field is silently ignored, so the kind is carried rather than guessed.
  //
  // A declared interface rather than a Record: ArkTS refuses an object literal that does not
  // correspond to a named type, and Record is not enough for it to accept the mixed value types.
  const body: LoginBody = {
    username: account.trim(),
    password: password.trim(),
    id: id,
    uuid: uuid,
    autoLogin: true,
    type: 'account'
  };
  if (step !== undefined) {
    const code = step.code.trim();
    if (step.kind === 'tfa') {
      body.tfaCode = code;
    } else {
      body.verificationCode = code;
    }
    body.secret = step.secret;
  }
  const payload = JSON.stringify(body);

  const request = http.createHttp();
  try {
    const response = await request.request(`${base}/api/login`, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json', 'Accept': 'application/json' },
      extraData: payload,
      connectTimeout: 10000,
      readTimeout: 10000
    });

    const text = typeof response.result === 'string'
      ? response.result
      : JSON.stringify(response.result);
    let parsed: LoginResponseBody;
    try {
      parsed = JSON.parse(text) as LoginResponseBody;
    } catch (e) {
      return {
        success: false,
        message: $r('app.string.account_bad_response', response.responseCode)
      };
    }

    // A second factor and an email verification both arrive as a successful response carrying an
    // intermediate secret instead of a token. Reporting them as failures would be wrong -- the
    // password was accepted -- so they are surfaced for the caller to continue from.
    if (parsed.type === 'tfa' || parsed.tfa_type === 'tfa') {
      return { success: false, message: $r('app.string.account_need_2fa'), requires2fa: true, secret: parsed.secret };
    }
    if (parsed.type === 'email' || parsed.type === 'verification') {
      return {
        success: false, message: $r('app.string.account_need_email_code'),
        requiresVerification: true, secret: parsed.secret
      };
    }

    if (response.responseCode !== 200 || !parsed.access_token) {
      return {
        success: false,
        message: parsed.error
          ? String(parsed.error)
          : $r('app.string.account_bad_status', response.responseCode)
      };
    }

    const token = parsed.access_token;
    // Stored in the core's local options before anything is fetched: every later request reads the
    // token from there, so a fetch issued first would be unauthenticated.
    setLocalOption(LOCAL_OPTION_ACCESS_TOKEN, token);

    const profile: UserProfile = {
      username: parsed.user?.name ?? account.trim(),
      email: parsed.user?.email ?? '',
      token: token,
      avatar: parsed.user?.avatar ?? '',
      isLoggedIn: true,
      displayName: parsed.user?.display_name ?? '',
      isAdmin: parsed.user?.is_admin === true,
      note: parsed.user?.note ?? ''
    };
    await ConfigManager.getInstance().saveUserProfile(profile);

    // Fetched now so the caller can show it immediately. A failure here is reported but does not
    // fail the login: the account is signed in either way, and the book can be re-fetched without
    // signing in again.
    const sync = await syncAddressBook();
    if (!sync.success) {
      hilog.warn(DOMAIN, TAG, 'signed in but the address book did not load: %{public}s',
        sync.message);
    }

    return { success: true, message: $r('app.string.account_signed_in'), user: profile };
  } catch (e) {
    // The user-facing line says "cannot reach the server", which is the common case but not the
    // only one: this block also catches a failed profile write, a preferences store that will not
    // open, and anything else after the request has already succeeded. Without a log line those
    // read identically to a network failure, and the reader goes looking at the wrong thing.
    hilog.warn(DOMAIN, TAG, 'login failed for %{public}s: %{public}s', base, messageOf(e));
    return {
      success: false,
      message: $r('app.string.account_cannot_connect', base)
    };
  } finally {
    request.destroy();
  }
}

/**
 * Sign out: clear the token from the core, then the stored profile.
 *
 * The token goes first. Leaving it would leave the core making authenticated requests for an
 * account the user has signed out of.
 */
export async function logout(): Promise<void> {
  try {
    setLocalOption(LOCAL_OPTION_ACCESS_TOKEN, '');
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'could not clear the token: %{public}s', messageOf(e));
  }
  await ConfigManager.getInstance().clearUserProfile();
}

/** Whether a token is present, which is what the core treats as being signed in. */
export function isSignedIn(): boolean {
  try {
    return getLocalOption(LOCAL_OPTION_ACCESS_TOKEN).length > 0;
  } catch (e) {
    return false;
  }
}

/**
 * Fetch the account's address book and store it in the core.
 *
 * The server's shape is a personal book plus any books shared with the account. The personal one is
 * found through `/api/ab/personal`, which returns a guid. A server that predates it answers 404,
 * and that is not an error -- it means an older server whose book is addressed differently, so this
 * stops rather than reporting a failure.
 */
/**
 * Re-read the signed-in account from the server.
 *
 * The login reply carries only part of the account: the display name, the avatar and the admin
 * flag are theirs to change from another client, so a stored copy goes stale. This is what the
 * desktop client calls after launch for the same reason.
 *
 * Not fatal on failure: the stored profile stays, and a network problem at launch must not clear
 * a session. Returns the profile as it now stands, so a caller can render it without reading the
 * store again.
 */
export async function refreshCurrentUser(): Promise<UserProfile> {
  const stored = await ConfigManager.getInstance().getUserProfile();
  if (!stored.isLoggedIn) {
    return stored;
  }
  const base = await resolveApiServer();
  if (!base) {
    return stored;
  }

  try {
    const reply = await post(`${base}/api/currentUser`, stored.token,
      await deviceIdentityPayload());
    if (!reply.ok) {
      hilog.warn(DOMAIN, TAG, 'current user unavailable: %{public}s', errorOf(reply));
      return stored;
    }
    const parsed = JSON.parse(reply.text) as CurrentUserReply;
    if (parsed.error) {
      hilog.warn(DOMAIN, TAG, 'current user refused: %{public}s', String(parsed.error));
      return stored;
    }
    // Fields the reply omits keep what is stored: an older server sends fewer of them, and
    // blanking a name because this one response did not carry it would be worse than a stale one.
    const updated: UserProfile = {
      username: parsed.name ?? stored.username,
      email: parsed.email ?? stored.email,
      token: stored.token,
      avatar: parsed.avatar ?? stored.avatar,
      isLoggedIn: true,
      displayName: parsed.display_name ?? stored.displayName,
      isAdmin: parsed.is_admin ?? stored.isAdmin,
      note: parsed.note ?? stored.note
    };
    await ConfigManager.getInstance().saveUserProfile(updated);
    return updated;
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'current user refresh failed: %{public}s', messageOf(e));
    return stored;
  }
}

/** The device identity the account server expects alongside a token. */
async function deviceIdentityPayload(): Promise<Record<string, string>> {
  let id = '';
  let uuid = '';
  try {
    id = await ConfigManager.getInstance().getMyId();
    uuid = getUuid();
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'device identity unavailable: %{public}s', messageOf(e));
  }
  const payload: Record<string, string> = {};
  payload['id'] = id;
  payload['uuid'] = uuid;
  return payload;
}

/**
 * Whether an API server answers, for the settings dialog's Test button.
 *
 * This is a reachability check, not an authentication one -- it deliberately sends no token and
 * expects no particular body. What it answers is the question the user has after typing a host:
 * "is there anything at this address", which is the one thing that cannot be told by looking at
 * the text. Whether the credentials are right is a different question, answered when they sign in.
 *
 * A 401 or 403 still counts as reachable: the server is there and is refusing, which is a different
 * problem from "nothing is listening", and reporting it as unreachable would send the user looking
 * at their network.
 *
 * `server` is the address as typed, so the field can be tried before it is saved.
 */
export async function testApiServer(server: string): Promise<TestResult> {
  const base = await resolveApiServer(server);
  if (!base) {
    return { ok: false, message: $r('app.string.account_no_server') };
  }
  const request = http.createHttp();
  try {
    // The personal-book endpoint needs a token, so it answers 401 for a server that is up. That is
    // exactly the answer wanted here: something replied.
    const response = await request.request(`${base}/api/ab/personal`, {
      method: http.RequestMethod.GET,
      connectTimeout: 5000,
      readTimeout: 5000
    });
    if (response.responseCode > 0) {
      return { ok: true, message: $r('app.string.dialog_server_test_ok') };
    }
    return { ok: false, message: $r('app.string.dialog_server_test_failed') };
  } catch (e) {
    // A refused connection, an unknown host, a TLS failure -- all the same answer to this question.
    hilog.warn(DOMAIN, TAG, 'server test failed for %{public}s: %{public}s', base, messageOf(e));
    return { ok: false, message: $r('app.string.dialog_server_test_failed') };
  } finally {
    request.destroy();
  }
}

/**
 * The answer to "is anything listening at this address".
 *
 * `ok` is reachability; `message` says which, in the user's language.
 */
export interface TestResult {
  ok: boolean;
  message: ResourceStr;
}

export async function syncAddressBook(): Promise<SyncResult> {
  const token = getLocalOption(LOCAL_OPTION_ACCESS_TOKEN);
  if (token.length === 0) {
    return { success: false, message: $r('app.string.account_not_signed_in'), peers: 0 };
  }
  const base = await resolveApiServer();
  if (!base) {
    return { success: false, message: $r('app.string.account_no_server'), peers: 0 };
  }

  try {
    const personalReply = await post(`${base}/api/ab/personal`, token);
    if (personalReply.status === 404) {
      return { success: true, message: $r('app.string.account_server_too_old'), peers: 0 };
    }
    if (!personalReply.ok) {
      // 401 here is the token itself being refused, not a transient failure: see SyncResult.
      return {
        success: false, message: errorOf(personalReply), peers: 0,
        unauthorized: personalReply.status === 401
      };
    }

    const personal = JSON.parse(personalReply.text) as PersonalBookReply;
    const entries: AbEntry[] = [];
    const personalGuid = personal.guid ?? '';
    if (personalGuid.length > 0) {
      // Named exactly what the core calls the personal book, or it is treated as a shared one.
      entries.push(await loadBook(base, token, personalGuid, PERSONAL_BOOK));
    }

    // Books shared with the account, each fetched by its own guid.
    const sharedReply = await post(`${base}/api/ab/shared/profiles`, token);
    if (sharedReply.ok) {
      const profiles = pageOf<SharedProfile>(sharedReply, 'profiles');
      for (const profile of profiles) {
        const guid = profile.guid ?? '';
        if (guid.length === 0) {
          continue;
        }
        const name = profile.name && profile.name.length > 0 ? profile.name : 'shared';
        entries.push(await loadBook(base, token, guid, name));
      }
    }

    const book: AddressBook = { access_token: token, ab_entries: entries };
    saveAddressBook(book);

    let count = 0;
    for (const entry of entries) {
      count += (entry.peers ?? []).length;
    }
    // Counted before saving, so the log describes what was fetched even though the stored copy
    // omits empty fields on the way back out.
    hilog.info(DOMAIN, TAG, 'address book synced: %{public}d books, %{public}d peers',
      entries.length, count);
    return { success: true, message: $r('app.string.account_book_synced'), peers: count };
  } catch (e) {
    const message = e instanceof Error ? e.message : String(e);
    hilog.warn(DOMAIN, TAG, 'address book sync failed: %{public}s', message);
    return { success: false, message: message, peers: 0 };
  }
}

/**
 * Every page of a paged address-book list.
 *
 * These endpoints take their parameters as query strings and answer with `{total, data}`, so this
 * walks the pages until the running count reaches the total the server reported. `ab` names which
 * book to read and is omitted for the endpoint that lists books.
 */
async function fetchPaged<T>(url: string, token: string, ab?: string): Promise<T[]> {
  const out: T[] = [];
  let total = 0;
  for (let page = 1; page <= MAX_PAGES; page++) {
    let full = `${url}?current=${page}&pageSize=${PAGE_SIZE}`;
    if (ab && ab.length > 0) {
      full += `&ab=${encodeURIComponent(ab)}`;
    }
    const reply = await post(full, token, undefined, false);
    if (!reply.ok) {
      break;
    }
    let parsed: PagedReply<T>;
    try {
      parsed = JSON.parse(reply.text) as PagedReply<T>;
    } catch (e) {
      // An unparseable page stops the loop, and the caller is told the book is whatever was read
      // so far -- which is right, a partial book beats none. But silently, a book that stops
      // halfway and one that is genuinely that small look the same, and that is the difference
      // between "the server returned junk" and "you have three devices".
      hilog.warn(DOMAIN, TAG, 'page %{public}d of %{public}s is not JSON: %{public}s',
        page, url, messageOf(e));
      break;
    }
    if (page === 1) {
      // The total is only meaningful once; later pages repeat it.
      total = parsed.total ?? 0;
    }
    const data = parsed.data ?? [];
    for (const item of data) {
      out.push(item);
    }
    // Stop when everything the server counted has been read. A page shorter than the page size
    // also means the end, which covers a server that does not report a total at all.
    if (data.length === 0 || out.length >= total || data.length < PAGE_SIZE) {
      break;
    }
  }
  return out;
}

/** One book's peers and tags, in the core's entry shape. */
async function loadBook(base: string, token: string, guid: string, name: string): Promise<AbEntry> {
  const peers: AbPeer[] = [];
  const list = await fetchPaged<ServerPeer>(`${base}/api/ab/peers`, token, guid);
  for (const raw of list) {
    const id = raw.id ?? '';
    if (id.length === 0) {
      continue;
    }
    peers.push({
      id: id,
      username: raw.username ?? '',
      hostname: raw.hostname ?? '',
      alias: raw.alias ?? '',
      platform: platformOf(raw.platform),
      // The tag NAMES on this device; what they mean is in the book's own tag list below.
      tags: Array.isArray(raw.tags) ? raw.tags : [],
      loginName: raw.loginName ?? '',
      // The stored password and key hash travel with the peer, which is what lets a connect skip
      // asking for a password the account already has.
      password: raw.password ?? '',
      hash: raw.hash ?? '',
      forceAlwaysRelay: raw.forceAlwaysRelay === true
    });
  }

  // The book's tags and their colours. Until this was fetched the names on each device were all
  // that was known, so a tag could only be shown as text and coloured by guesswork -- and the
  // whole tag list was unavailable for filtering.
  const tags = await loadTags(base, token, guid);
  return {
    guid: guid,
    name: name,
    tags: tags.names,
    // A JSON map rather than a struct, because that is what the core stores and what the desktop
    // client writes; keeping the same form means a book synced here reads the same there.
    tag_colors: JSON.stringify(tags.colors),
    peers: peers
  };
}

/** The tag names in a book, and their colours keyed by name. */
interface BookTags {
  names: string[];
  colors: Record<string, number>;
}

/**
 * Fetch one book's tags.
 *
 * Returns a plain LIST rather than the paged shape the other endpoints use, which is why this does
 * not go through fetchPaged. A book with no tags is the ordinary case and not an error.
 */
async function loadTags(base: string, token: string, guid: string): Promise<BookTags> {
  const names: string[] = [];
  const colors: Record<string, number> = {};
  const reply = await post(`${base}/api/ab/tags/${guid}`, token);
  if (!reply.ok) {
    return { names: names, colors: colors };
  }
  let parsed: ServerTag[];
  try {
    parsed = JSON.parse(reply.text) as ServerTag[];
  } catch (e) {
    return { names: names, colors: colors };
  }
  if (!Array.isArray(parsed)) {
    return { names: names, colors: colors };
  }
  for (const tag of parsed) {
    const tagName = tag.name ?? '';
    if (tagName.length === 0) {
      continue;
    }
    names.push(tagName);
    if (typeof tag.color === 'number') {
      colors[tagName] = tag.color;
    }
  }
  return { names: names, colors: colors };
}

/**
 * The platform constant for what the server sends.
 *
 * The address-book endpoint sends a plain name ("Windows", "Linux"); the rendezvous payload sends
 * a fuller string ("Windows 11 / 10.0.22631"). Both are handled, because the shape depends on
 * which endpoint the value came from and the UI matches on this to pick an icon. Anything
 * unrecognised is left empty rather than guessed at.
 */
function platformOf(os: string | undefined): string {
  if (!os) {
    return '';
  }
  const head = os.split(' / ')[0].trim().toLowerCase();
  if (head.startsWith('windows')) {
    return 'Windows';
  }
  if (head.startsWith('macos') || head.startsWith('mac os')) {
    return 'Mac OS';
  }
  if (head.startsWith('linux')) {
    return 'Linux';
  }
  if (head.startsWith('android')) {
    return 'Android';
  }
  if (head.startsWith('ios')) {
    return 'iOS';
  }
  // Before the Linux fallback below: a HarmonyOS peer can report an OpenHarmony build string,
  // and matching "linux" in that would give it the wrong mark.
  if (head.startsWith('harmonyos') || head.startsWith('openharmony')) {
    return 'HarmonyOS';
  }
  // The server sometimes sends a fuller string whose leading token is not the OS.
  if (os.toLowerCase().includes('linux')) {
    return 'Linux';
  }
  return '';
}

/**
 * Remove devices from one account book.
 *
 * The address book is the account's, not this device's: its entries live on the server, so
 * removing one is a DELETE against the book it belongs to. This is the same endpoint and body the
 * desktop client uses (`/api/ab/peer/{guid}` with a JSON array of ids), which is why it is here
 * and not in the bridge -- the bridge has no account, only this device's local store.
 *
 * The caller reloads the book afterwards rather than editing the stored copy in place: the server
 * is the authority on what the book now contains, and a local edit would drift from it.
 */
export async function deleteAddressBookPeers(guid: string, ids: string[]): Promise<DeleteResult> {
  if (guid.length === 0 || ids.length === 0) {
    return { success: false, message: $r('app.string.ab_remove_failed') };
  }
  const token = getLocalOption(LOCAL_OPTION_ACCESS_TOKEN);
  if (token.length === 0) {
    return { success: false, message: $r('app.string.account_not_signed_in') };
  }
  const base = await resolveApiServer();
  if (!base) {
    return { success: false, message: $r('app.string.account_no_server') };
  }

  try {
    const reply = await send('/api/ab/peer/' + encodeURIComponent(guid), token, ids);
    if (!reply.ok) {
      hilog.warn(DOMAIN, TAG, 'remove peers refused: %{public}s', errorOf(reply));
      return { success: false, message: errorOf(reply) };
    }
    return { success: true, message: $r('app.string.ab_remove_done') };
  } catch (e) {
    // A thrown request is a network failure, which is ordinary here and must reach the user as a
    // failure rather than as a silent success.
    const message = e instanceof Error ? e.message : String(e);
    hilog.warn(DOMAIN, TAG, 'remove peers failed: %{public}s', message);
    return { success: false, message: message };
  }
}

/**
 * POST with the account token, leaving the body as text.
 *
 * Does not throw: an unreachable endpoint and a refused one are both ordinary here, and each
 * caller would otherwise repeat the same handling.
 *
 * `withBody` distinguishes the two kinds of endpoint. The personal-book call takes a POST with no
 * parameters and expects an empty JSON object; the paged lists carry everything in the query string
 * and are sent with no body at all, which is what the desktop client does.
 */
async function post(url: string, token: string, payload?: Object,
                    withBody: boolean = true): Promise<TextReply> {
  const request = http.createHttp();
  try {
    const response = await request.request(url, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        // The scheme the desktop client uses; the server reads the token from here.
        'Authorization': `Bearer ${token}`
      },
      // Some endpoints take a POST with no parameters, which the server expects as an empty object
      // rather than an absent body.
      extraData: withBody ? JSON.stringify(payload ?? {}) : undefined,
      connectTimeout: 10000,
      readTimeout: 15000
    });
    const status = response.responseCode;
    return {
      ok: status === 200,
      status: status,
      text: typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result)
    };
  } finally {
    request.destroy();
  }
}

/**
 * A request whose method is not POST: DELETE, with a JSON body.
 *
 * Kept apart from {@link post} rather than folding a method argument into it, because every other
 * endpoint here is a POST and this is the only one that is not. The body carries the ids, which is
 * what the desktop client sends.
 */
async function send(url: string, token: string, ids: string[]): Promise<TextReply> {
  const request = http.createHttp();
  try {
    const response = await request.request(url, {
      method: http.RequestMethod.DELETE,
      header: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': `Bearer ${token}`
      },
      extraData: JSON.stringify(ids),
      connectTimeout: 10000,
      readTimeout: 15000
    });
    const status = response.responseCode;
    return {
      ok: status === 200,
      status: status,
      text: typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result)
    };
  } finally {
    request.destroy();
  }
}

/** Reads a paged reply that has already been fetched, for the one endpoint not using fetchPaged. */function pageOf<T>(reply: TextReply, _kind: string): T[] {
  try {
    const parsed = JSON.parse(reply.text) as PagedReply<T>;
    return parsed.data ?? [];
  } catch (e) {
    return [];
  }
}

/** An error message from a reply, falling back to the status when the body carries none. */
function errorOf(reply: TextReply): string {
  try {
    const parsed = JSON.parse(reply.text) as ErrorReply;
    if (parsed.error) {
      return String(parsed.error);
    }
  } catch (e) {
    // A non-JSON body on an error status is normal; the status is the useful part.
  }
  return `HTTP ${reply.status}`;
}

/**
 * The API server to talk to.
 *
 * Read from the core rather than from the front end's own copy: the core is what applies the
 * address, and signing in against a different server than the app is configured for would
 * authenticate in the wrong place.
 */
async function resolveApiServer(override?: string): Promise<string> {
  let server = override?.trim() ?? '';
  if (server.length === 0) {
    try {
      server = getApiServer().trim();
    } catch (e) {
      server = '';
    }
  }
  if (server.length === 0) {
    const config = await ConfigManager.getInstance().getServerConfig();
    server = config.apiServer.trim();
  }
  if (server.length === 0) {
    return '';
  }
  // A bare host:port is what the settings dialog accepts; the API is HTTP.
  if (!server.startsWith('http://') && !server.startsWith('https://')) {
    server = 'http://' + server;
  }
  // A trailing slash would double up against the paths appended to this.
  while (server.endsWith('/')) {
    server = server.substring(0, server.length - 1);
  }
  return server;
}
