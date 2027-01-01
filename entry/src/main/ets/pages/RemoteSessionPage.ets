/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppLog } from '../common/AppLog';
import { window, KeyboardAvoidMode, promptAction, display } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { VideoSurface } from '../components/VideoSurface';
import { RemoteCursor, CursorFeed, CursorShape } from '../components/RemoteCursor';
import { WindowInsets, windowInsets } from '../common/WindowInsets';
import { SessionBar } from '../components/SessionBar';
import { SessionEffects } from '../components/SessionEffects';
import { Breakpoint, observeBreakpoint, atLeast, usesSideNavigation } from '../common/Breakpoint';
import { ClipboardSync } from '../platform/ClipboardSync';
import { ClipboardBridge } from '../platform/ClipboardBridge';
import { ConfigManager } from '../platform/ConfigStorage';
import {
  sessionAdd, sessionStart, sessionClose, sessionIsConnected, sessionLogin, drawnScalePercent,
  sessionSend2fa, sessionGetEnableTrustedDevices,
  forgetSession,
  getLastRemoteId, translateCore, DisplaySize
} from '../platform/RustDeskBridge';
import { RemoteInput, noModifiers, Modifiers, desktopScale, desktopRect } from '../platform/RemoteInput';
import {
  getToggleOption, toggleOption,
  getImageQuality, setImageQuality, getCustomQuality, setCustomQuality, setCustomFps,
  QUALITY_BEST, QUALITY_BALANCED, QUALITY_LOW, QUALITY_CUSTOM,
  setDisplayMode, setDisplayScale, setDisplayPan,
  DISPLAY_FIT, DISPLAY_FILL, DISPLAY_ORIGINAL, DISPLAY_CUSTOM,
  switchDisplay, refreshVideo, setCodecPreference, restartRemoteDevice, changeResolution,
  lockRemoteScreen, takeScreenshot, switchSides, sendNote, sendCtrlAltDel,
  getAlternativeCodecs, getSessionOption, debugLog,
  getReverseMouseWheel, setReverseMouseWheel
} from '../platform/RustDeskBridge';
import { messageOf } from '../common/errors';
import { record } from '../common/Diagnostics';
import { beginBackgroundSession, endBackgroundSession } from '../platform/BackgroundSession';
import { textOf } from '../common/ResourceText';
import { newUuid } from '../common/uuid';
import { EventBus } from '../common/event-bus';
import { onAppLifecycleChange } from '../common/AppLifecycle';

const DOMAIN = 0x0000;
const EVENT_OWNER = 'session';
const TAG = 'RustDeskSession';

/**
 * Which kind of answer the prompt is collecting.
 *
 * Two strings rather than a boolean so the field can hold one and the sheet can name it in a log
 * line without a translation step.
 */
const PROMPT_PASSWORD = 'password';
const PROMPT_2FA = '2fa';

/**
 * How often the core's queued events are drained.
 *
 * The peer's pointer position arrives this way, so this is the rate the drawn pointer moves at.
 * Fifty times a second is smooth to the eye and costs one N-API call each time; it used to share
 * the settings tick below, which made the pointer update five times a second.
 */
const EVENT_POLL_MS = 20;
/**
 * How often the core's settings are read back.
 *
 * Ten synchronous N-API calls a tick, none of which changes without someone doing something, so
 * this is slow on purpose. It also drives the chrome's idle countdown.
 */
const SETTINGS_POLL_MS = 200;
/** Minimum gap between password-store write attempts (the first write is immediate). */
const PASSWORD_STORE_RETRY_MS = 2000;
/** How long the chrome stays up after the last interaction before it hides itself. */
const CHROME_IDLE_MS = 4000;
/** Fraction of the viewport at each edge that starts an edge pan of a zoomed desktop. */
const PAN_EDGE_BAND = 0.08;
/** Largest pan step per pointer report, in vp. */
const PAN_STEP_VP = 28;
/** A minimum edge band, so the gesture still works on a very short viewport. */
const PAN_EDGE_MIN_VP = 12;
/** A pan this small is not worth a renderer update. */
const PAN_EPSILON_VP = 0.01;
/**
 * How long after the last pinch report the zoom is written down.
 *
 * The gesture's own end is the normal trigger; this is for the gesture that never reports one,
 * where the preview would otherwise stay stretched for the rest of the session.
 */
const ZOOM_COMMIT_MS = 150;
/** How long after returning to the foreground to wait before asking the core if still connected. */
const ONLINE_RETURN_GRACE_MS = 500;
/** Wait for the surface to report its post-rotation size before re-fitting the picture. */
const ROTATION_FIT_DELAY_MS = 350;

/** How long the "already at fit-to-screen" note stays on screen. */
const ZOOM_HINT_MS = 1400;

/**
 * How long after a gesture last moved the pointer the peer's own report is ignored.
 *
 * The peer's report of where the pointer is arrives a round trip behind the finger, so drawing it
 * while a gesture is still driving the pointer makes the two disagree -- visibly, as two pointers.
 */
const POINTER_LOCAL_HOLD_MS = 350;

/** How often a peer's report of the pointer may re-seed the trackpad trace. */
const POINTER_SEED_MS = 250;

/**
 * The keys a soft keyboard does not provide.
 *
 * The names are the core's own -- see KEY_MAP in src/client.rs -- so they are passed through
 * rather than translated here.
 */
/**
 * Ask the peer to send its pointer.
 *
 * Off by default in the core, and the peer's side of that default is silence: it does not send
 * cursor data or positions at all unless the login request asks for them.
 */
const OPTION_SHOW_REMOTE_CURSOR = 'show-remote-cursor';

/** The quality the original client starts from. See kDefaultQuality in flutter/lib/consts.dart. */
const QUALITY_DEFAULT = 50;
/** The frame rate the custom quality dialog starts from. */
const FPS_DEFAULT = 30;
const FPS_MIN = 5;
const FPS_MAX = 120;
const QUALITY_MIN = 10;
/** The custom fit's scale range, as a percentage. */
const SCALE_MIN = 10;
const SCALE_MAX = 400;
/** The custom quality can go above 100 for a lossless-ish stream; see kMaxMoreQuality. */
const QUALITY_MAX = 2000;

/**
 * The options the session sheet offers.
 *
 * Names and labels follow otherDefaultSettings() in the original client, minus the ones that mean
 * nothing on a phone: there are no monitors to list, no toolbar to collapse, and no window focus to
 * follow when the whole desktop is one surface. The rest are the core's own names either way.
 */
const SESSION_OPTIONS: string[] = [
  'view-only',
  OPTION_SHOW_REMOTE_CURSOR,
  'zoom-cursor',
  // Hyphens, not underscores. The core's toggle knows these two by hyphenated names, and a name it
  // does not recognise only edits the client's own config -- no message reaches the peer, so the
  // switch moves and nothing happens. The original carries both spellings for this reason: the
  // underscored ones are config keys, these are the names the session toggle takes.
  'follow-remote-cursor',
  'follow-remote-window',
  'show-quality-monitor',
  'disable-audio',
  'disable-clipboard',
  // 'enable-file-copy-paste' is deliberately absent: this client syncs text only, so the switch
  // had nothing behind it -- it moved and nothing happened. A control that reports a state the app
  // cannot honour is worse than a missing one. Add it back together with file/image clipboard
  // support, not before.
  'lock-after-session-end',
  'privacy-mode',
  'i444',
  'reverse-mouse-wheel',
  'swap-left-right-mouse'
];

/**
 * The floating capsule's geometry, in vp.
 *
 * Two buttons side by side at the right edge: the toolbar toggle and the keyboard. It used to be a
 * narrow half-round tab with one button; a capsule with both controls is what the two things that
 * are used constantly deserve, and it reads as one control rather than a decoration on the edge.
 */
const HANDLE_BUTTON_VP = 44;
/** How wide the bottom bar may get: a centred pill, not a strip across the whole window.
 *  Five entries at about 88vp each -- enough for an icon over a two-character label, and no more
 *  than that: at 560 it read as a second system bar, at 440 it reads as one control. */
const BAR_MAX_VP = 400;

/** The bar's entries, in the order SessionBar builds them. */
const BAR_OPS = 0;
const BAR_INPUT = 1;
const BAR_INTERACT = 2;
const BAR_SCREEN = 3;
const BAR_KEYBOARD = 4;

/** Diameter of the round 结束 control, in vp. One touch target, sized to two characters. */
const END_CONTROL_VP = 56;

/**
 * How far the capsule's bottom sits above the bar's, in vp.
 *
 * The bar is 56vp tall and 16vp above the gesture inset; the capsule is 44vp. 16 + (56 - 44) / 2
 * puts the two on one line, which is what makes them read as the same row of controls.
 */
const BAR_LEVEL_OFFSET_VP = 22;

/**
 * The focus key of the keyboard panel's typing field.
 *
 * The field is 0x0, so it cannot be tapped; the only way to give it focus is to ask for it by key
 * once the panel is on screen. Exported nowhere: it is shared by the field and the request.
 */
const KEYBOARD_FIELD_KEY = 'remoteKeyboardField';

/**
 * How long to wait before focusing the field.
 *
 * One frame plus a layout pass. Asking in the same frame the panel is added does not work: the
 * field has not been measured yet, so it cannot take focus and the keyboard never comes up.
 */
const KEYBOARD_FOCUS_DELAY_MS = 120;

/**
 * Keys of the defaults the settings tab stores; see ConfigManager.getSessionDefault.
 *
 * These are the app's own values, not core options: the core keeps a user-default map but nothing in
 * this build applies it to a session, so the page that opens one reads them itself.
 */
const DEFAULT_DISPLAY_KEY = 'display-mode';
const DEFAULT_SCALE_KEY = 'display-scale';
const DEFAULT_POINTER_KEY = 'pointer-mode';
const DEFAULT_QUALITY_KEY = 'image-quality';
const DEFAULT_RESOLUTION_KEY = 'resolution';
const DEFAULT_CODEC_KEY = 'codec';
const DEFAULT_ORIENTATION_KEY = 'orientation';
/**
 * The session toggles the settings tab can start a session with.
 *
 * The names are the core's own option names -- the same ones the session's options panel toggles --
 * so applying a default here and changing one there cannot disagree.
 */
const DEFAULT_TOGGLE_KEYS: string[] = [
  'show-remote-cursor', 'zoom-cursor', 'show-quality-monitor', 'disable-audio',
  'reverse-mouse-wheel', 'swap-left-right-mouse'
];

/** Persist a session toggle as the value the next session starts from. */
function saveSessionToggleDefault(name: string, on: boolean): void {
  ConfigManager.getInstance().setSessionDefault(name, on ? '1' : '0').catch((e: Object) => {
    AppLog.w(TAG, 'could not save the default %{public}s: %{public}s', name, messageOf(e));
  });
}

/**
 * How long after a sheet is opened its predecessor's onDisappear still counts as a hand-over.
 *
 * The dismissal animation is shorter than this; a sheet opened within it is the one that owns the
 * state, and letting the outgoing sheet clear the state is what used to wipe a freshly opened panel.
 */
const SHEET_TAKEOVER_MS = 600;

/**
 * How long after the keyboard is asked for its still-zero height is ignored.
 *
 * The field is focused after one frame and the keyboard then animates up; until it does, the height
 * the ability publishes is zero, which is indistinguishable from "the keyboard was dismissed" unless
 * the request is remembered for a while.
 */
const KEYBOARD_RAISE_GRACE_MS = 900;

/**
 * The key combinations worth one tap.
 *
 * Each is a key name the core knows plus its modifiers; the labels are resource keys, so the row
 * follows the interface language like everything else.
 */
interface Shortcut {
  label: ResourceStr;
  /** The key the core sends, or empty for one of the specials below. */
  key: string;
  ctrl: boolean;
  alt: boolean;
  shift: boolean;
  /** The Windows/Command key, for Win+E and Win+L. */
  command?: boolean;
  /**
   * A keystroke that is not expressible as modifiers plus a key.
   *
   * Ctrl+Alt+Del is the one: Windows only treats the combination as a secure attention sequence
   * when it arrives through its own path, so the core has a dedicated call for it.
   */
  special?: string;
}

const SHORTCUTS: Shortcut[] = [
  { label: $r('app.string.session_shortcut_copy'), key: 'VK_C', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_paste'), key: 'VK_V', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_cut'), key: 'VK_X', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_undo'), key: 'VK_Z', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_redo'), key: 'VK_Z', ctrl: true, alt: false, shift: true },
  { label: $r('app.string.session_shortcut_select_all'), key: 'VK_A', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_find'), key: 'VK_F', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_save'), key: 'VK_S', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_new'), key: 'VK_N', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_open'), key: 'VK_O', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_close'), key: 'VK_W', ctrl: true, alt: false, shift: false },
  { label: $r('app.string.session_shortcut_switch'), key: 'VK_TAB', ctrl: false, alt: true, shift: false },
  // Windows' own two, which a phone keyboard has no way to produce.
  { label: $r('app.string.session_shortcut_win_e'), key: 'VK_E', ctrl: false, alt: false,
    shift: false, command: true },
  { label: $r('app.string.session_shortcut_lock'), key: 'VK_L', ctrl: false, alt: false,
    shift: false, command: true },
  { label: $r('app.string.session_shortcut_ctrl_alt_del'), key: '', ctrl: false, alt: false,
    shift: false, special: 'ctrl-alt-del' },
];

/**
 * The key name the core uses for each printable character, for the length of the string.
 *
 * A name per character or nothing: the caller only takes this path when every character has one,
 * because half a combination sent as keys and half as text is worse than either.
 */
/**
 * The core's key name for a printable character, or empty when there is none.
 *
 * Used only when a modifier is latched: the peer has to receive a *key* for a shortcut to mean
 * anything, and plain text carries no modifier state.
 *
 * The first version knew A-Z, 0-9 and space, so Ctrl+punctuation fell back to text and lost the
 * modifier. The table below covers the printable ASCII range with the key that types each
 * character, including the shifted ones -- Ctrl+Shift+7 for `&` is exactly what a keyboard sends,
 * and rebuilding that is the point.
 */
function keyNameOf(ch: string): string {
  if (ch.length !== 1) {
    return '';
  }
  const upper = ch.toUpperCase();
  if (upper >= 'A' && upper <= 'Z') {
    return 'VK_' + upper;
  }
  if (ch >= '0' && ch <= '9') {
    return 'VK_' + ch;
  }
  switch (ch) {
    case ' ': return 'VK_SPACE';
    // Unshifted punctuation, as its own key.
    case '`': return 'VK_GRAVE';
    case '-': return 'VK_MINUS';
    case '=': return 'VK_EQUAL';
    case '[': return 'VK_LEFT_BRACKET';
    case ']': return 'VK_RIGHT_BRACKET';
    case '\\': return 'VK_BACK_SLASH';
    case ';': return 'VK_SEMICOLON';
    case '\'': return 'VK_QUOTE';
    case ',': return 'VK_COMMA';
    case '.': return 'VK_PERIOD';
    case '/': return 'VK_SLASH';
    // Shifted punctuation, as the same key. The caller adds Shift when it differs from the key's
    // own character, so `!` becomes Shift+1 rather than a key called VK_EXCLAMATION that no
    // keyboard has.
    case '~': return 'VK_GRAVE';
    case '_': return 'VK_MINUS';
    case '+': return 'VK_EQUAL';
    case '{': return 'VK_LEFT_BRACKET';
    case '}': return 'VK_RIGHT_BRACKET';
    case '|': return 'VK_BACK_SLASH';
    case ':': return 'VK_SEMICOLON';
    case '"': return 'VK_QUOTE';
    case '<': return 'VK_COMMA';
    case '>': return 'VK_PERIOD';
    case '?': return 'VK_SLASH';
    case '!': return 'VK_1';
    case '@': return 'VK_2';
    case '#': return 'VK_3';
    case '$': return 'VK_4';
    case '%': return 'VK_5';
    case '^': return 'VK_6';
    case '&': return 'VK_7';
    case '*': return 'VK_8';
    case '(': return 'VK_9';
    case ')': return 'VK_0';
    case '\n': return 'VK_RETURN';
    case '\t': return 'VK_TAB';
    default: return '';
  }
}

/**
 * Whether the character needs Shift held to be typed on a US layout.
 *
 * Every symbol whose key's unshifted character is different. Checked per character rather than per
 * key, because the same key carries two: `1` and `!`, `-` and `_`.
 */
function needsShift(ch: string): boolean {
  return '~!@#$%^&*()_+{}|:"<>?'.indexOf(ch) >= 0;
}

/** The key names for a run of text, or an empty list if any character has none. */
function committedKeyNames(value: string): string[] {
  const names: string[] = [];
  for (let i = 0; i < value.length; i++) {
    const name = keyNameOf(value.charAt(i));
    if (name.length === 0) {
      return [];
    }
    names.push(name);
  }
  return names;
}

const SPECIAL_KEYS: string[] = [
  'VK_ESCAPE', 'VK_TAB', 'VK_LEFT', 'VK_UP', 'VK_DOWN', 'VK_RIGHT',
  'VK_HOME', 'VK_END', 'VK_DELETE', 'VK_RETURN', 'VK_BACK'
];

/**
 * What the core queues when it has something to tell the user.
 *
 * It pushes these as a JSON object, so using the event string directly put braces and field names
 * on screen. Only `text` is worth showing: the title is the dialog's own heading and the link is
 * a URL this page has nowhere to open.
 */
/** One of the peer's pointer bitmaps, decoded once and kept. */
interface CursorBitmap {
  bitmap: image.PixelMap;
  hotX: number;
  hotY: number;
  width: number;
  height: number;
}

/**
 * What the peer reports about the stream.
 *
 * Sent as its own event on the same queue as everything else, roughly once a second, and only
 * meaningful while the quality monitor is on.
 */
interface QualityStats {
  speed: string;
  fps: string;
  delay: string;
  codec: string;
  chroma: string;
  bitrate: string;
}

/**
 * Everything the core sends that describes the session rather than announcing something.
 *
 * One type for the whole family rather than one per event: they share a queue and a name field, and
 * the fields are read per name anyway. The alternative was a type each and three passes over the
 * same string to find out which one it was.
 */
interface SessionEvent {
  name?: string;
  // peer_info
  platform?: string;
  displays?: string;
  current_display?: string;
  /** The sizes this peer's display can be asked for, as the peer reports them. */
  resolutions?: string;
  fingerprint?: string;
  // update_quality_status
  speed?: string;
  fps?: string;
  delay?: string;
  target_bitrate?: string;
  codec_format?: string;
  chroma?: string;
  // cursor_*
  id?: string;
  hotx?: string;
  hoty?: string;
  width?: string;
  height?: string;
  colors?: string;
  x?: string;
  y?: string;
  // connection_ready
  /** Whether the transport ended up end-to-end encrypted. */
  secure?: string;
  /** "true" when the peer was reached without a relay. */
  direct?: string;
  /** The transport's own name, e.g. "tcp" or "webrtc". */
  stream_type?: string;
}

/**
 * A size the peer's display can be asked for.
 *
 * The peer reports the ones it has, largest first, and changing to one is a request to that peer's
 * display service rather than anything this side renders.
 */
interface PeerResolution {
  width: number;
  height: number;
}

/** One of the peer's displays, as the peer reports it. */
interface PeerDisplay {
  x: number;
  y: number;
  width: number;
  height: number;
}

/** One line of the quality monitor. */
interface StatRow {
  /** A resource, not a string: these are the only labels in the app that were literal English. */
  label: ResourceStr;
  value: string;
}

/**
 * One row of a panel that groups the session's commands by what they act on.
 *
 * A command row and a row that opens a deeper panel are different things, and the row says which:
 * the second one carries the platform's chevron, the first one does not. That is the same rule the
 * settings tab follows, and it is what makes a panel scannable instead of a list of equal-looking
 * lines.
 */
interface PanelRow {
  key: string;
  label: ResourceStr;
  /** Optional second line: what a switch/choice actually means. */
  hint?: ResourceStr;
  /** Leading glyph for command rows. */
  icon?: Resource;
  /** Right-hand detail: the current value of a choice, or empty. */
  value?: ResourceStr;
  /** Runs here; no chevron, because there is nowhere to go. */
  action?: () => void;
  /** Opens a deeper panel, and the row says so with a chevron. */
  opens?: () => void;
  /**
   * Render the row as the system's PasteButton.
   *
   * Tapping it is what grants this app a one-shot clipboard read, so it is the only compliant way to
   * send this device's copied text to the peer.
   */
  paste?: boolean;
  /**
   * The row is an on/off setting, and this is its state.
   *
   * Single-choice lists use the platform's Radio now (pointer mode, quality, fit, resolution,
   * codec); this row type is only for on/off settings and commands.
   */
  on?: boolean;
}

/** A titled group of rows: what the settings tab calls a section. */
interface PanelSection {
  title?: ResourceStr;
  rows: PanelRow[];
}

/**
 * One of the session's on/off options, with a label the sheet can show.
 */
/**
 * The session's own options, with labels the sheet can show.
 */
interface SessionOption {
  name: string;
  label: Resource;
}

interface CoreMessage {
  text: string;
  /**
   * The core's own title for the message, translated.
   *
   * It is the half that says *why*. The core sends a challenge as
   * `msgbox("re-input-password", err, "Do you want to enter again?", "")` -- title "Wrong
   * Password", text "Do you want to enter again?" -- and this page used to keep only the text, so
   * a user whose password was rejected saw the question and never the reason. Empty when the core
   * sent none.
   */
  title: string;
  /**
   * The same title before translation -- the core's own English wording.
   *
   * Needed because the translated form cannot be branched on: a locale may translate two
   * different titles to the same text, and the second-factor challenge carries two of them
   * ("2FA Required" and "Wrong 2FA Code") under one type.
   */
  rawTitle: string;
  isError: boolean;
  /**
   * What the core calls this message.
   *
   * Not decoration: for a password challenge the type is the only thing that says which of the
   * several password dialogs is wanted. The text is for the user to read, not to branch on.
   */
  type: string;
}

/**
 * A queued event as it arrives, before it is read.
 *
 * Every event carries `name`; only a message box also carries `text`.
 */
interface CoreMsgbox {
  name?: string;
  type?: string;
  title?: string;
  text?: string;
  link?: string;
}

/**
 * How wide the status text may grow before it ellipsises, in vp.
 *
 * A peer id is short, but a core message can be a sentence, and this block sits over the picture.
 */

/**
 * A remote session: the peer's desktop, with the session's status and its action over it.
 *
 * The page owns the session's life. It registers the session with the core, starts the
 * connection, and tears both down on the way out. The picture is drawn by the core straight into
 * the surface -- see components/VideoSurface.ets and flutter/ohos/native/src/surface.rs -- so
 * nothing on this page is per-frame.
 */
@ComponentV2
export struct RemoteSessionPage {
  @Param targetId: string = '';
  /** The password the user entered, already checked against the peer by the core. */
  @Param password: string = '';
  /** True when the password is the peer's one-time password rather than its permanent one. */
  @Param passwordIsShared: boolean = false;
  /**
   * Whether the accepted password should be kept for the next connection.
   *
   * The dialog's "remember" box lives a page above this one, and this is the only place that knows
   * when the password has actually worked -- so the answer is carried down rather than acted on
   * when the box is ticked. A one-time password is never kept, whatever the box says.
   */
  @Param rememberPassword: boolean = true;
  /** Bumped by the page above when the system back key should close an open panel first. */
  @Param panelCloseTick: number = 0;
  @Event onDisconnect: () => void = () => {};
  /**
   * Open a file transfer to this peer.
   *
   * A transfer is its own session rather than a mode of this one, so this page cannot start it --
   * it asks the page above, which owns the routing.
   */
  @Event onFileTransfer: () => void = () => {};
  /** Tells the page above whether a panel is open, so back closes the panel before the session. */
  @Event onPanelVisibilityChange: (open: boolean) => void = () => {};

  /**
   * Identifies this session to the core. Generated here and kept for the session's life, because
   * every later call -- close, video -- is keyed on it.
   */
  @Local private sessionId: string = '';
  /**
   * What the control reports: the newest thing either this page or the core has said.
   *
   * A ResourceStr rather than a string because the page's own messages are resource strings and
   * the core's are plain text. The two flags below exist because a Resource has no length to test.
   */
  /**
   * Why the session ended, when it ended without the user asking.
   *
   * `close` used to be reported as a status line in the toolbar -- which fades out after four
   * seconds and leaves the user looking at a frozen picture with no way to act. The peer saying
   * goodbye is the one moment the session cannot recover from on its own, so it gets an answer.
   */
  @Local private disconnectedOpen: boolean = false;
  /** True while reconnect() is tearing down the old session and dialling again. */
  private reconnecting: boolean = false;
  @Local private disconnectReason: ResourceStr = $r('app.string.session_disconnected_body');
  /** Whether this page is taking the session down itself, so its `close` is expected. */
  private closing: boolean = false;
  /** Whether the one-time gesture guide is up. */
  @Local private gestureGuide: boolean = false;
  /**
   * How the session was reached, from the core's `connection_ready` event.
   *
   * The peer's status line says "connected"; it does not say whether the traffic went straight to
   * the peer or through a relay, and that is the difference between a fast session and a slow one.
   * Both are known only from that event, so they are recorded when it arrives.
   */
  @Local private isDirect: boolean = false;
  @Local private isSecure: boolean = false;
  @Local private connectionKind: string = '';
  /** The peer's pointer is described once per install; see ConfigManager.gestureGuideShown. */
  private gestureGuideAsked: boolean = false;
  /** Whether the renderer has put a picture on screen yet. */
  @Local private firstFrame: boolean = false;
  @Local private status: ResourceStr = $r('app.string.status_ready');
  /** Whether `status` is a failure, so it is shown in the warning colour. */
  @Local private statusIsError: boolean = false;
  /**
   * Whether this page has said anything yet.
   *
   * The core reports a status of its own, in its own words and in English; it is used until this
   * page has something better to say, which is what stops the core's wording overwriting a
   * translated line that is already there.
   */
  @Local private statusReported: boolean = false;
  /** False until something has actually been reported. */
  @Local private remoteId: string = '';
  /** Whether the peer is waiting for a password. */
  @Local private passwordPromptOpen: boolean = false;
  /**
   * A password sent to the core whose acceptance is not yet known.
   *
   * Kept only until the session confirms it: the password is remembered for the next connection
   * once it is known to be right, and never before.
   */
  private submittedPassword: string = '';
  /** When the last password-store write was attempted; throttles retries on failure. */
  private lastPasswordStoreAttemptMs: number = 0;
  /** What the core asked, shown above the field. */
  @Local private promptQuestion: string = '';
  /**
   * The core's own title for the challenge, shown as the reason.
   *
   * The question alone ("Do you want to enter again?") never said why the password was wanted
   * again; this is the core's answer ("密码错误"), and it is what the prompt is really about.
   */
  @Local private promptReason: string = '';
  /**
   * What kind of challenge is being answered: a password, or a second factor.
   *
   * The two go to different core channels. A code sent as a password is compared against the
   * password the peer already has and fails every time, which is what a peer with two-step
   * verification did before this distinguished the two.
   */
  @Local private promptKind: string = PROMPT_PASSWORD;
  /** Whether the peer offers to remember this device after a second factor; asked once per prompt. */
  @Local private promptCanTrustDevice: boolean = false;
  /** Whether the user asked to be remembered for it. */
  @Local private promptTrustDevice: boolean = false;
  /** How many attempts this connection has made, so the user can see it is not their imagination. */
  @Local private promptAttempts: number = 0;
  @Local private passwordInput: string = '';
  /**
   * Whether the last submit was refused for being empty.
   *
   * The sheet's confirm button cannot be disabled (`ButtonOptions` has no `enabled`), so an empty
   * answer used to do nothing at all: the sheet stayed, the button looked pale but reacted, and
   * nothing said why. Reported from the device as "重新输入发现弹出一直没消失".
   */
  @Local private passwordNeedsAnswer: boolean = false;
  /** Whether the alternative codecs have been asked for, so an empty answer is not re-asked. */
  private codecsAsked: boolean = false;
  @Local private started: boolean = false;
  /**
   * Whether the status strip and the action bar are showing.
   *
   * They cover part of the peer's desktop, and once a session is up they repeat what the user
   * already knows. They hide after a few idle seconds and return on a touch, which is how a remote
   * desktop is normally driven; the alternative is a strip of chrome over the picture all session.
   */
  @Local private chromeVisible: boolean = true;
  /**
   * Whether the on-screen keyboard panel is up.
   *
   * A phone has no keyboard of its own, so a remote desktop needs one to be reachable at all; the
   * panel carries a text field for typing and the keys a soft keyboard does not have.
   */
  @Local private keyboardOpen: boolean = false;
  /** Held modifiers, applied to the next key that is sent. */
  @Local private modCtrl: boolean = false;
  @Local private modAlt: boolean = false;
  @Local private modShift: boolean = false;
  /**
   * The Windows/Command key.
   *
   * The core calls it "command" (VK_COMMAND); on a Windows peer it is the Windows key, on a Mac
   * the Command key. Same modifier either way, which is why one latch serves both.
   */
  @Local private modCmd: boolean = false;
  /** What the field currently holds, so only the difference is sent. */
  @Local private typed: string = '';
  /**
   * The field content as last synchronised to the peer (via onWillInsert / onWillDelete, or via
   * the onChange fallback below). Diffed against the field's real value so a text change that
   * arrives WITHOUT a committed-insert event -- voice input, paste-by-IME, whole-field replace --
   * is still forwarded instead of silently disappearing.
   */
  private lastSyncedField: string = '';
  /** Set by onWillInsert when it forwarded the insertion: the next onChange is its echo. */
  private pendingInsert: boolean = false;
  /** Likewise for onWillDelete. */
  private pendingDelete: boolean = false;

  // --- the peer's pointer -------------------------------------------------------------------
  //
  // The peer sends its cursor as its own event, separately from the picture, so it has to be drawn
  // over the surface. Without it a tap moves something the user cannot see, which reads as "the
  // touch did nothing" even though the peer applied it.
  //
  // What is drawn lives in `cursorFeed` rather than in state: the pointer moves on every touch
  // event, and state would rebuild this page -- and with it the surface, the bar and every sheet --
  // for each one. Only the position the peer itself reports is kept as state, because the trackpad
  // trace seeds from it.
  private cursorFeed: CursorFeed = new CursorFeed();
  /**
   * The position the peer last reported, in its own pixels.
   *
   * Deliberately not `@State`: the peer reports a position on every pointer move, and holding it in
   * state rebuilt this page -- surface, bar and every sheet -- once per move, on every drag. The
   * overlay is fed imperatively instead; the only reader is the trackpad trace, and
   * `pointerRevision` is what tells it to look again, at a rate that is worth a rebuild.
   */
  private cursorX: number = 0;
  private cursorY: number = 0;
  private cursorKnown: boolean = false;
  /** Whether a cursor bitmap has arrived (possibly before the desktop size was known). */
  private cursorShapeSeen: boolean = false;
  /** The peer's desktop size, reported by the surface once it knows it. */
  @Local private displayWidth: number = 0;
  @Local private displayHeight: number = 0;
  /** This page's own size, which is what the desktop is fitted into. */
  @Local private surfaceW: number = 0;
  @Local private surfaceH: number = 0;
  /**
   * The system bars' heights, published by the ability.
   *
   * Only needed while the window is drawn edge to edge: the framework insets content on its own in a
   * normal window, and this page has to do it itself in a full-screen one.
   */
  @Local private insets: WindowInsets = windowInsets();

  /** The root page's bottom edge in vp (global coordinates), updated on layout changes. */
  @Local private rootBottomVp: number = 0;

  /**
   * Extra bottom padding when the keyboard still covers part of the resized page (vp).
   *
   * RESIZE normally shrinks the page to end above the keys, but on devices with a status-bar inset
   * it can leave a small tail (measured ~43vp on LMR-AL10) under the keyboard top, which made the
   * floating capsule look slightly overlapped. Compare the real page bottom with the keyboard top
   * instead of assuming a device: the same rule fits every phone and tablet.
   */
  private keyboardOverlapVp(): number {
    if (!this.keyboardOpen || this.insets.keyboardPx <= 0 || this.rootBottomVp <= 0) {
      return 0;
    }
    try {
      const ctx = this.getUIContext();
      const screenHeightVp = ctx.px2vp(display.getDefaultDisplaySync().height);
      const keyboardTopVp = screenHeightVp - ctx.px2vp(this.insets.keyboardPx);
      return Math.max(0, Math.round((this.rootBottomVp - keyboardTopVp) * 100) / 100);
    } catch (e) {
      AppLog.w(TAG, 'could not measure keyboard overlap: %{public}s', messageOf(e));
    }
    return 0;
  }

  /**
   * The keyboard went away without this page asking.
   *
   * keyboardOpen drives the panel, the capsule's lit button and the layout around the keyboard, and
   * it was only ever cleared by our own toggle: dismissing the system keyboard with its own control
   * left the page believing one was still up. The height the ability publishes is the fact.
   */
  @Monitor('insets.keyboardPx')
  onKeyboardHeightChanged(monitor: IMonitor): void {
    if (this.insets.keyboardPx > 0) {
      return;
    }
    if (!this.keyboardOpen || this.keyboardRaisingUntilMs > Date.now()) {
      // Ignored while the page is still raising the keyboard: between the request and the keyboard
      // appearing the height is zero, and taking that for a dismissal would close the panel in the
      // same frame it was opened.
      return;
    }
    this.keyboardOpen = false;
    this.clearMods();
  }

  /**
   * System back while a panel is open.
   *
   * The wide panel is this page's own overlay, so the back key reaches the page above us. It bumps
   * panelCloseTick; close the panel and leave the session alone. (The narrow bindSheet path still
   * dismisses itself first; if the tick arrives there, closeSheet() is equally correct.)
   */
  @Monitor('panelCloseTick')
  onPanelCloseRequested(monitor: IMonitor): void {
    if (this.activeSheet !== 'none') {
      this.closeSheet();
    }
  }

  /**
   * Whether the keyboard button's last gesture was a long press.
   *
   * Set by the long press that opens the keys sheet and consumed by the click that follows it, so
   * one gesture does not both open the sheet and toggle the keyboard.
   */
  private longPressedKeyboard: boolean = false;

  /** Until when a keyboard this page asked for is still on its way; see onKeyboardHeightChanged. */
  private keyboardRaisingUntilMs: number = 0;
  /** Bumped when the peer names its cursor's position, so the trace can re-seed. */
  @Local private pointerRevision: number = 0;
  /** Bumped once the new session's first frame has been drawn; resets the surface's gesture trace. */
  @Local private newSessionRevision: number = 0;
  /** When `pointerRevision` was last bumped, so a stream of reports cannot rebuild the page. */
  private pointerSeedAtMs: number = 0;
  /** When a gesture last moved the pointer itself, so a lagging report does not fight it. */
  private lastLocalPointerAtMs: number = 0;
  /** The last position the peer named, held until there is a desktop to draw it on. */
  private lastRemoteCursorX: number = 0;
  private lastRemoteCursorY: number = 0;
  private remoteCursorKnown: boolean = false;
  /** Whether the gesture that just ended was a drag, so the click is not also taken. */


  /**
   * Cursor bitmaps by the id the peer gives them.
   *
   * There are a handful -- arrow, text beam, resize handles, busy -- and the peer sends each once
   * and then refers to it by id, so decoding one per position event would be a decode per frame.
   */
  private cursorCache: Map<string, CursorBitmap> = new Map();
  /** Whether this session has already asked for the cursor, so it is asked for exactly once. */
  /** Whether the orientation has been asked for, so the device is not re-rotated every poll. */
  private orientationApplied: boolean = false;
  /** The window's current width band, which the bar narrows itself for. */
  @Local private breakpoint: Breakpoint = Breakpoint.Sm;
  private stopObservingBreakpoint: () => void = () => {};
  /** Whether the input path's state has been written to the log yet. */


  // --- the session's controls ---------------------------------------------------------------
  //
  // The same set the original client's session toolbar offers, which is what a remote desktop is
  // expected to have: how the picture is fitted, how good it is, whether the peer sees the input,
  // and the options that change what the peer does.
  /**
   * Which sheet is up, if any.
   *
   * One value rather than a flag each. ArkUI honours a single bindSheet per component, so chaining
   * four of them means only the last ever opens and the rest are silently dead -- measured on
   * device, where the quality sheet was tapped, the state changed, and nothing appeared.
   */
  @Local private activeSheet: string = 'none';
  /**
   * Whether the sheet is showing, kept apart from which sheet it is.
   *
   * These are two states, not one. `bindSheet` used to be given the expression
   * `activeSheet !== 'none'`, so closing a sheet had to clear `activeSheet` -- and the content
   * builder keys off that same value. The content therefore vanished the instant the close began,
   * while the surface went on animating out: on the emulator, after submitting a password the user
   * was left looking at an empty white sheet with its close button for a moment, which reads as a
   * popup that will not go away (and was reported as exactly that).
   *
   * Two values means the content stays mounted until the sheet has actually disappeared, and
   * `activeSheet` is cleared in onDisappear, once nothing is drawing it any more.
   */
  @Local private sheetOpen: boolean = false;
  /**
   * Wide panels (tablet / phone landscape) are an in-page overlay, not a prompt dialog.
   *
   * openCustomDialog's builder did not re-render when @Local state changed: selecting a pointer
   * mode left the tick on the old row until the dialog was closed and reopened (which flashed).
   * An overlay inside this page's own Stack updates normally and can be capped to the real screen
   * height, which the old fixed 640vp dialog could not on a landscape phone (its bottom rows were
   * below the display and the Scroll could not reach them).
   */
  @Local private widePanelOpen: boolean = false;

  /**
   * The panel hierarchy: the root panel is the Navigation's own page, every deeper panel is a
   * NavDestination pushed here.
   *
   * The platform's Navigation is what draws the back arrow in the title bar and handles the back
   * gesture one level at a time; a hand-rolled stack had neither, and its back control lived inside
   * the scrolling content, so it could only be used after scrolling to the top.
   */
  private panelPath: NavPathStack = new NavPathStack();

  /**
   * When the current sheet was opened, in milliseconds.
   *
   * Used to tell "a new sheet has taken over" apart from "the system dismissed this one" in
   * onDisappear. The sheet can be dismissed by the user -- scrim, drag down, the close control --
   * without asking the page first, and the page's own state then still said a panel was open: the
   * bar's entry stayed lit, and tapping it closed a panel that was already gone, so it could not be
   * opened again.
   */
  private sheetOpenedAtMs: number = 0;
  /** The scale for the custom fit, as a percentage. */
  @Local private customScale: number = 100;
  /** The scale a pinch has reached, before it is written into `customScale` when the fingers leave. */
  private zoomLivePercent: number = 100;
  /** The pending write-down of a pinch that has stopped reporting, or -1. */
  private zoomCommitTimer: number = -1;
  /** Whether a pinch has just been told it is already at its smallest. */
  @Local private zoomHint: boolean = false;
  /** The pending hide of that note, or -1. */
  private zoomHintTimer: number = -1;
  /** The display mode the renderer is known to be in, so it is only told when it changes. */
  private pushedDisplayMode: number = -1;
  /**
   * The peer's displays, and which one is being shown.
   *
   * Arrives with the peer info rather than being asked for: the core is told the layout when the
   * session starts and passes it on as an event, and a peer can gain or lose a monitor mid-session.
   */
  @Local private displays: PeerDisplay[] = [];
  /**
   * The sizes the peer says its display can take.
   *
   * More than one is what makes the chooser worth showing: a peer that reports a single size has
   * nothing to choose between, and the official client hides it in exactly that case.
   */
  @Local private resolutions: PeerResolution[] = [];
  @Local private currentDisplay: number = 0;
  /**
   * Which display `displayWidth`/`displayHeight` describe.
   *
   * -1 until one has been read. A display switch makes this stale, which is how the size gets
   * re-read: see refreshDisplaySize.
   */
  private displaySizeFor: number = -1;
  /** The peer's platform, which decides whether its own navigation keys are offered. */
  @Local private peerPlatform: string = '';
  /**
   * The codecs the peer can also be asked for, as the core names them.
   *
   * Read from the core rather than hard-coded: which ones a peer supports depends on it and on the
   * build of the core, and offering one it cannot decode would fail the session rather than the
   * choice.
   */
  @Local private codecs: string[] = [];
  /** The codec preference in force. "auto" is the core's own default. */
  @Local private codec: string = 'auto';
  /** Whether a drag moves the pointer relatively rather than pointing at a spot. */
  @Local private trackpad: boolean = false;
  /** What is being typed into the note sheet. */
  @Local private noteText: string = '';
  /**
   * The peer's certificate fingerprint.
   *
   * Sent once when the session is established. Its only use on this side is to be copied and
   * compared out of band, which is how a user checks they are talking to the machine they think.
   */
  @Local private fingerprint: string = '';
  /**
   * Whether the session is held in landscape.
   *
   * On by default, because a phone held upright and a landscape desktop have nothing in common: the
   * picture is fitted to the width and everything below it is margin, so a 2560-wide desktop is
   * shown a sixth of its size in a band across the middle. Turned on its side the same desktop
   * fills most of the screen, which is the difference between a picture you can read and one you
   * cannot. It stays switchable because a portrait desktop, or a user holding the phone flat, wants
   * the other answer.
   */
  @Local private landspace: boolean = true;

  /** Which of the renderer's three fits is in use. See setDisplayMode. */
  @Local private displayMode: number = DISPLAY_FIT;
  /** How far the visible window has panned over a zoomed desktop, in vp. */
  @Local private panX: number = 0;
  @Local private panY: number = 0;
  /** Whether the system bars are hidden. */
  @Local private fullscreen: boolean = false;
  /** The quality name in force, and the custom pair when it is the one in use. */
  @Local private imageQuality: string = QUALITY_BALANCED;
  @Local private customQuality: number = QUALITY_DEFAULT;
  @Local private customFps: number = FPS_DEFAULT;
  /**
   * The options that change what the peer does, read from the core when the sheet opens.
   *
   * Held as a list rather than one field each: they are all the same thing -- a name the core
   * knows and a boolean -- and the sheet is built from the same list. The names are the original
   * client's, from otherDefaultSettings() in flutter/lib/common/widgets/setting_widgets.dart.
   */
  @Local private options: SessionOption[] = [];
  @Local private viewOnly: boolean = false;
  /** Whether the pointer is drawn enlarged. Read from the core alongside viewOnly. */
  @Local private zoomCursor: boolean = false;
  /** Whether the peer's pointer data is requested instead of painted into the picture. */
  @Local private showRemoteCursor: boolean = false;
  @Local private reverseWheel: boolean = false;
  @Local private swapMouseButtons: boolean = false;
  /** Whether the peer's own numbers are shown over the picture. */
  @Local private showQualityMonitor: boolean = false;
  @Local private stats: QualityStats = {
    speed: '', fps: '', delay: '', codec: '', chroma: '', bitrate: ''
  };

  private timerId: number = -1;
  private settingsTimerId: number = -1;
  /** Removes this page's foreground/background listener; see aboutToDisappear. */
  private stopLifecycleWatch: () => void = () => {};
  /** Milliseconds of no interaction left before the chrome hides itself. */
  private chromeIdleMs: number = CHROME_IDLE_MS;
  /** Guards against starting twice, which would leave a second connection behind. */
  private startAttempted: boolean = false;
  aboutToAppear(): void {
    observeBreakpoint(this.getUIContext(), (bp: Breakpoint) => {
      this.breakpoint = bp;
    });
    // RESIZE rather than the default OFFSET.
    //
    // OFFSET moves the page up but leaves its height unchanged, so a stack filling the page keeps
    // its old, full height and the keyboard covers the bottom of it: the keyboard panel was left
    // 28px tall, squeezed into whatever the stack still had room for. RESIZE shrinks the page to
    // what is left, so the stack gets the real remaining height and the panel is laid out with the
    // 164vp it asks for.
    //
    // Set here rather than in the ability because it is this page that has a panel under the
    // keyboard; the other pages have nothing to resize for.
    try {
      // Portrait now uses the same RESIZE avoidance as landscape: the page shrinks to the space
      // above the keyboard, so the picture (and anything aligned to the bottom of the page, like a
      // floating capsule or an input strip) stops just above the keys instead of being partly
      // covered by them. The previous NONE left the bottom of the session underneath the keyboard
      // on every phone size -- "有一点点重叠" -- and only moving the page up (OFFSET) or resizing
      // it can prevent that. RESIZE adapts to the actual keyboard height, keyboard insets, and
      // viewport width: on a smaller phone or a tablet the same rule keeps the content clear.
      this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    } catch (e) {
      AppLog.w(TAG, 'could not set the keyboard avoid mode: %{public}s', messageOf(e));
    }
    // A subscriber that drives the queue itself.
    //
    // The pointer position arrives through this queue and has to be read at 20ms; the bus's own
    // timer runs at 100ms, which made aiming in mouse mode feel stuck. So this page registers for
    // delivery but asks the bus not to poll for it, and its timer calls drainAs instead.
    EventBus.getInstance().subscribe(EVENT_OWNER, (event: string) => this.handleBusEvent(event), true);
    this.sessionId = this.newSessionId();
    record('session', 'opening ' + this.rawTarget());
    this.beginSession();
    this.applySessionDefaults();
    this.timerId = setInterval(() => {
      this.pollEvents();
    }, EVENT_POLL_MS);
    this.settingsTimerId = setInterval(() => {
      this.pollSettings();
    }, SETTINGS_POLL_MS);
    // A session is watched rather than typed into; the screen going to sleep ends it.
    this.holdScreenOn(true);
    // A session is full-screen, so this page has no layout of its own to adapt -- except the bar,
    // which is a fixed row of controls and does not fit across a narrow window.
    this.stopObservingBreakpoint = observeBreakpoint(this.getUIContext(), (bp: Breakpoint) => {
      this.breakpoint = bp;
    });
    this.stopLifecycleWatch = onAppLifecycleChange((active: boolean) => {
      this.setPageTimersActive(active);
      if (active) {
        // The peer can go away while the app is in the background: the system froze the UI
        // timers and the core's "close" event was dropped or missed. Returning to a frozen frame
        // with no explanation is the "画面还卡着不动，不知道已经离线" report. Ask the core directly
        // after a short grace so a reconnect already under way does not flash "offline".
        this.scheduleOnlineCheck();
      }
    });
  }

  private onlineCheckTimer: number = -1;
  private rotationFitTimer: number = -1;

  /** Ask the core whether this session is still connected, shortly after returning to foreground. */
  private scheduleOnlineCheck(): void {
    if (this.onlineCheckTimer !== -1) {
      clearTimeout(this.onlineCheckTimer);
    }
    this.onlineCheckTimer = setTimeout(() => {
      this.onlineCheckTimer = -1;
      this.checkSessionOnline();
    }, ONLINE_RETURN_GRACE_MS);
  }

  /**
   * Show the disconnected prompt when the core reports the session's connection round is over.
   * Only while the page is still showing this session and no prompt is already up; a reconnect
   * resets the flag and status line.
   */
  /**
   * Raise the disconnect prompt only after the core confirms the session is really gone.
   *
   * The 'close' event and "Connection" error messages can arrive while the session is still
   * alive (renegotiation, transient ICE/timeout blips). Showing a full-screen "disconnected"
   * state in that case is exactly the false alarm that made the UI look broken while it was
   * actually online. sessionIsConnected() is the single source of truth.
   */
  private confirmDisconnected(source: string): void {
    if (this.sessionId.length === 0 || this.closing || this.disconnectedOpen) {
      return;
    }
    if (this.reconnecting) {
      return;
    }
    if (!this.started) {
      return;
    }
    // Not connected yet (still dialing / first frame pending): a false sessionIsConnected here is
    // normal and must not raise the disconnect prompt -- that would flash the error page during
    // every startup. Only a session that has shown its picture can be "disconnected".
    if (!this.firstFrame) {
      return;
    }
    if (sessionIsConnected(this.sessionId)) {
      AppLog.i(TAG, 'ignored %{public}s: session is still connected', source);
      return;
    }
    AppLog.i(TAG, 'session disconnected (%{public}s)', source);
    this.report($r('app.string.session_status_closed'), true);
    this.disconnectedOpen = true;
  }

  private checkSessionOnline(): void {
    if (this.sessionId.length === 0 || this.closing || this.disconnectedOpen) {
      return;
    }
    if (this.started && !sessionIsConnected(this.sessionId)) {
      this.confirmDisconnected('returned from background');
    }
  }

  aboutToDisappear(): void {
    // The page going away is the end of the session as far as the system is concerned.
    endBackgroundSession();
    this.onPanelVisibilityChange(false);
    this.stopLifecycleWatch();
    this.stopLifecycleWatch = () => {};
    EventBus.getInstance().unsubscribe(EVENT_OWNER);
    if (this.timerId !== -1) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    if (this.settingsTimerId !== -1) {
      clearInterval(this.settingsTimerId);
      this.settingsTimerId = -1;
    }
    this.stopObservingBreakpoint();
    if (this.zoomCommitTimer !== -1) {
      clearTimeout(this.zoomCommitTimer);
      this.zoomCommitTimer = -1;
    }
    if (this.onlineCheckTimer !== -1) {
      clearTimeout(this.onlineCheckTimer);
      this.onlineCheckTimer = -1;
    }
    if (this.rotationFitTimer !== -1) {
      clearTimeout(this.rotationFitTimer);
      this.rotationFitTimer = -1;
    }
    // Give the screen's normal sleep behaviour back, or the device never sleeps again.
    this.holdScreenOn(false);
    // And the system bars, for the same reason: fullscreen is a window property, not a page one.
    // Leaving a session that had it on left every later page without a status bar or a navigation
    // indicator, because nothing ever asked for them back.
    if (this.fullscreen) {
      this.fullscreen = false;
      this.applyFullscreen();
    }
    // Hand the orientation back.
    //
    // The session asks for landscape and nothing ever asked for it back, so leaving a session left
    // the whole application lying on its side -- the device list, the settings, every page. The
    // request is the window's, not this page's, so it has to be given up explicitly.
    this.releaseOrientation();
    // Stop clipboard sync before closing the session: it pushes at whatever sessions exist, so
    // leaving it running would have it keep pushing this device's copies at a peer that is gone.
    ClipboardSync.getInstance().stop();
    // Release in the same order the session was built: stop the picture, then the session, then
    // forget the id so a later connect on the same peer starts clean.
    if (this.sessionId.length > 0) {
      this.closing = true;
      sessionClose(this.sessionId);
      this.sessionId = '';
    }
    // The pointer bitmaps, which are the one thing this page allocates outside ArkUI's own tree.
    //
    // They are kept for the life of the session on purpose -- see applyCursor -- so nothing else
    // releases them; a page that exits leaves a few decoded images behind for as long as the
    // process lives, and connecting again decodes the same shapes over the old ones.
    this.cursorCache.forEach((entry: CursorBitmap) => {
      try {
        entry.bitmap.release();
      } catch (e) {
        debugLog('cursor release failed ' + messageOf(e));
      }
    });
    this.cursorCache.clear();
  }

  /** A fresh session id; see newUuid for why it is not a local random. */
  private newSessionId(): string {
    return newUuid();
  }

  /**
   * Try the same session again.
   *
   * A peer that dropped -- a network change, a machine going to sleep, the peer's own service
   * restarting -- is usually reachable a moment later, and the id, the password and every option
   * are already known here. Closing and reopening the page would lose all of it and put the user
   * back in the address book.
   *
   * Order matters: the core starts a connection once per session id, so it has to be told the id is
   * new before the start, or the start is quietly ignored and this page waits for nothing.
   */
  private reconnect(): void {
    this.disconnectedOpen = false;
    // The close event of the old session is still in the queue. Draining it while firstFrame is
    // still true would call confirmDisconnected() and re-open the disconnect page right after we
    // just cleared it -- the "reconnect still shows disconnected" report. Mark the first frame as
    // gone (and the reconnect as in progress) before the drain; confirmDisconnected ignores
    // anything before firstFrame.
    this.firstFrame = false;
    this.reconnecting = true;
    if (this.onlineCheckTimer !== -1) {
      clearTimeout(this.onlineCheckTimer);
      this.onlineCheckTimer = -1;
    }
    if (this.sessionId.length === 0) {
      this.reconnecting = false;
      return;
    }
    try {
      sessionClose(this.sessionId);
      forgetSession(this.sessionId);
      // The old session's events must not be mistaken for this attempt's.
      this.pollEvents();
    } catch (e) {
      AppLog.w(TAG, 'could not reset the session: %{public}s', messageOf(e));
    }
    this.reconnecting = false;
    this.firstFrame = false;
    this.statusReported = false;
    this.statusIsError = false;
    // Clear any error line the old session left: the page should read as connecting again.
    this.disconnectReason = $r('app.string.session_disconnected_body');
    // The retry is a fresh connection: the old remote position and cursor-known fact belong to it.
    // Leave them stale and the first trackpad slide seeds from the previous session's pointer.
    this.cursorKnown = false;
    this.remoteCursorKnown = false;
    this.cursorShapeSeen = false;
    this.pointerRevision += 1;
    // A new attempt, so the challenge count starts over: leaving it would have the retry's first
    // prompt say "第 3 次尝试" about a connection that has not been tried yet.
    this.promptAttempts = 0;
    // What the previous connection was carried by says nothing about this one -- a retry can come
    // up over the relay when the first went direct. Reported as fact otherwise until the new
    // `connection_ready` replaces it.
    this.connectionKind = '';
    this.isDirect = false;
    this.isSecure = false;
    this.report($r('app.string.session_connecting'), false);
    // A fresh render loop: the old one exited when the session closed.
    // A new render loop: the old one exited when the session closed. The surface is still bound to
    // the session id, which is unchanged, so the picture comes back without touching it.
    //
    // The password travels with the session again, so it is the one whose acceptance has to be
    // recorded -- see beginSession for why that was being lost.
    // The password for this attempt: what the page was handed at open, or the one the user
    // typed in the password prompt (which the parent never saw and this page keeps here).
    const password = this.password.length > 0 ? this.password : this.submittedPassword;
    if (this.submittedPassword.length === 0 && password.length > 0) {
      this.submittedPassword = password;
    }
    sessionAdd(this.sessionId, this.rawTarget(), password, this.passwordIsShared);
    sessionStart(this.sessionId, this.rawTarget());
  }

  /**
   * Register and start the connection.
   *
   * Guarded as a whole: this runs from aboutToAppear, where a throw takes the process down, and
   * the core reports failures as return values rather than exceptions in any case.
   */
  private beginSession(): void {
    if (this.startAttempted) {
      return;
    }
    this.startAttempted = true;
    try {
      // The password handed down from the connect dialog is the one the core is about to use, so it
      // is the one whose acceptance `rememberAcceptedPassword` has to record. It used to be ignored
      // there: only a password typed again on this page counted, and the usual flow never types one
      // here, so a password entered in the dialog was used once and then lost -- which is why the
      // prompt came back on every connection.
      if (this.submittedPassword.length === 0 && this.password.length > 0) {
        this.submittedPassword = this.password;
      }
      const addErr = sessionAdd(this.sessionId, this.rawTarget(), this.password, this.passwordIsShared);
      if (addErr.length > 0) {
        // The bridge's own text goes to the log rather than the control: it names internal
        // identifiers, and the log is where it can actually be read back.
        AppLog.e(TAG, 'could not create the session: %{public}s', addErr);
        this.fail($r('app.string.session_error_create'));
        return;
      }
      const startErr = sessionStart(this.sessionId, this.rawTarget());
      if (startErr.length > 0) {
        AppLog.e(TAG, 'could not start the connection: %{public}s', startErr);
        this.fail($r('app.string.session_error_start'));
        return;
      }
      this.started = true;
      this.report($r('app.string.session_connecting'), false);
      // Clipboard sync follows the session's life: it needs a session to send to, and a sync
      // running without one would silently do nothing.
      //
      // The permission is asked for first, because a granted one is what makes the reads work at
      // all; holding the dialog until the user copies something would put it up at the moment
      // they are least able to deal with it. Refused is not fatal -- sync simply does not send,
      // and the option in the session's own settings still turns it off.
      ClipboardSync.getInstance().start();
      this.requestClipboardPermission();
      AppLog.i(TAG, 'session %{public}s started', this.sessionId);
    } catch (e) {
      AppLog.e(TAG, 'could not begin the session: %{public}s', messageOf(e));
      this.fail($r('app.string.session_error_connect'));
    }
  }

  /**
   * Switch between pointing at a spot and moving a pointer.
   *
   * Local state: it changes what a drag means here, and the peer learns about it only through the
   * events that result. Both the toolbar button and the menu entry come through here so the two
   * cannot drift apart, and so the pointer is put somewhere sensible the moment the mode changes --
   * in mouse mode the pointer is what the user is aiming with, and it has to be on screen.
   */
  /**
   * Start the session with the defaults chosen in the settings tab.
   *
   * Applied through the same two setters the panels use, so a default and a mid-session change
   * cannot diverge -- the default is simply the first value, chosen before the user had the panel in
   * front of them.
   *
   * Read asynchronously and applied on arrival: these are preferences, and holding the first frame
   * until a file read finished would delay the picture for a setting that can be applied live. An
   * empty value means the user never chose one, and the session keeps its built-in default.
   */
  private applySessionDefaults(): void {
    const config = ConfigManager.getInstance();
    Promise.all([
      config.getSessionDefault(DEFAULT_DISPLAY_KEY),
      config.getSessionDefault(DEFAULT_ORIENTATION_KEY)
    ]).then((values: string[]) => {
      const stored = values[0];
      const orientation = values[1];
      const mode = parseInt(stored, 10);
      if (orientation.length > 0) {
        this.landspace = orientation !== 'portrait';
      }
      if (stored.length === 0 || Number.isNaN(mode)) {
        return;
      }
      if (mode !== DISPLAY_FIT && mode !== DISPLAY_FILL && mode !== DISPLAY_ORIGINAL
        && mode !== DISPLAY_CUSTOM) {
        return;
      }
      if (mode === DISPLAY_CUSTOM) {
        // A custom zoom remembered from the wide orientation (e.g. 61%) does not fit a portrait
        // viewport: it made the picture run off both sides after switching to 竖屏, which reads as
        // "竖屏不是全屏". Start portrait sessions fitted instead of inheriting that crop.
        if (orientation === 'portrait') {
          this.chooseDisplayMode(DISPLAY_FIT);
          return;
        }
        // The scale is remembered alongside the custom mode; without it a custom start would
        // mean the built-in 100%.
        config.getSessionDefault(DEFAULT_SCALE_KEY).then((raw: string) => {
          const scale = parseInt(raw, 10);
          if (!Number.isNaN(scale) && scale >= SCALE_MIN && scale <= SCALE_MAX) {
            this.customScale = scale;
            this.zoomLivePercent = scale;
          }
          this.chooseDisplayMode(DISPLAY_CUSTOM);
        }).catch((e: Object) => {
          AppLog.w(TAG, 'could not read the default scale: %{public}s', messageOf(e));
          this.chooseDisplayMode(DISPLAY_CUSTOM);
        });
        return;
      }
      this.chooseDisplayMode(mode);
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default fit: %{public}s', messageOf(e));
    });

    config.getSessionDefault(DEFAULT_POINTER_KEY).then((stored: string) => {
      if (stored.length === 0) {
        return;
      }
      this.applyDefaultPointerMode(stored === 'trackpad');
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default pointer mode: %{public}s', messageOf(e));
    });

    for (const name of DEFAULT_TOGGLE_KEYS) {
      config.getSessionDefault(name).then((stored: string) => {
        if (stored.length === 0) {
          return;
        }
        this.applyDefaultToggle(name, stored === '1');
      }).catch((e: Object) => {
        AppLog.w(TAG, 'could not read a session default: %{public}s', messageOf(e));
      });
    }

    config.getSessionDefault(DEFAULT_QUALITY_KEY).then((stored: string) => {
      if (stored.length === 0) {
        return;
      }
      if (stored === QUALITY_BEST || stored === QUALITY_BALANCED || stored === QUALITY_LOW
        || stored === QUALITY_CUSTOM) {
        this.imageQuality = stored;
        setImageQuality(this.sessionId, stored);
      }
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the quality default: %{public}s', messageOf(e));
    });

    config.getSessionDefault(DEFAULT_RESOLUTION_KEY).then((stored: string) => {
      if (stored.length === 0) {
        return;
      }
      const parts = stored.split('x');
      const width = parseInt(parts[0], 10);
      const height = parseInt(parts[1], 10);
      if (!Number.isNaN(width) && !Number.isNaN(height) && width > 0 && height > 0) {
        changeResolution(this.sessionId, this.currentDisplay, width, height);
      }
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the resolution default: %{public}s', messageOf(e));
    });

    config.getSessionDefault(DEFAULT_CODEC_KEY).then((stored: string) => {
      if (stored.length === 0) {
        return;
      }
      this.codec = stored;
      setCodecPreference(this.sessionId, stored);
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the codec default: %{public}s', messageOf(e));
    });

  }

  /**
   * Apply a stored pointer mode without writing it back.
   *
   * The initial read must not count as a user change, or the stored default would be re-saved
   * every time a session opens and the settings page could never change it.
   */
  private applyDefaultPointerMode(trackpad: boolean): void {
    if (this.trackpad === trackpad) {
      return;
    }
    this.trackpad = trackpad;
    if (trackpad && !this.cursorKnown && this.displayWidth > 0 && this.displayHeight > 0) {
      this.cursorX = Math.floor(this.displayWidth / 2);
      this.cursorY = Math.floor(this.displayHeight / 2);
      this.cursorKnown = true;
      this.cursorFeed.move(this.cursorX, this.cursorY);
    }
    // The stored mode may be restored before the desktop size arrives; adoptCursorAfterSize()
    // places the cursor then, just as setPointerMode() does for a mid-session switch.
    if (trackpad) {
      this.adoptCursorAfterSize();
    }
  }

  /** Apply one stored session toggle to the core and this page's mirror of it. */
  private applyDefaultToggle(name: string, on: boolean): void {
    try {
      if (name === 'reverse-mouse-wheel') {
        if (getReverseMouseWheel(this.sessionId) !== on) {
          setReverseMouseWheel(this.sessionId, on);
        }
        this.reverseWheel = on;
        return;
      }
      if (getToggleOption(this.sessionId, name) !== on) {
        toggleOption(this.sessionId, name);
      }
      if (name === OPTION_SHOW_REMOTE_CURSOR) {
        this.showRemoteCursor = on;
      } else if (name === 'zoom-cursor') {
        this.zoomCursor = on;
      } else if (name === 'swap-left-right-mouse') {
        this.swapMouseButtons = on;
      } else if (name === 'show-quality-monitor') {
        this.showQualityMonitor = on;
      }
    } catch (e) {
      AppLog.w(TAG, 'could not apply session default %{public}s: %{public}s', name, messageOf(e));
    }
  }

  private setPointerMode(mouse: boolean): void {
    if (this.trackpad === mouse) {
      return;
    }
    this.trackpad = mouse;
    // The toolbar's choice is the one the next session starts with. The settings page's default
    // row reads the same key, so the two can never disagree.
    ConfigManager.getInstance().setSessionDefault(DEFAULT_POINTER_KEY,
      mouse ? 'trackpad' : 'touch').catch((e: Object) => {
      AppLog.w(TAG, 'could not save the pointer default: %{public}s', messageOf(e));
    });
    AppLog.i(TAG, 'pointer mode -> %{public}s', mouse ? 'trackpad' : 'touchscreen');
    if (mouse && !this.cursorKnown && this.displayWidth > 0 && this.displayHeight > 0) {
      this.cursorX = Math.floor(this.displayWidth / 2);
      this.cursorY = Math.floor(this.displayHeight / 2);
      this.cursorKnown = true;
      this.cursorFeed.move(this.cursorX, this.cursorY);
    }
    if (mouse) {
      // Switching to trackpad must release any half-finished gesture that held the stream (e.g. a
      // pinch or a swallowed scroll) before the next slide arrives.
      this.newSessionRevision += 1;
    }
    this.showChrome();
  }

  /**
   * Flip one on/off option from the keyboard/mouse panel.
   *
   * Mirrors the options sheet's toggle semantics: the core's toggle always inverts the current
   * value, so it is called only when the switch now shows something else. The local fields keep
   * the panel's switches in step without waiting for the next 200ms poll.
   */
  private setInputOption(name: string, on: boolean): void {
    try {
      if (this.optionState(name) === on) {
        return;
      }
      if (name === 'reverse-mouse-wheel') {
        setReverseMouseWheel(this.sessionId, on);
        this.reverseWheel = on;
        saveSessionToggleDefault(name, on);
        return;
      }
      toggleOption(this.sessionId, name);
      if (name === OPTION_SHOW_REMOTE_CURSOR) {
        this.showRemoteCursor = on;
      } else if (name === 'zoom-cursor') {
        this.zoomCursor = on;
      } else if (name === 'swap-left-right-mouse') {
        this.swapMouseButtons = on;
      }
      saveSessionToggleDefault(name, on);
    } catch (e) {
      AppLog.w(TAG, 'could not change input option %{public}s: %{public}s', name, messageOf(e));
    }
  }

  /**
   * Pick up the peer's desktop size, once, when the peer has announced it.
   *
   * The surface reports it while attaching, which happens as soon as the component loads -- and the
   * peer has not announced anything by then, so that first report is nothing and there is no
   * second one. Every consumer of the size that arrives later therefore saw zero: the pointer
   * overlay never drew, because a desktop of no size has nowhere to put a pointer.
   *
   * Once per display, not once per session. Switching displays switches to a screen that may be a
   * different shape -- 1920x1080 next to a 2560x1440 -- and this page's copy is what the pointer
   * overlay and the fit-scale both measure against. Kept as the size of the wrong display, the
   * overlay drew the pointer outside a desktop that had changed shape under it.
   */
  private refreshDisplaySize(): void {
    // Keyed by which display the size belongs to, not by whether one has been read: switching
    // displays changes the peer's desktop shape, and this page's copy is what the pointer overlay
    // and the fit-scale measure against. Guarding only on "already have a size" meant the second
    // display was always measured as the first.
    if (this.displayWidth > 0 && this.displayHeight > 0
        && this.displaySizeFor === this.currentDisplay) {
      return;
    }
    if (!this.started || this.sessionId.length === 0) {
      return;
    }
    const size = new RemoteInput(this.sessionId).displaySize();
    if (size !== undefined && size.width > 0 && size.height > 0) {
      this.displaySizeFor = this.currentDisplay;
      this.displayWidth = size.width;
      this.displayHeight = size.height;
      this.adoptCursorAfterSize();
    }
  }

  /**
   * Give the cursor feed a position once the desktop size is known.
   *
   * A fresh connection can deliver the cursor bitmap before it delivers the desktop size. At that
   * point applyCursor() cannot place the pointer (there is nowhere to put it), and the NAME_POS
   * service has no snapshot: if the remote mouse is still, no cursor_position event arrives. Then
   * the feed stays unplaced and no cursor is drawn until the "显示远端光标" switch is toggled,
   * which makes the peer send the bitmap again now that the size is known. That was the reconnect
   * report. This runs from both size paths and applies the same centre guess applyCursor() uses.
   *
   * The peer's own position wins when it did arrive before the size; otherwise the middle is the
   * visible starting point. Only in trackpad mode or after a cursor shape has arrived do we mark it
   * known -- that is the same condition under which applyCursor() would have done so.
   */
  private adoptCursorAfterSize(): void {
    if (this.displayWidth <= 0 || this.displayHeight <= 0) {
      return;
    }
    if (this.remoteCursorKnown) {
      // A real position from the peer always wins over a guess.
      this.cursorX = this.lastRemoteCursorX;
      this.cursorY = this.lastRemoteCursorY;
      this.cursorKnown = true;
      this.cursorFeed.move(this.cursorX, this.cursorY);
      return;
    }
    if (this.cursorKnown) {
      return;
    }
    this.cursorX = Math.floor(this.displayWidth / 2);
    this.cursorY = Math.floor(this.displayHeight / 2);
    if (this.trackpad || this.cursorShapeSeen) {
      this.cursorKnown = true;
      this.cursorFeed.move(this.cursorX, this.cursorY);
    }
  }

  private fail(message: ResourceStr): void {
    // Every failure on this page also goes into the diagnostics ring, because a failed session is
    // exactly what a bug report is about and hilog is not something a user can send.
    record('session', 'failed: ' + textOf(message));
    this.report(message, true);
  }

  /**
   * Show the newest thing that happened.
   *
   * A plain assignment. This used to animate the status line's first appearance, but the line now
   * lives in the toolbar, which draws it without a transition of its own -- and this runs from a
   * 200ms poll, where an animation would be restarted five times a second for text that has
   * usually not changed.
   */
  private report(message: ResourceStr, isError: boolean): void {
    this.status = message;
    this.statusIsError = isError;
    this.statusReported = true;
  }

  private rawTarget(): string {
    return this.targetId.replace(/\s+/g, '');
  }

  /**
   * Read a queued core event, or nothing if it is not something to say.
   *
   * The queue carries every event the core pushes, not just the ones meant for the user: measured
   * on device it also carries `update_quality_status`, whose payload is
   * `{"fps":"{}","delay":"98","codec_format":"",...}`. Showing the queue verbatim is what put raw
   * JSON in this line, and marking anything without a `text` field as an error turned a routine
   * quality report into a red failure. Only a message box is a message; the rest is state this
   * page reads for itself.
   *
   * A plain string is passed through, because the core does queue some of those and they are
   * already the text.
   */
  private coreMessage(event: string): CoreMessage | null {
    try {
      const box = JSON.parse(event) as CoreMsgbox;
      if (box !== null && box.name !== undefined) {
        if (box.name !== 'msgbox') {
          return null;
        }
        return {
          // The core sends this wording in English and expects the front end to translate it --
          // that text is the key into its own language tables. Everything it produces goes through
          // the same lookup, which is what the Flutter client does.
          text: translateCore(box.text ?? ''),
          // Kept as well, and for a password challenge it is the useful half: the text is the
          // question ("Do you want to enter again?"), the title is the answer ("Wrong Password").
          title: translateCore(box.title ?? ''),
          rawTitle: box.title ?? '',
          isError: box.type === 'error',
          type: box.type ?? ''
        };
      }
    } catch (e) {
      // Not JSON: fall through and show the event itself.
    }
    return event.length > 0
      ? { text: event, title: '', rawTitle: '', isError: false, type: '' }
      : null;
  }

  /**
   * Whether a core message is the peer asking for a password.
   *
   * The core has several of these -- no password, wrong password, a second factor, an OS account --
   * and they differ only in their type; the text is what the user reads. All of them mean the same
   * thing here: the session is waiting and needs an answer.
   */
  private isPasswordChallenge(type: string): boolean {
    return type === 'input-password'
      || type === 're-input-password'
      || type === 'input-2fa'
      || type === 'terminal-admin-login'
      || type === 'terminal-admin-login-password';
  }

  /** Which channel a challenge is answered on; see PROMPT_PASSWORD. */
  private challengeKind(type: string): string {
    return type === 'input-2fa' ? PROMPT_2FA : PROMPT_PASSWORD;
  }

  /** Whether the prompt is collecting a second factor rather than a password. */
  private promptIsSecondFactor(): boolean {
    return this.promptKind === PROMPT_2FA;
  }

  /**
   * Whether this challenge is the peer saying the last answer was wrong.
   *
   * Decided before translation, on the core's own wording, because that is the only thing that
   * separates the two second-factor challenges: both arrive as `input-2fa`, and the title is
   * either "2FA Required" (the first ask) or "Wrong 2FA Code" (the rejection). The password side
   * needs no such test -- `re-input-password` only ever means "wrong password".
   *
   * The other challenges are the peer asking for the first time, where the title is simply
   * "需要密码" and colouring it as a failure would announce a mistake the user has not made.
   */
  private isRejection(type: string, rawTitle: string): boolean {
    return type === 're-input-password' || rawTitle === 'Wrong 2FA Code';
  }

  /**
   * Store the password that just worked, so the next connection does not ask again.
   *
   * Without this the peer is asked for its password on every single connection: the core remembers
   * one, but this app supplies its own from local storage at connect time, and that copy was never
   * updated -- so a correct password was used once and then replaced by the stale one it was meant
   * to supersede.
   */
  private rememberAcceptedPassword(): void {
    const password = this.submittedPassword;
    if (password.length === 0) {
      return;
    }
    // A one-time password is for one connection by definition; writing it to the store would make
    // the next attempt present a code the peer has already retired.
    if (!this.rememberPassword || this.passwordIsShared) {
      this.submittedPassword = '';
      return;
    }
    const id = this.rawTarget();
    if (id.length === 0) {
      this.submittedPassword = '';
      return;
    }
    // Do not drop the password until the store confirms it: a rejected write (EL2 not ready yet,
    // a transient I/O error) used to be swallowed by the catch below while submittedPassword had
    // already been cleared, so the accepted password was lost and the next connection asked
    // again -- the "sometimes it does not remember the password" report. A failed write is
    // retried on a later frame event, throttled so the 30 fps frame stream does not turn into a
    // storm of store writes.
    const now = Date.now();
    if (now - this.lastPasswordStoreAttemptMs < PASSWORD_STORE_RETRY_MS) {
      return;
    }
    this.lastPasswordStoreAttemptMs = now;
    const pending = password;
    ConfigManager.getInstance().savePeerPassword(id, pending).then(() => {
      if (this.submittedPassword === pending) {
        this.submittedPassword = '';
      }
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not store the peer password: %{public}s', messageOf(e));
      // Keep submittedPassword for a retry after the throttle window.
    });
  }

  /**
   * Ask for a password -- or a second factor -- and send it to the core.
   *
   * A dialog rather than an inline field because this is a modal step in connecting: the session is
   * paused until it is answered, and it can arrive at any point after the connection is made --
   * including long after the user typed their first password, when the peer has rotated its own.
   *
   * The prompt is opened from the poll, so it is guarded: an exception here would kill the poll and
   * with it every later event.
   *
   * The challenge's title is the half worth showing: the text is the question
   * ("Do you want to enter again?"), the title is why ("密码错误"). It used to be dropped, so a
   * rejected password looked exactly like a first ask.
   */
  private openPasswordPrompt(challenge: CoreMessage): void {
    this.promptKind = this.challengeKind(challenge.type);
    // Shown in danger colour only when the peer is rejecting an answer, not when it is asking for
    // one. The first `input-2fa` and the first `input-password` both have a reassuring title.
    this.promptReason = this.isRejection(challenge.type, challenge.rawTitle) ? challenge.title : '';
    this.promptQuestion = challenge.text;
    this.promptAttempts += 1;
    this.passwordInput = '';
    this.passwordNeedsAnswer = false;
    this.promptTrustDevice = false;
    this.promptCanTrustDevice = this.promptKind === PROMPT_2FA
      && sessionGetEnableTrustedDevices(this.sessionId);
    this.passwordPromptOpen = true;
    // The sheet is what actually shows the prompt, and it is driven by `activeSheet`. Setting only
    // the flag above left the challenge invisible: the peer waited for an answer, nothing asked for
    // one, and the session sat there looking connected and doing nothing. Every other sheet is
    // opened the same way.
    this.openSheet('password');
  }

  /**
   * Send the typed answer and close the prompt.
   *
   * Two channels, not one: a password goes through `sessionLogin`, a second factor through
   * `sessionSend2fa`. The peer that asks for a code has already accepted the password, and it
   * checks the code against its own second factor -- sending it as a password fails every time,
   * which is what made a peer with two-step verification unreachable.
   *
   * The password is held until the session confirms it worked, and only then stored. Storing it on
   * submission would remember a wrong one, and this app reads the password from its own store on
   * every connect -- so a password that reached the core but never reached that store is asked for
   * again on the next connection, however many times the user types it.
   *
   * No trim on the answer: a password may legitimately begin or end with a space, and silently
   * editing what the user typed is how a correct password gets rejected. Only the emptiness test
   * ignores surrounding whitespace, so a field of spaces does not submit.
   */
  private submitPassword(): void {
    const answer = this.passwordInput;
    if (answer.trim().length === 0) {
      this.passwordNeedsAnswer = true;
      return;
    }
    this.passwordNeedsAnswer = false;
    if (this.promptKind === PROMPT_2FA) {
      // Not held for storage: a second factor is not a password and remembering it as one would
      // overwrite the real one on the next successful connect.
      this.passwordPromptOpen = false;
      this.closeSheet();
      try {
        sessionSend2fa(this.sessionId, answer, this.promptTrustDevice);
      } catch (e) {
        AppLog.e(TAG, 'could not send the second factor: %{public}s', messageOf(e));
        this.fail($r('app.string.session_error_password'));
      }
      return;
    }
    this.submittedPassword = answer;
    this.passwordPromptOpen = false;
    // The sheet's visibility is its own flag (`sheetOpen`); clearing `passwordPromptOpen` alone used
    // to leave the prompt on screen with the answer already sent, covering the desktop the user had
    // just unlocked.
    this.closeSheet();
    try {
      sessionLogin(this.sessionId, answer, true);
    } catch (e) {
      AppLog.e(TAG, 'could not send the password: %{public}s', messageOf(e));
      this.fail($r('app.string.session_error_password'));
    }
  }

  /**
   * Abandon the challenge.
   *
   * Closing the prompt without answering used to leave the core waiting forever: the session
   * looked connected, nothing moved, and the only way out was the system back gesture. The core has
   * no "cancel the login" call, so the honest answer is to end the session and say so -- a session
   * that cannot proceed is not a session.
   */
  private cancelPrompt(): void {
    this.passwordPromptOpen = false;
    this.closeSheet();
    this.passwordInput = '';
    this.submittedPassword = '';
    // Nothing was ever established: this session exists only as a half-open connection that the
    // core will not complete without a password. Leaving the page up looked like a session that is
    // running -- the old frame still on screen, the bar still live -- and the way out was a second
    // dialog. Leave directly instead.
    if (!this.firstFrame) {
      this.requestClose();
      return;
    }
    // The dialog that asks "reconnect or leave" already exists for a dropped peer; a session
    // stopped at a prompt is the same situation with a different cause, so it gets the same one.
    this.disconnectReason = $r('app.string.session_password_cancelled');
    this.disconnectedOpen = true;
  }

  /**
   * Drain the core's queued events.
   *
   * The frequent half of the poll, and the reason it is split from the other one: the peer's
   * pointer position arrives through this queue, and it used to be drained at the same five-hertz
   * rate as the settings reads. A pointer that only moves five times a second reads as stuck, which
   * is what aiming in mouse mode felt like. Draining one N-API call this often is cheaper than the
   * ten the old combined tick made five times a second.
   *
   * Guarded as a whole: a throw here would abort the tick and leave the rest of the queue for the
   * next one, which is better than dying.
   */
  private pollEvents(): void {
    // The picture is on screen when the renderer says it converted a frame. Until then the surface
    // is a black rectangle that says nothing about whether the connection is still coming or has
    // already failed -- which is what a first connection looked like.
    if (!this.firstFrame && drawnScalePercent() > 0) {
      this.firstFrame = true;
      // A new picture means a new session; discard any half-finished gesture from before it
      // (a pinch eaten by a reconnect, a scroll left locked), so the first slide works without
      // needing a pinch to kick the pointer trace back into life.
      this.newSessionRevision += 1;
      // The peer normally has announced its display size by the time the first frame is drawn;
      // read it now instead of waiting for the next settings poll, so the trackpad path and the
      // pointer overlay have a size to work with on the very first slide.
      this.refreshDisplaySize();
      // The core's own line at this point is "Connected, waiting for image..." -- a placeholder,
      // not news. It stayed on screen for the whole session because the status line was only
      // allowed to speak once (`statusReported`) and that placeholder had already claimed it. The
      // picture arriving is the event that makes it false, so it is replaced here; an error that is
      // already showing is left alone.
      if (!this.statusIsError) {
        this.report($r('app.string.session_status_connected'), false);
      }
      this.askGestureGuide();
    }
    // The queue is drained by the bus, on this page's own 20ms tick; see handleBusEvent.
    try {
      EventBus.getInstance().drainAs(EVENT_OWNER);
    } catch (e) {
      AppLog.w(TAG, 'core events unavailable: %{public}s', messageOf(e));
    }
  }

  /**
   * Take one event from the bus.
   *
   * Everything on this queue is this page's -- the session is the only thing that produces pointer
   * positions and status lines -- so it always returns true. It is a plain handler rather than a
   * filter for that reason: turning the branches below into booleans would be a rewrite for no
   * behaviour.
   */
  private handleBusEvent(event: string): boolean {
    const e = event;
    if (e === 'close') {
      // The peer's end of the connection is gone. Nothing on this page can bring it back by
      // waiting, so it stops pretending: the status line is replaced by a question with an
      // answer attached. A close this page caused itself (`closing`) is not worth asking about.
      this.report($r('app.string.session_status_closed'), true);
      this.confirmDisconnected('close event');
    } else if (e.startsWith('rgba:')) {
      // A frame is on its way into the surface, so the session is up -- which is also the only
      // proof that the last password was accepted, and therefore the moment to remember it.
      //
      // Reported only while nothing has been said yet. Every frame carries one of these, and
      // there are thirty a second: reporting each one re-assigned a fresh string resource and
      // rebuilt the page for a line that had not changed, and it overwrote any real message
      // that arrived in the same drain.
      if (!this.statusReported || this.statusIsError) {
        this.report($r('app.string.session_status_connected'), false);
      }
      record('session', 'picture arrived, session up');
      // Now that there is a picture there is something worth keeping alive: the continuous task
      // is what stops the system freezing this process as soon as the user switches apps.
      beginBackgroundSession(this.getUIContext().getHostContext() as common.UIAbilityContext);
      this.rememberAcceptedPassword();
      // Once, when the session is up: the system rotates on request, and asking every poll
      // would fight a user who turned the device over.
      if (!this.orientationApplied) {
        this.orientationApplied = true;
        this.applyOrientation();
      }
    } else if (this.handleSessionEvent(e)) {
      // Consumed by one of the events that describe the session rather than announce
      // something. They share this queue with the status messages, and one of them reaching
      // the status strip would put a coordinate pair on screen as if it were news.
    } else if (e.length > 0) {
      const message = this.coreMessage(e);
      if (message === null) {
        // Not a message the user should see -- a structured event this page does not handle.
        return true;
      }
      if (this.isPasswordChallenge(message.type)) {
        // A challenge is not a status line: the peer is waiting for a password and the
        // connection does not go further until one arrives. Reporting it and moving on -- which
        // is what this did -- leaves the user looking at a session that has quietly stopped,
        // with the core's own question on screen and no way to answer it. The prompt is opened
        // instead.
        this.openPasswordPrompt(message);
      } else if (message.isError && message.text.includes('Connection')) {
        // A transient "Connection" error text can be emitted while the session is still alive
        // (renegotiation, ICE blip). Only raise the disconnect prompt when the core itself
        // confirms the session is gone; otherwise show the message on the status line.
        this.report(message.text, message.isError);
        this.confirmDisconnected('connection error message');
      } else {
        this.report(message.text, message.isError);
      }
    }
    return true;
  }

  /**
   * Read the core's settings back.
   *
   * The slow half: none of these change without the user or the peer doing something, and each one
   * is a synchronous N-API call. Read every time the sheet opens would miss a change made from the
   * peer's side, so they are read on the slow tick instead.
   */
  private pollSettings(): void {
    try {
      this.refreshDisplaySize();

      // Read every poll rather than only when the sheet opens: the option can also be changed from
      // the peer's side, and a session that has become view-only has to stop sending input.
      this.viewOnly = getToggleOption(this.sessionId, 'view-only');
      // The switch is offered in this session's options, so it has to mean something: it stops
      // this device's copies from being sent to the peer.
      ClipboardSync.getInstance().setLocalPushEnabled(
        !getToggleOption(this.sessionId, 'disable-clipboard'));
      this.zoomCursor = getToggleOption(this.sessionId, 'zoom-cursor');
      this.showRemoteCursor = getToggleOption(this.sessionId, OPTION_SHOW_REMOTE_CURSOR);
      this.reverseWheel = getReverseMouseWheel(this.sessionId);
      this.swapMouseButtons = getToggleOption(this.sessionId, 'swap-left-right-mouse');
      this.showQualityMonitor = getToggleOption(this.sessionId, 'show-quality-monitor');
      // The menu marks the quality in force and is built from this page's state, so the state has
      // to be the core's answer rather than whatever was last chosen here.
      const quality = getImageQuality(this.sessionId);
      if (quality.length > 0) {
        this.imageQuality = quality;
      }
      this.refreshCodecs();
      this.tickChrome();
      this.remoteId = getLastRemoteId();
    } catch (e) {
      AppLog.w(TAG, 'core state unavailable: %{public}s', messageOf(e));
      this.fail($r('app.string.session_error_state'));
    }
  }

  /**
   * Count down to hiding the chrome.
   *
   * An error keeps it up. The strip is the only place a session says what went wrong, and hiding
   * the message that explains a failure would be hiding the failure.
   */
  private tickChrome(): void {
    if (this.statusIsError || this.keyboardOpen) {
      // An error, or a keyboard in use: both mean the user is looking at the chrome, so hiding it
      // would be hiding the thing they are working with.
      this.chromeIdleMs = CHROME_IDLE_MS;
      return;
    }
    if (!this.chromeVisible) {
      return;
    }
    // A bar the user asked for does not time out; one that appeared on its own still does.
    if (this.chromePinned) {
      return;
    }
    this.chromeIdleMs -= SETTINGS_POLL_MS;
    if (this.chromeIdleMs <= 0) {
      this.setChromeVisible(false);
    }
  }

  /**
   * Show or hide the chrome, with the platform's own motion.
   *
   * Friction, and asymmetric: coming up is quick because the user has just touched the screen and
   * is waiting, and going away is slower because it is the interface taking itself out of the way
   * and should not look like it was snatched. Both numbers and the curve are the ones a sibling
   * HarmonyOS client settled on against this same system.
   *
   * animateTo rather than an .animation() attribute: the attribute form animates whatever changed
   * around it, including things that were not meant to move, and the call form says exactly which
   * state change is the animated one.
   */
  private setChromeVisible(visible: boolean): void {
    if (this.chromeVisible === visible) {
      return;
    }
    // Animated rather than assigned: the bar appearing over the desktop was described as a flash.
    // It was left as a plain assignment while the animated form was under suspicion, because it used
    // to be called from the first line of the touch handler, where a throw costs every gesture. It is
    // no longer on that path -- a touch does not raise the bar any more -- so the transition is back.
    animateTo({ duration: visible ? 180 : 260, curve: Curve.FastOutSlowIn }, () => {
      this.chromeVisible = visible;
    });
  }

  /**
   * Handle the peer's own description of itself, if that is what this is.
   *
   * The display list is the part that matters here: without it there is nothing to offer when a
   * peer has more than one monitor, and the original client shows a numbered button per display.
   */
  /**
   * Handle the events that describe the session rather than announce something.
   *
   * Parsed once and dispatched by name. Each of these used to parse the whole string itself and
   * return whether it was the one, so every event was parsed three times to find out which handler
   * wanted it -- and the cursor bitmap is the largest thing on this queue.
   *
   * Returns whether the event was one of them, so the caller knows not to treat it as a message.
   */
  /**
   * How the session is carried, as the status line shows it.
   *
   * Direct or relayed first, because that is the part a user notices; then the transport when the
   * core named one that is worth saying (WebRTC, which is also the only one that can be direct over
   * a public network). Empty until the event arrives, and the toolbar then says nothing.
   */
  /**
   * How the connection is being carried, or empty when that is not known yet.
   *
   * Only `connection_ready` says whether the traffic goes straight to the peer or by way of a
   * relay. Before it arrives the honest answer is nothing, but this used to fall through to
   * "中继" -- so every session claimed to be relayed until the event landed, and one that never
   * connected claimed it for its whole life.
   */
  private connectionKindLabel(): ResourceStr {
    if (this.connectionKind.length === 0) {
      return '';
    }
    if (this.isDirect) {
      return this.isSecure
        ? $r('app.string.connection_direct_secure')
        : $r('app.string.connection_direct');
    }
    return $r('app.string.connection_relayed');
  }

  private handleSessionEvent(event: string): boolean {
    let parsed: SessionEvent;
    try {
      parsed = JSON.parse(event) as SessionEvent;
    } catch (e) {
      // Not JSON, so not one of these: the status events are plain strings.
      return false;
    }
    // JSON.parse succeeds on "null", on numbers and on bare strings, and reading a field off null
    // throws. That throw would leave the poll's loop and abandon every remaining event in the
    // batch -- one malformed line on the queue costing a batch of real ones.
    if (parsed === null || typeof parsed !== 'object') {
      return false;
    }
    switch (parsed.name) {
      case 'peer_info':
        this.applyPeerInfo(parsed);
        return true;
      case 'fingerprint':
        this.fingerprint = parsed.fingerprint ?? '';
        return true;
      case 'connection_ready':
        // The one place the transport says how it was reached. The core sends it once the
        // connection is up, and there is no accessor for it afterwards, so it is kept here.
        this.isDirect = parsed.direct === 'true';
        this.isSecure = parsed.secure === 'true';
        this.connectionKind = parsed.stream_type ?? '';
        return true;
      case 'update_quality_status':
        this.applyQualityStatus(parsed);
        return true;
      case 'cursor_position':
        this.applyCursorPosition(parsed);
        return true;
      case 'cursor_data':
        this.applyCursorData(parsed);
        return true;
      case 'cursor_id':
        this.applyCursorId(parsed);
        return true;
      default:
        return false;
    }
  }

  /**
   * Take what the peer says about itself.
   *
   * The display list is the part that matters: without it there is nothing to offer when a peer has
   * more than one monitor.
   */
  private applyPeerInfo(parsed: SessionEvent): void {
    this.peerPlatform = parsed.platform ?? '';
    const raw = parsed.displays ?? '';
    if (raw.length > 0) {
      try {
        const list = JSON.parse(raw) as PeerDisplay[];
        if (Array.isArray(list)) {
          this.displays = list;
        }
      } catch (e) {
        // A layout that could not be read leaves the previous one; offering a display that does not
        // exist would be worse than offering none.
      }
    }
    const current = Number(parsed.current_display ?? '0');
    if (Number.isFinite(current) && current >= 0) {
      this.currentDisplay = current;
    }
    // The sizes this peer's display can be asked for, largest first -- the order the official
    // client shows them in, and the order that puts the native size at the top of the list.
    const sizes = parsed.resolutions ?? '';
    if (sizes.length > 0) {
      try {
        const list = JSON.parse(sizes) as PeerResolution[];
        if (Array.isArray(list)) {
          const usable = list.filter((r: PeerResolution) =>
            Number.isFinite(r.width) && Number.isFinite(r.height) && r.width > 0 && r.height > 0);
          usable.sort((a: PeerResolution, b: PeerResolution) =>
            b.width !== a.width ? b.width - a.width : b.height - a.height);
          this.resolutions = usable;
        }
      } catch (e) {
        // As above: a list that could not be read leaves the previous one. Offering a size the
        // peer did not name would be a request it cannot honour.
      }
    }
  }

  /**
   * Handle the peer's stream numbers, if that is what this is.
   *
   * The frame rate arrives as a JSON object keyed by display, because a peer with several displays
   * reports each one; this shows the display it is actually drawing.
   */
  private applyQualityStatus(parsed: SessionEvent): void {
    let fps = '';
    const raw = parsed.fps ?? '';
    if (raw.length > 0) {
      try {
        const perDisplay = JSON.parse(raw) as Record<string, number>;
        const mine = perDisplay[this.currentDisplay.toString()];
        if (mine !== undefined) {
          fps = mine.toString();
        }
      } catch (e) {
        // A frame rate that could not be read is left blank rather than shown as a wrong number.
      }
    }
    this.stats = {
      speed: parsed.speed ?? '',
      fps: fps,
      delay: parsed.delay ?? '',
      codec: parsed.codec_format ?? '',
      chroma: parsed.chroma ?? '',
      bitrate: parsed.target_bitrate ?? ''
    };
  }

  /** Where the peer's pointer is, in the peer's own coordinates. */
  /**
   * Type this device's clipboard into the peer.
   *
   * As keystrokes rather than as a clipboard transfer: the peer types what it receives, so it works
   * into whatever has focus there and needs nothing of the peer's clipboard machinery. That is also
   * why the core offers it separately from clipboard sync -- the two are for different situations,
   * and this one is for when the peer will not take a pasted value at all.
   */
  private sendClipboardAsKeystrokes(): void {
    ClipboardBridge.getInstance().getText().then((text: string) => {
      if (text.length === 0) {
        return;
      }
      const input = new RemoteInput(this.sessionId);
      input.text(text);
      this.showChrome();
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the clipboard: %{public}s', messageOf(e));
    });
  }

  private applyCursorPosition(parsed: SessionEvent): void {
    const x = Number(parsed.x ?? '0');
    const y = Number(parsed.y ?? '0');
    if (Number.isFinite(x) && Number.isFinite(y)) {
      // Already in the peer's pixels, which is the space the overlay draws in: the touch paths hand
      // it toRemotePoint's answer and the trackpad accumulates in the same units.
      //
      // Kept even when the display size is not known yet, because it is: the event arrives once, at
      // session start, before the size has been read from the core -- and dropping it there left the
      // pointer at the middle of the screen, which is the guess, for the rest of the session. The
      // position is remembered and applied the moment there is a desktop to draw it on.
      this.lastRemoteCursorX = x;
      this.lastRemoteCursorY = y;
      this.remoteCursorKnown = true;
      // Drawn straight away -- that is what the overlay is for. Only the trackpad trace needs it in
      // the page's own fields, and that trace is corrected now and then rather than on every report:
      // a peer reports a position per pointer move, and each one used to rebuild this page.
      if (this.displayWidth > 0 && this.displayHeight > 0) {
        this.cursorX = x;
        this.cursorY = y;
        this.cursorKnown = true;
        // Two sources want to draw this pointer: the gesture that is driving it, and the peer saying
        // where it ended up. While a gesture is driving it, the gesture wins -- the peer's report is
        // a round trip behind, so drawing both makes the pointer flicker between two places, which
        // is what "there are two cursors" looked like. The report still lands here, as the position
        // the next gesture starts from.
        if (Date.now() - this.lastLocalPointerAtMs >= POINTER_LOCAL_HOLD_MS) {
          this.cursorFeed.move(x, y);
        }
        // The peer has said where its cursor is, which is the one thing that can correct a trace
        // that has been accumulating from a guess. See VideoSurface's pointerRevision.
        const now = Date.now();
        if (this.trackpad && now - this.pointerSeedAtMs >= POINTER_SEED_MS) {
          this.pointerSeedAtMs = now;
          this.pointerRevision += 1;
        }
      }
    }
  }

  /** The peer is switching to a pointer it has already sent, so there is nothing to decode. */
  private applyCursorId(parsed: SessionEvent): void {
    const cached = parsed.id !== undefined ? this.cursorCache.get(parsed.id) : undefined;
    if (cached !== undefined) {
      this.applyCursor(cached);
    }
  }

  /** A pointer bitmap: decoded once per shape, then referred to by id. */
  private applyCursorData(parsed: SessionEvent): void {
    const id = parsed.id ?? '';
    const existing = this.cursorCache.get(id);
    if (existing !== undefined) {
      this.applyCursor(existing);
      return;
    }
    this.decodeCursor(id, parsed);
  }

  /**
   * Turn one cursor bitmap into a PixelMap.
   *
   * The colours arrive as a plain RGBA8888 byte array already decompressed by the core, which is
   * the format a PixelMap takes, so this is a decode by construction rather than by conversion.
   * Nothing is created until the peer actually sends one, which for a desktop session is
   * immediately.
   */
  private decodeCursor(id: string, evt: SessionEvent): void {
    const width = Number(evt.width ?? '0');
    const height = Number(evt.height ?? '0');
    if (width <= 0 || height <= 0 || evt.colors === undefined) {
      return;
    }
    let colors: number[];
    try {
      colors = JSON.parse(evt.colors) as number[];
    } catch (e) {
      AppLog.w(TAG, 'cursor colours were not readable');
      return;
    }
    if (colors.length < width * height * 4) {
      return;
    }
    // Counted while copying: a bitmap whose pixels are all transparent cannot be drawn by anything,
    // and that is worth knowing in the log rather than inferring from an invisible pointer.
    let opaque = 0;
    try {
      const buffer = new ArrayBuffer(width * height * 4);
      const bytes = new Uint8Array(buffer);
      for (let i = 0; i < width * height; i++) {
        const at = i * 4;
        bytes[at] = colors[at];
        bytes[at + 1] = colors[at + 1];
        bytes[at + 2] = colors[at + 2];
        bytes[at + 3] = colors[at + 3];
        if (colors[at + 3] > 0) {
          opaque += 1;
        }
      }
      if (opaque === 0) {
        AppLog.w(TAG, 'cursor %{public}s has no opaque pixels', id);
      }
      // The alpha is stated rather than left to a default: the peer sends straight (not
      // premultiplied) RGBA, and a bitmap read as premultiplied renders as a dark smear.
      const opts: image.InitializationOptions = {
        srcPixelFormat: image.PixelMapFormat.RGBA_8888,
        pixelFormat: image.PixelMapFormat.RGBA_8888,
        alphaType: image.AlphaType.UNPREMUL,
        editable: false,
        size: { width: width, height: height }
      };
      image.createPixelMap(buffer, opts).then((bitmap: image.PixelMap) => {
        const entry: CursorBitmap = {
          bitmap: bitmap,
          hotX: Number(evt.hotx ?? '0'),
          hotY: Number(evt.hoty ?? '0'),
          width: width,
          height: height
        };
        this.cursorCache.set(id, entry);
        this.applyCursor(entry);
        // On the core's log rather than hilog, which is not readable from the build machine. One
        // line per pointer shape, which the peer sends a handful of per session.
        debugLog('cursor ' + id + ' ' + width + 'x' + height + ' opaque ' + opaque);
      }).catch((e: Object) => {
        debugLog('cursor failed ' + id + ' ' + messageOf(e));
      });
    } catch (e) {
      debugLog('cursor unreadable ' + id + ' ' + messageOf(e));
    }
  }

  /**
   * Show one of the peer's pointers.
   *
   * Nothing is released here. This used to release the bitmap it was replacing, on the reasoning
   * that the peer had moved on from it -- but the peer does not move on, it alternates: an arrow
   * over the desktop, a beam over text, and back, for the whole session. The cache still holds
   * every bitmap it has decoded, so releasing one here left the cache pointing at a released
   * bitmap, and the next switch back drew nothing at all. Measured on device: the pointer node was
   * in the layout with the right bounds and the right size, and not one pixel of it was rendered.
   *
   * The cache owns the bitmaps. They are released when it is, which is when the session ends.
   */
  private applyCursor(entry: CursorBitmap): void {
    const shape: CursorShape = {
      bitmap: entry.bitmap,
      hotX: entry.hotX,
      hotY: entry.hotY,
      width: entry.width,
      height: entry.height
    };
    this.cursorShapeSeen = true;
    // Nothing has said where the pointer is yet.
    //
    // The peer only reports a position when its cursor *moves*, and a desktop can sit untouched for
    // a long time -- so a session could hold the bitmap and still have nothing to draw with, which
    // is what "the mouse is gone" looked like on device: the shapes were arriving, the position was
    // not. The middle of the peer's desktop is where the pointer goes until one does; it is a guess,
    // and the first real position replaces it.
    if (!this.cursorKnown && this.displayWidth > 0 && this.displayHeight > 0) {
      this.cursorX = Math.floor(this.displayWidth / 2);
      this.cursorY = Math.floor(this.displayHeight / 2);
      this.cursorKnown = true;
      this.cursorFeed.move(this.cursorX, this.cursorY);
    }
    this.cursorFeed.setShape(shape);
  }

  /** The input channel for this session, or null before it starts. */
  private input(): RemoteInput | null {
    return this.sessionId.length > 0 ? new RemoteInput(this.sessionId) : null;
  }

  /** The modifiers currently held, in the shape the bridge takes. */
  private mods(): Modifiers {
    const m: Modifiers = noModifiers();
    m.ctrl = this.modCtrl;
    m.alt = this.modAlt;
    m.shift = this.modShift;
    m.command = this.modCmd;
    return m;
  }

  /**
   * Send one of the keys a soft keyboard cannot produce.
   *
   * Modifiers are applied and then released: holding Ctrl across an unrelated tap is how a user
   * ends up with a modifier stuck down on the far side, and there is no local indication of it.
   */
  private sendSpecialKey(name: string): void {
    const input = this.input();
    if (input === null) {
      return;
    }
    input.key(name, true, this.mods());
    // The modifier stays latched, as it does for typed characters.
    //
    // It used to clear here and nowhere else, so Ctrl+Tab released Ctrl while Ctrl+`a` did not --
    // the same gesture meaning two different things depending on which control sent the key. A
    // latched modifier is released by tapping it again; see toggleModifier.
    this.showChrome();
  }

  private clearMods(): void {
    this.modCtrl = false;
    this.modAlt = false;
    this.modShift = false;
    this.modCmd = false;
  }

  /**
   * Send what was committed into the field, and only what was committed.
   *
   * The field used to be diffed against its previous value on every change. That is wrong for an
   * input method: while Chinese is being composed the field holds one provisional string after
   * another, so every composing step was sent to the peer as text and every shrink was sent as
   * backspaces -- picking a candidate produced a burst of backspaces on the far side, which is
   * exactly what was reported. `onWillInsert` is documented not to fire for pre-edit or candidate
   * operations, so it carries the committed text and nothing else.
   *
   * Returns whether the text should also stay in the field: it should not when a modifier is
   * latched, because what was sent in that case is a key combination and the letters on screen
   * would describe something else.
   */
  private onCommittedInsert(value: string): boolean {
    const input = this.input();
    if (input === null || value.length === 0) {
      return true;
    }
    if (this.anyModifierOn()) {
      // A latched modifier is a request for a key combination, and text cannot carry one: the core
      // sends plain characters for text and modifier state only for keys. So each character is
      // sent as the key that produces it, with the modifiers attached.
      //
      // The modifier stays latched afterwards. It used to clear after one keystroke, which made a
      // held Ctrl impossible to keep for a sequence -- and the way to release it was to send
      // something, which is not how a modifier behaves anywhere else. Tapping it again releases it;
      // see toggleModifier.
      const mods = this.mods();
      const names = committedKeyNames(value);
      if (names.length === value.length) {
        for (let i = 0; i < names.length; i++) {
          // A shifted character is the same key with Shift held: `!` is Shift+1, not a key of its
          // own. The latch decides Shift for the whole run; a character that needs it forces it on
          // for that character only, so Ctrl+Shift+7 still arrives as Ctrl+Shift+7.
          const modsForChar: Modifiers = needsShift(value.charAt(i))
            ? { ctrl: mods.ctrl, alt: mods.alt, shift: true, command: mods.command }
            : mods;
          input.key(names[i], true, modsForChar);
        }
        this.showChrome();
        return false;
      }
      // Something in there has no key name: Chinese, an emoji, a composed word. Text cannot carry
      // a modifier, so the modifier is released rather than silently ignored.
      //
      // Leaving it latched looked like a stuck key: the user had pressed Ctrl expecting a shortcut,
      // typed a Chinese character, and got the character with Ctrl seemingly still on. Releasing it
      // makes what happened match what the button now shows.
      this.clearMods();
      input.text(value);
      this.showChrome();
      return true;
    }
    input.text(value);
    this.showChrome();
    return true;
  }

  /** Whether any modifier is latched. */
  private anyModifierOn(): boolean {
    return this.modCtrl || this.modAlt || this.modShift || this.modCmd;
  }

  /** Send the backspaces or deletes the user just applied to the field. */
  private onCommittedDelete(info: DeleteValue): void {
    const input = this.input();
    if (input === null) {
      return;
    }
    const name = info.direction === TextDeleteDirection.FORWARD ? 'VK_DELETE' : 'VK_BACK';
    // The callback reports what was removed, not how much: one backspace per code unit removed.
    for (let i = 0; i < info.deleteValue.length; i++) {
      input.key(name, true, noModifiers());
    }
    this.showChrome();
  }

  /**
   * Forward field changes that never produced a committed-insert/-delete event.
   *
   * The committed callbacks (onWillInsert/onWillDelete) are documented not to fire for preview and
   * candidate operations. Voice input (语音输入) is exactly that: the recogniser writes its result
   * into the field as candidate/preview text, so onWillInsert saw nothing and nothing reached the
   * peer -- "语音输入没办法输入，只能打字". This runs from onChange and only acts on a *committed*
   * change (no previewText, i.e. not mid-composition), diffing the field's real value against the
   * last value we synchronised:
   *   - identical  -> onWillInsert already forwarded it; do nothing
   *   - longer     -> send only the newly added part
   *   - shorter    -> send backspaces for the removed suffix (and the new tail if any)
   * A composing state (previewText with a value) is never forwarded: that would send every
   * provisional candidate, the original reason the committed hooks exist.
   */
  private onFieldChanged(value: string, preview: PreviewText | undefined): void {
    // Still composing: previewText carries the provisional text; do not send anything yet, but
    // keep the field's bound value current so a rebuild during the preview does not reset what the
    // user is composing.
    if (preview !== undefined && preview.value && preview.value.length > 0) {
      this.typed = value;
      return;
    }
    // An insertion or deletion that onWillInsert/onWillDelete already forwarded: onChange is its
    // echo. Just move the sync baseline forward; do NOT send again (that would double-type).
    if (this.pendingInsert || this.pendingDelete) {
      this.pendingInsert = false;
      this.pendingDelete = false;
      this.lastSyncedField = value;
      this.typed = value;
      return;
    }

    if (value === this.typed) {
      // typed is the last value the field reported; a no-op change is just the field echoing.
      return;
    }
    const prev = this.lastSyncedField;
    if (value === prev) {
      this.typed = value;
      return;
    }
    const input = this.input();
    if (input === null) {
      this.typed = value;
      return;
    }
    // Common prefix shared by both strings: everything before it is already in sync.
    let common = 0;
    const maxCommon = Math.min(prev.length, value.length);
    while (common < maxCommon && prev.charAt(common) === value.charAt(common)) {
      common++;
    }
    const removed = prev.length - common;
    const added = value.slice(common);
    if (removed > 0) {
      // The suffix of prev is gone: one backspace per code unit removed.
      for (let i = 0; i < removed; i++) {
        input.key('VK_BACK', true, noModifiers());
      }
    }
    if (added.length > 0) {
      input.text(added);
    }
    if (removed > 0 || added.length > 0) {
      this.showChrome();
    }
    this.lastSyncedField = value;
    this.typed = value;
  }

  /** Send one of the common combinations a phone keyboard cannot express. */
  private sendShortcut(item: Shortcut): void {
    if (item.special === 'ctrl-alt-del') {
      // Its own call, and not through the key path: see the note on the entry in SHORTCUTS.
      sendCtrlAltDel(this.sessionId);
      this.showChrome();
      return;
    }
    const input = this.input();
    if (input === null) {
      return;
    }
    input.key(item.key, true, {
      ctrl: item.ctrl, alt: item.alt, shift: item.shift, command: item.command === true
    });
    this.showChrome();
  }

  /** Bring the chrome back and restart its countdown. Called for every touch of the desktop. */
  /**
   * Bring the chrome up, or take it away.
   *
   * What the handle does. Showing it pins it for the usual idle period; hiding it is immediate and
   * clears the countdown so the next poll does not put it straight back.
   */
  private toggleChrome(): void {
    if (this.chromeVisible) {
      this.chromePinned = false;
      this.chromeIdleMs = 0;
      this.setChromeVisible(false);
    } else {
      // Pinned: shown on purpose, and stays until asked again.
      //
      // Measured on the device, the bar came up on a tap and was gone again a second later, well
      // inside the four-second idle -- so the countdown is not what was hiding it, and the user's
      // report of it never coming back was this. A control the user has just asked for should not
      // start a race with a timer it may lose. The auto-hide still applies to a bar that appeared
      // on its own.
      this.chromePinned = true;
      this.chromeIdleMs = CHROME_IDLE_MS;
      this.setChromeVisible(true);
    }
  }

  /**
   * Whether the bar was asked for by hand, and so must not time out.
   *
   * Starts false: a session that opens with the toolbar up must still let it leave once the user
   * starts working on the picture. Before this it was initialised true and nothing ever cleared
   * it except tapping the capsule, so `tickChrome` returned early forever and the toolbar covered
   * the bottom of the desktop for the whole session.
   */
  @Local private chromePinned: boolean = false;

  /**
   * Bring the chrome up, or take it away.
   *
   * What the handle does. Showing it pins it for the usual idle period; hiding it is immediate and
   * clears the countdown so the next poll does not put it straight back.
   */
  /**
   * Where the two floating controls sit, which depends on whether the bar is up.
   *
   * Clear of the bar when it is showing, and tucked into the corner when it is not: pinned at the
   * bar's height they would float in the middle of nothing most of the time, and pinned to the
   * corner they would be underneath the bar the moment it appeared.
   */
  /**
   * Stop this page's UI polling while the app is in the background, and restore it on return.
   *
   * The connection itself is kept by the continuous task (BackgroundSession); what this pauses is
   * only the JS timers that drain events into a screen nobody can see. Pulling the clipboard is
   * part of the same interval-based work, so it stops too. On the way back both are started again
   * and an immediate poll makes the picture catch up without waiting for the next tick.
   */
  private setPageTimersActive(active: boolean): void {
    if (active) {
      if (this.timerId === -1) {
        this.timerId = setInterval(() => {
          this.pollEvents();
        }, EVENT_POLL_MS);
      }
      if (this.settingsTimerId === -1) {
        this.settingsTimerId = setInterval(() => {
          this.pollSettings();
        }, SETTINGS_POLL_MS);
      }
      if (this.started && !ClipboardSync.getInstance().isRunning()) {
        ClipboardSync.getInstance().start();
      }
      this.pollEvents();
      // Check whether the session is still connected after returning from background, in case
      // it was closed while the app was backgrounded and the close event was missed.
      this.checkSessionOnline();
    } else {
      if (this.timerId !== -1) {
        clearInterval(this.timerId);
        this.timerId = -1;
      }
      if (this.settingsTimerId !== -1) {
        clearInterval(this.settingsTimerId);
        this.settingsTimerId = -1;
      }
      ClipboardSync.getInstance().stop();
      // If the user leaves before the first frame, the rgba handler that normally asks for the
      // continuous task has not run yet. Ask now: with the poll paused it would not ask while the
      // app is hidden, and the system would be free to freeze a connection still being set up.
      if (this.started) {
        beginBackgroundSession(this.getUIContext().getHostContext() as common.UIAbilityContext);
      }
    }
  }

  /**
   * How far the page's own controls start below the top edge, in vp.
   *
   * Not conditioned on `fullscreen`: that flag is about which bars the system draws, while the
   * question here is where the system's own UI sits over this page. The window is laid out full
   * screen from the start (EntryAbility.setWindowLayoutFullScreen), so the framework does not
   * inset anything either way, and a session that had not been made fullscreen yet still had its
   * toolbar under the status bar. When the bars are hidden the published inset is 0 and this is
   * just the padding.
   */
  private topInset(): number {
    if (this.insets.statusBarPx <= 0) {
      return 8;
    }
    return this.getUIContext().px2vp(this.insets.statusBarPx) + 8;
  }

  /** How far the page's own controls stop above the bottom edge, in vp. See topInset. */
  private bottomInset(): number {
    const navVp = this.insets.navIndicatorPx > 0
      ? this.getUIContext().px2vp(this.insets.navIndicatorPx) : 0;
    return navVp + this.keyboardOverlapVp();
  }


  /**
   * A pinch, already clamped by the surface that read it.
   *
   * The renderer is not touched from here. The surface stretches the picture it already has while
   * the fingers are down (see VideoSurface's zoomPreview) and the scale is written down once, when
   * the gesture ends. Asking the renderer for a conversion per event -- a whole frame on the CPU --
   * is what made a pinch lag; writing this page's state per event rebuilt the page, which is what
   * made it feel like it was jumping.
   */
  private applyZoom(percent: number): void {
    if (percent <= 0 || this.sessionId.length === 0) {
      return;
    }
    this.zoomLivePercent = percent;
    // Handed to the renderer straight away. It converts the picture it already holds at the new
    // scale, so the cost of a pinch is one blit on the render thread -- no round trip to the peer,
    // nothing drawn twice, and nothing for this page to rebuild.
    this.pushDisplayScale(percent);
    this.armZoomCommit();
  }

  /**
   * Finish the pinch shortly after the last report.
   *
   * `onActionEnd` is the normal way in, but a gesture that is taken away -- by the system, or by
   * another recogniser -- never reports an end, and the zoom would stay a stretched preview: the
   * picture would keep the size the fingers left it at while the page went on mapping touches at the
   * old scale. Which is one way "the pointer is in the wrong place" happens. This arms a commit for
   * the gesture that has stopped reporting, and `onActionEnd` fires it sooner.
   */
  private armZoomCommit(): void {
    if (this.zoomCommitTimer !== -1) {
      clearTimeout(this.zoomCommitTimer);
    }
    this.zoomCommitTimer = setTimeout(() => {
      this.zoomCommitTimer = -1;
      this.commitZoom();
    }, ZOOM_COMMIT_MS);
  }

  /**
   * Write the scale the pinch ended on into the page's state.
   *
   * Once per gesture, and only if it changed: this is what the touch mapping, the pointer overlay
   * and the display panel read, and none of them can see the renderer's copy.
   */
  private commitZoom(): void {
    if (this.zoomCommitTimer !== -1) {
      clearTimeout(this.zoomCommitTimer);
      this.zoomCommitTimer = -1;
    }
    const percent = this.zoomLivePercent;
    if (percent <= 0) {
      return;
    }
    // Written once, and only if it actually changed. The surface drops its stretched preview on
    // this same state change, so what is left on screen is the crisp render at the scale the
    // fingers left rather than a stretched copy of the previous one.
    const changed = percent !== this.customScale || this.displayMode !== DISPLAY_CUSTOM;
    if (!changed) {
      return;
    }
    this.customScale = percent;
    this.displayMode = DISPLAY_CUSTOM;
    this.pushDisplayScale(percent);
    const config = ConfigManager.getInstance();
    config.setSessionDefault(DEFAULT_DISPLAY_KEY, DISPLAY_CUSTOM.toString()).catch((e: Object) => {
      AppLog.w(TAG, 'could not save the display default: %{public}s', messageOf(e));
    });
    config.setSessionDefault(DEFAULT_SCALE_KEY, percent.toString()).catch((e: Object) => {
      AppLog.w(TAG, 'could not save the scale default: %{public}s', messageOf(e));
    });
  }

  /**
   * Say that the pinch has reached the smallest useful size, and take the note back shortly after.
   *
   * A gesture that silently stops moving looks like a gesture that is broken. The reason it stops --
   * the desktop already fills the screen -- is not something the picture itself can show, so it is
   * said in words, once per gesture.
   */
  /**
   * Leave the session for good, without asking again.
   *
   * The confirmation belongs on the power button, where a mis-tap is one control away. This is the
   * path taken after the user has already been told the connection is gone and chosen to leave.
   */
  private requestClose(): void {
    this.onDisconnect();
  }

  /**
   * Show the gesture guide the first time a picture actually appears.
   *
   * The gestures this app uses are not discoverable: there is no button for "hold to right click",
   * and a phone user who has not been told will not guess it. Shown over the first live picture
   * rather than before connecting, so it can be tried immediately. Once per install.
   */
  private askGestureGuide(): void {
    if (this.gestureGuideAsked) {
      return;
    }
    this.gestureGuideAsked = true;
    ConfigManager.getInstance().gestureGuideShown().then((shown: boolean) => {
      this.gestureGuide = !shown;
    }).catch(() => {
      // No storage, no guide: showing it every time would be worse than never.
    });
  }

  /** Put the guide away, and remember that it has been seen. */
  private dismissGestureGuide(): void {
    this.gestureGuide = false;
    ConfigManager.getInstance().markGestureGuideShown().catch(() => {
    });
  }

  private showZoomLimit(): void {
    this.zoomHint = true;
    if (this.zoomHintTimer !== -1) {
      clearTimeout(this.zoomHintTimer);
    }
    this.zoomHintTimer = setTimeout(() => {
      this.zoomHintTimer = -1;
      this.zoomHint = false;
    }, ZOOM_HINT_MS);
  }

  /**
   * Hand the renderer a scale, put it in the custom mode the first time, and ask for a frame.
   *
   * The scale is applied by the renderer when it next converts a picture, and a desktop that is
   * sitting still sends none -- so without the refresh the new scale would not be drawn until
   * something on the far screen changed, which reads as a pinch that does nothing and then jumps
   * much later. Asking the peer for a frame is what makes the new size appear at once, and it is
   * what the official client does for the same reason.
   */
  private pushDisplayScale(percent: number): void {
    this.resetPan();
    if (this.pushedDisplayMode !== DISPLAY_CUSTOM) {
      this.pushedDisplayMode = DISPLAY_CUSTOM;
      setDisplayMode(DISPLAY_CUSTOM);
    }
    setDisplayScale(percent);
  }

  /**
   * The user is operating the picture instead of the chrome.
   *
   * The toolbar covers part of what they are aiming at, so it leaves at once (same motion as the
   * idle timeout) and stays away until the capsule or bar asks for it again. The idle countdown
   * alone never fired while the session was busy: `showChrome` reset it on every key press, and
   * `chromePinned` was on from the start. Exceptions: an error message, an open keyboard, or a
   * bar the user pinned -- all chrome the user is reading or typing into.
   */
  private onDesktopTouched(): void {
    if (!this.chromeVisible || this.statusIsError || this.keyboardOpen) {
      return;
    }
    if (this.activeSheet !== 'none' || this.sheetOpen || this.widePanelOpen) {
      return;
    }
    // A bar the user pulled up is still just a bar over the desktop: once they go back to using
    // the picture it should get out of the way, even though the idle timer alone would keep it.
    this.chromePinned = false;
    this.chromeIdleMs = 0;
    this.setChromeVisible(false);
  }

  private showChrome(): void {
    this.chromeIdleMs = CHROME_IDLE_MS;
    this.setChromeVisible(true);
  }

  /**
   * The smallest scale the picture may be left at: the fit-to-screen one, in percent.
   *
   * Pixels on both sides, because this number is handed to the renderer and the renderer reads a
   * percentage of the picture's own pixels. Measured in vp -- which is what the touch mapping works
   * in -- fit came out about a third of the right value on this tablet, so the slider and a pinch
   * could both shrink the desktop to a stamp in the middle of the screen. Recomputed rather than
   * remembered, so it follows a rotation and a display switch.
   */
  private fitScalePercent(): number {
    const display: DisplaySize = { width: this.displayWidth, height: this.displayHeight };
    const ctx = this.getUIContext();
    const w = ctx.vp2px(this.surfaceW);
    const h = ctx.vp2px(this.surfaceH);
    if (display.width > 0 && display.height > 0 && w > 0 && h > 0) {
      const scale = desktopScale(w, h, display, DISPLAY_FIT, this.customScale);
      if (scale > 0) {
        return Math.max(Math.round(scale * 100), SCALE_MIN);
      }
    }
    return SCALE_MIN;
  }

  /** Centre the picture again and tell the renderer. */
  private resetPan(): void {
    if (this.panX === 0 && this.panY === 0) {
      return;
    }
    this.panX = 0;
    this.panY = 0;
    setDisplayPan(0, 0);
  }

  /**
   * Pan a zoomed desktop when the trackpad pointer reaches a viewport edge.
   *
   * Only custom zoom can be larger than the screen. The pointer is in desktop pixels; this maps
   * its position through the same rectangle the renderer uses and, once it is inside the edge
   * band, shifts the window by up to a fixed step. The pointer stays at its desktop coordinate --
   * only the window moves -- so continued finger movement walks the view along.
   */
  private onTrackpadPointer(x: number, y: number): void {
    if (this.displayMode !== DISPLAY_CUSTOM || this.displayWidth <= 0 || this.displayHeight <= 0
      || this.surfaceW <= 0 || this.surfaceH <= 0) {
      return;
    }
    const pxToVp = this.getUIContext().px2vp(1);
    const display: DisplaySize = { width: this.displayWidth, height: this.displayHeight };
    const rect = desktopRect(this.surfaceW, this.surfaceH, display, this.displayMode,
      this.customScale, pxToVp, this.panX, this.panY);
    if (rect.w <= 0 || rect.h <= 0) {
      return;
    }
    const sx = rect.x + x / this.displayWidth * rect.w;
    const sy = rect.y + y / this.displayHeight * rect.h;
    // A band relative to the viewport, so it works on a phone and a tablet alike.
    const bandX = Math.max(this.surfaceW * PAN_EDGE_BAND, PAN_EDGE_MIN_VP);
    const bandY = Math.max(this.surfaceH * PAN_EDGE_BAND, PAN_EDGE_MIN_VP);
    let dx = 0;
    let dy = 0;
    // A positive pan moves the picture right/down, showing more of its left/top (see
    // ViewRect::new_with_pan in blit.rs: src_x decreases). So a pointer at the left edge needs a
    // positive pan to bring the hidden left part in, and one at the right edge a negative pan.
    if (sx < bandX) {
      dx = PAN_STEP_VP * (1 - Math.max(sx, 0) / bandX);
    } else if (sx > this.surfaceW - bandX) {
      dx = -PAN_STEP_VP * (1 - Math.max(this.surfaceW - sx, 0) / bandX);
    }
    if (sy < bandY) {
      dy = PAN_STEP_VP * (1 - Math.max(sy, 0) / bandY);
    } else if (sy > this.surfaceH - bandY) {
      dy = -PAN_STEP_VP * (1 - Math.max(this.surfaceH - sy, 0) / bandY);
    }
    // An axis whose picture already fits has nowhere to pan; leaving dx/dy there would move the
    // pointer overlay away from a picture the renderer keeps centred.
    if (rect.w <= this.surfaceW) {
      dx = 0;
    }
    if (rect.h <= this.surfaceH) {
      dy = 0;
    }
    if (dx === 0 && dy === 0) {
      return;
    }
    // The window may move by the part of the desktop outside the viewport on each side.
    let minX = 0;
    let maxX = 0;
    let minY = 0;
    let maxY = 0;
    if (rect.w > this.surfaceW) {
      const halfX = (this.surfaceW - rect.w) / 2;
      minX = (this.surfaceW - rect.w) - halfX;
      maxX = -halfX;
    }
    if (rect.h > this.surfaceH) {
      const halfY = (this.surfaceH - rect.h) / 2;
      minY = (this.surfaceH - rect.h) - halfY;
      maxY = -halfY;
    }
    const nx = Math.min(Math.max(this.panX + dx, Math.min(minX, maxX)), Math.max(minX, maxX));
    const ny = Math.min(Math.max(this.panY + dy, Math.min(minY, maxY)), Math.max(minY, maxY));
    if (Math.abs(nx - this.panX) < PAN_EPSILON_VP && Math.abs(ny - this.panY) < PAN_EPSILON_VP) {
      return;
    }
    this.panX = nx;
    this.panY = ny;
    // The renderer works in surface pixels; the state is in vp.
    setDisplayPan(this.getUIContext().vp2px(nx), this.getUIContext().vp2px(ny));
  }

  /**
   * Whether the status line has something to say.
   *
   * The line is news, not decoration: it carries "connecting…", a failure, or the core's message
   * while the session is being set up. Once the picture is on screen and nothing is wrong, the
   * picture and the lit bar entry say it better, and a permanent line over the bottom of the
   * desktop is what the user saw for a whole session ("已连接，等待画面传输…").
   */
  private showStatusChip(): boolean {
    return !this.firstFrame || this.statusIsError;
  }

  /** The peer, its state and, once connected, how it is being carried. */
  @Builder
  private buildStatusChip() {
    Row({ space: $r('app.float.space_tight') }) {
      Circle()
        .width($r('app.float.status_dot'))
        .height($r('app.float.status_dot'))
        .fill(this.firstFrame ? $r('app.color.status_online') : $r('app.color.status_offline'))
        .accessibilityLevel('no')
      Text(this.remoteId.length > 0 ? this.remoteId : this.targetId)
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_title'))
        .maxLines(1)
      Text('·')
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_hint'))
      Text(this.status)
        .fontSize($r('app.float.font_caption'))
        .fontColor(this.statusIsError ? $r('app.color.danger') : $r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .flexShrink(1)
      if (this.firstFrame && this.connectionKindIsSet()) {
        Text(this.connectionKindLabel())
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_hint'))
          .maxLines(1)
          .flexShrink(0)
      }
    }
    .constraintSize({ maxWidth: '100%' })
    .padding({
      left: $r('app.float.space_md'), right: $r('app.float.space_md'),
      top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs')
    })
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_pill'))
    .visualEffect(SessionEffects.panelEdge())
    .accessibilityGroup(true)
  }

  private connectionKindIsSet(): boolean {
    // `connectionKind` is the raw state; the label version is a ResourceStr and has no length.
    return this.connectionKind.length > 0;
  }

  /** Which bar entry is lit: the open panel, or the keyboard. */
  private barIndex(): number {
    if (this.keyboardOpen) {
      return BAR_KEYBOARD;
    }
    if (this.activeSheet === 'ops' || this.activeSheet === 'note'
        || this.activeSheet === 'options' || this.activeSheet === 'keys') {
      return BAR_OPS;
    }
    if (this.activeSheet === 'input') {
      return BAR_INPUT;
    }
    if (this.activeSheet === 'interact') {
      return BAR_INTERACT;
    }
    if (this.activeSheet === 'screen' || this.activeSheet === 'quality'
        || this.activeSheet === 'resolution' || this.activeSheet === 'scale') {
      return BAR_SCREEN;
    }
    return -1;
  }

  /** A bar entry was pressed. */
  private onBarItem(key: string): void {
    // The bar is in use: keep it for the idle period so it does not vanish mid-tap.
    this.showChrome();
    if (key === 'keyboard') {
      this.toggleKeyboard();
      return;
    }
    // Tapping the lit entry again puts its panel away, which is what a toolbar entry does
    // everywhere else on this system.
    if (this.activeSheet === key) {
      this.closeSheet();
      return;
    }
    this.openSheet(key);
  }

  /** Leave the session, after asking. */
  private confirmDisconnect(): void {
    AlertDialog.show({
      title: $r('app.string.session_disconnect'),
      message: $r('app.string.session_disconnect_confirm'),
      primaryButton: {
        value: $r('app.string.common_cancel'),
        action: () => {}
      },
      secondaryButton: {
        value: $r('app.string.common_confirm'),
        action: () => {
          this.onDisconnect();
        }
      },
      cancel: () => {}
    });
  }

  /**
   * 结束远控, in the corner of the session.
   *
   * Leaving is the one control a user must never have to hunt for: it sits in the corner and does not
   * fade with the bar.
   *
   * Positioned by alignment rather than by an absolute offset. The offset was computed from
   * `surfaceW`, the size the video surface last reported; while a rotation settles that size is one
   * frame behind the window, and the button was laid out at an x that no longer existed -- past the
   * right edge, clipped, which is exactly the "sticking out of the frame" the user saw. A
   * full-size, hit-transparent overlay with the button in its end slot cannot leave the window,
   * whatever the window's size is at that moment.
   */
  @Builder
  private buildEndControl() {
    Row() {
      // Round, not a pill. A wide bar in this corner stretched across the picture and read as a
      // banner permanently announcing that one could leave; a circle is a button, and the label says
      // what it does in one word.
      Button({ type: ButtonType.Circle, stateEffect: true }) {
        Text($r('app.string.session_end_control'))
          .fontSize($r('app.float.font_caption'))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.on_brand'))
          .maxLines(1)
      }
      .width(END_CONTROL_VP)
      .height(END_CONTROL_VP)
      .backgroundColor($r('app.color.danger'))
      .onClick(() => {
        this.confirmDisconnect();
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .alignItems(VerticalAlign.Top)
    .padding({ right: 8, top: this.topInset() })
    // Touches outside the button go through to the picture, as they did when only the button was
    // in the stack. Without this the overlay would swallow every gesture in the session.
    .hitTestBehavior(HitTestMode.Transparent)
  }

  /**
   * The floating capsule at the right edge.
   *
   * Two halves in one capsule: the left one shows or hides the bar, the right one opens or closes
   * the on-screen keyboard. Those are the two things a session does constantly, and both have to be
   * reachable without the bar -- which is what the previous narrow tab could not do, because it only
   * had room for one of them.
   *
   * Glass rather than a solid surface, the same material as the bar: it floats over a desktop that
   * is changing constantly and should read as laid on top of it.
   */
  @Builder
  private buildHandle() {
    Row() {
      Row() {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
            SymbolGlyph(this.chromeVisible
              ? $r('sys.symbol.chevron_right')
              : $r('sys.symbol.chevron_left'))
              .fontSize($r('app.float.font_body'))
              .fontColor([$r('app.color.text_secondary')])
          }
          .width(HANDLE_BUTTON_VP)
          .height(HANDLE_BUTTON_VP)
          .backgroundColor(Color.Transparent)
          .accessibilityText($r('app.string.session_toggle_bar'))
          .onClick(() => {
            this.toggleChrome();
          })

        Button({ type: ButtonType.Normal, stateEffect: true }) {
            SymbolGlyph($r('sys.symbol.keyboard'))
              .fontSize($r('app.float.font_body'))
              .fontColor([this.keyboardOpen
                ? $r('app.color.brand') : $r('app.color.text_secondary')])
          }
          .width(HANDLE_BUTTON_VP)
          .height(HANDLE_BUTTON_VP)
          .backgroundColor(Color.Transparent)
          .accessibilityText(this.keyboardOpen
            ? $r('app.string.session_keyboard_hide')
            : $r('app.string.session_keyboard_show'))
          // A long press is the door to everything a soft keyboard cannot send.
          //
          // These keys had a row of their own above the system keyboard, then a chip beside it; both
          // cost picture for as long as the keyboard was up. A long press costs nothing until it is
          // used, and the button it is on is the one a user already reaches for while typing.
          .gesture(
            LongPressGesture({ repeat: false })
              .onAction(() => {
                this.longPressedKeyboard = true;
                this.openSheet('keys');
              })
          )
          .onClick(() => {
            // A long press also ends in a release, and ArkUI delivers that as a click. Without this
            // guard the sheet would open and the keyboard would close behind it -- two actions from
            // one gesture.
            if (this.longPressedKeyboard) {
              this.longPressedKeyboard = false;
              return;
            }
            this.toggleKeyboard();
          })
      }
      // The capsule itself: one rounded surface around the two halves, the same glass as the bar.
      // Sized by its two buttons -- no width, so it hugs them instead of stretching across.
      .height(HANDLE_BUTTON_VP)
      .borderRadius(HANDLE_BUTTON_VP / 2)
      .backgroundColor($r('app.color.surface_glass'))
      .backgroundBlurStyle(BlurStyle.COMPONENT_THIN)
      .opacity(0.9)
      .clip(true)
    }
    // Alignment rather than an offset from the measured surface: see buildEndControl. A control
    // whose x is computed from a stale width ends up past the edge, and this one is the only way
    // back to the bar.
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    // Level with the bar, not floating at the middle of the edge.
    //
    // The bar sits at the bottom (its own 16vp margin plus the gesture inset) and is 56vp tall; this
    // capsule is 44vp, so its centre lines up with the bar's when its bottom is that far up plus half
    // the difference. Both are then one row of chrome along the bottom instead of one control in the
    // middle of the edge and another at the foot of it.
    .alignItems(VerticalAlign.Bottom)
    .padding({
      right: $r('app.float.space_sm'),
      bottom: this.bottomInset() + BAR_LEVEL_OFFSET_VP
    })
    .hitTestBehavior(HitTestMode.Transparent)
    // Over the bar, which is the last child of the stack and reaches this corner.
    .zIndex(2)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // The surface fills the page; the action bar floats over it.
      VideoSurface({
        sessionId: this.started ? this.sessionId : '',
        // Only the starting value: the render loop reads the display from the core every frame, so
        // that a switch takes effect without the surface being rebuilt.
        display: this.currentDisplay,
        onError: (message: string) => {
          this.fail(message);
        },
        // Touching the picture does not raise the bar. It used to, and the bar then covered the
        // bottom of the desktop on every touch -- the same complaint the bar exists to avoid. The
        // handle in the corner is how it comes back.
        // The pointer is moved through the feed rather than through state: this fires on every touch
        // event, and a state write here rebuilt the whole page -- surface, bar, sheets -- for each
        // one. That rebuild, not the input path, is what made a drag feel heavy.
        onPointerMoved: (x: number, y: number) => {
          // The pointer the gesture itself is driving: it moves under the finger, immediately.
          this.lastLocalPointerAtMs = Date.now();
          this.cursorFeed.move(x, y);
          // A trackpad pointer at the edge of a zoomed desktop walks the view along.
          if (this.trackpad) {
            this.onTrackpadPointer(x, y);
          }
        },
        // A touch anywhere on the picture is using it, not asking for the toolbar: let the bar go.
        onTouchStarted: () => {
          this.onDesktopTouched();
        },
        pointerX: this.cursorX,
        pointerY: this.cursorY,
        pointerRevision: this.pointerRevision,
        newSessionRevision: this.newSessionRevision,
        // The fact, not the placeholder: this one decides where a trace may start.
        pointerKnown: this.cursorKnown,
        // The page's size, which is the same rectangle as the surface's and the one that keeps up
        // with a rotation.
        areaWidth: this.surfaceW,
        areaHeight: this.surfaceH,
        inputAllowed: !this.viewOnly,
        trackpad: this.trackpad,
        // How the picture is fitted, so the touch mapping undoes exactly that fit rather than
        // assuming the default one.
        displayMode: this.displayMode,
        displayScale: this.customScale,
        panX: this.panX,
        panY: this.panY,
        onAreaSize: (width: number, height: number) => {
          this.surfaceW = width;
          this.surfaceH = height;
        },
        // The page's last known peer display size; the surface uses it as a fallback for the very
        // first slide, which can land before the peer has announced its size.
        fallbackDisplayWidth: this.displayWidth,
        fallbackDisplayHeight: this.displayHeight,
        // The scale the pinch starts from and the floor it may not cross are measured by the
        // surface itself, at the moment the gesture starts. Passed from here they were a rebuild
        // behind, and a floor that is one rebuild behind is a floor that is not there.
        onZoomStart: () => {
        },
        onZoom: (percent: number) => {
          this.applyZoom(percent);
        },
        onZoomEnd: () => {
          this.commitZoom();
        },
        onZoomLimit: () => {
          this.showZoomLimit();
        },
        onThreeFingerTap: () => {
          this.toggleKeyboard();
        },
        onDisplaySize: (width: number, height: number) => {
          this.displayWidth = width;
          this.displayHeight = height;
          this.adoptCursorAfterSize();
        }
      })
        .width('100%')
        .height('100%')
        // The surface is one thing to a screen reader, not an empty box with gestures inside it.
        .accessibilityText($r('app.string.a11y_session_surface'))
        .accessibilityGroup(true)

      // Until a picture reaches the surface it is a black rectangle, which says nothing about
      // whether the connection is still coming or has already failed. This says which — and it is
      // opaque, which is the other half of the job: the surface still holds the last frame of the
      // session before it, so a transparent "connecting" view showed the previous desktop behind the
      // spinner, and a retry after a wrong password looked like a connection that was already up.
      if (!this.firstFrame) {
        Column({ space: $r('app.float.space_lg') }) {
          LoadingProgress()
            .width($r('app.float.field_height'))
            .height($r('app.float.field_height'))
            .color($r('app.color.on_brand'))
          Text(this.status)
            .fontSize($r('app.float.font_body'))
            .fontColor(this.statusIsError ? $r('app.color.danger') : $r('app.color.on_brand'))
            .textAlign(TextAlign.Center)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.Center)
        .width('100%')
        .height('100%')
        // The page's own picture colour, not transparent: this view is the picture until the first
        // frame arrives, and nothing from the surface before it may show through.
        .backgroundColor($r('app.color.bg_video'))
        // Nothing below is live while there is no picture, so taps are stopped here rather than
        // handed to a surface that has no session on it.
        .hitTestBehavior(HitTestMode.Block)
        .accessibilityGroup(true)
      }

      if (this.showQualityMonitor && this.started) {
        Column() {
          this.buildQualityMonitor()
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Start)
        .hitTestBehavior(HitTestMode.None)
      }

      // The peer's pointer, over the picture and under the chrome.
      //
      // It must not take the touches meant for the desktop underneath. HitTestMode.None does not
      // do that -- measured on device: with the overlay in place the surface's touch handler was
      // never entered at all, and with it removed every tap arrived. Transparent is the mode that
      // lets the sibling below respond as well, which is what a decoration wants.
      //
      // The position and the shape are pushed through `cursorFeed` rather than passed as props: both
      // change on events far more often than the geometry does, and props would rebuild this page
      // for each one.
      RemoteCursor({
        feed: this.cursorFeed,
        displayWidth: this.displayWidth,
        displayHeight: this.displayHeight,
        areaWidth: this.surfaceW,
        areaHeight: this.surfaceH,
        // The pointer is drawn at the picture's scale, so it follows the same fit.
        displayMode: this.displayMode,
        displayScale: this.customScale,
        panX: this.panX,
        panY: this.panY,
        zoom: this.zoomCursor,
        // The session's show-remote-cursor switch, in trackpad mode only: when the peer sends its
        // pointer separately, draw it here. In touchscreen mode the finger is the pointer, so a
        // second pointer under it is only in the way -- the switch is kept, but the overlay is not.
        // (It used to be hard-wired false, which made the switch do nothing in either mode.)
        visible: this.showRemoteCursor && this.trackpad
      })
        .width('100%')
        .height('100%')
        .height('100%')
        // Disabled as well as non-hit-testable. Measured on device: with a full-size sibling above
        // the surface, the surface's touch handler is never entered -- whatever hit test mode that
        // sibling carries. A disabled node is not a candidate at all.
        .enabled(false)

      // Disconnected state: a full-screen error page that takes over the whole session area,
      // with its own solid background and centered content. It sits above the picture and is
      // NOT part of the bottom-aligned chrome stack (that was the bug: a bare Column inside a
      // bottom-aligned Stack only got its content height, so it sat at the bottom under the
      // toolbar).
      if (this.disconnectedOpen) {
        Column({ space: $r('app.float.space_lg') }) {
          // Flexible top spacer
          Column()
            .width('100%')
            .layoutWeight(1)

          // Centered error message block
          Column({ space: $r('app.float.space_md') }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(64)
              .fontColor([$r('app.color.danger')])
            Text($r('app.string.session_disconnected_title'))
              .fontSize($r('app.float.font_title'))
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_title'))
            Text(this.disconnectReason)
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.text_body'))
              .lineHeight(22)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
          .padding({ left: 32, right: 32 })

          // Flexible bottom spacer
          Column()
            .width('100%')
            .layoutWeight(1)

          // Action buttons, stacked and equal-width
          Column({ space: $r('app.float.space_md') }) {
            Button($r('app.string.session_reconnect'))
              .width('100%')
              .height($r('app.float.touch_target_min'))
              .fontSize($r('app.float.font_body'))
              .backgroundColor($r('app.color.brand'))
              .fontColor($r('app.color.on_brand'))
              .borderRadius($r('app.float.radius_control'))
              .onClick(() => {
                this.reconnect();
              })
            Button($r('app.string.session_leave'))
              .width('100%')
              .height($r('app.float.touch_target_min'))
              .fontSize($r('app.float.font_body'))
              .backgroundColor($r('app.color.bg_subtle'))
              .fontColor($r('app.color.text_body'))
              .borderRadius($r('app.float.radius_control'))
              .onClick(() => {
                this.disconnectedOpen = false;
                this.requestClose();
              })
          }
          .width('100%')
          .padding({ left: 32, right: 32, bottom: this.bottomInset() + 24 })
        }
        .width('100%')
        .height('100%')
        .backgroundColor($r('app.color.bg_page'))
        .zIndex(20)
        .accessibilityGroup(true)
      }

      if (this.gestureGuide) {
        Column({ space: $r('app.float.space_md') }) {
          Text($r('app.string.session_gesture_hint_title'))
            .fontSize($r('app.float.font_title'))
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_title'))
          Text($r('app.string.session_gesture_hint_body'))
            .fontSize($r('app.float.font_body_small'))
            .fontColor($r('app.color.text_body'))
            .lineHeight(22)
          Button($r('app.string.session_gesture_hint_dismiss'))
            .width('100%')
            .height($r('app.float.touch_target_min'))
            .fontSize($r('app.float.font_body'))
            .backgroundColor($r('app.color.brand'))
            .fontColor($r('app.color.on_brand'))
            .borderRadius($r('app.float.radius_control'))
            .onClick(() => {
              this.dismissGestureGuide();
            })
        }
        .alignItems(HorizontalAlign.Start)
        .padding(16)
        .backgroundColor($r('app.color.dialog_bg'))
        .borderRadius($r('app.float.radius_sheet'))
        .margin({ left: 24, right: 24 })
        .accessibilityGroup(true)
      }

      // Why a pinch has stopped shrinking. It answers a gesture, so it lives on the picture rather
      // than in the bar -- the bar is hidden while a gesture is in progress anyway.
      if (this.zoomHint) {
        Text($r('app.string.session_zoom_limit'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_on_brand'))
          .backgroundColor($r('app.color.mask'))
          .borderRadius(16)
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .hitTestBehavior(HitTestMode.None)
          .align(Alignment.Bottom)
          .margin({ bottom: this.bottomInset() + 72 })
      }

      // The keyboard, the status and the bar stack upward from the bottom edge, and fade out
      // together -- but never while the keyboard is open, see tickChrome.
      //
      // Hidden rather than removed: the strip keeps its measured size and its transition, and the
      // bar is not rebuilt every time the chrome returns.
      Column({ space: $r('app.float.space_sm') }) {
        // The panel and the bar are one strip: panel above, bar below.
        //
        // Below the bar's own comments about `expandSafeArea` is the reason this can sit here at
        // all: the page's keyboard avoidance is RESIZE, so by the time this strip is laid out the
        // stack already ends above the keyboard.
        if (this.keyboardOpen) {
          // Only the field that summons the system keyboard. Everything else the panel used to draw
          // is one long press away, on the keyboard button of the capsule at the edge.
          this.buildKeyboardPanel()
        }
        // The status is news, not decoration: shown while connecting and while it is an error.
        // A session that is up says so with its picture and with the lit entry in the bar; the
        // line used to stay over the bottom of the desktop for the whole session.
        //
        // Not while the keyboard is up either: the panel and the keyboard already take the bottom of
        // the screen, and a line about the connection under them is the last thing a user typing is
        // looking at.
        if (this.showStatusChip() && !this.keyboardOpen) {
          this.buildStatusChip()
        }
        // The bar floats: margins on both sides and a cap on the width, so it reads as a control
        // over the picture rather than a second system bar across the bottom of the window. The
        // padding is on this wrapper, not a margin on the pill -- a row that is `width('100%')` and
        // also carries horizontal margins is wider than its parent and overflows (the bug the sheet
        // rows had).
        //
        // Hidden while the keyboard is up: typing is what the user is doing, the panel and the
        // system keyboard already take the bottom of the screen, and the bar is four entries that
        // do nothing mid-word. The capsule at the edge is how it comes back.
        if (!this.keyboardOpen) {
          Row() {
          Row() {
            SessionBar({
              activatedIndex: this.barIndex(),
              onItem: (key: string) => {
                this.onBarItem(key);
              }
            })
          }
          .width('100%')
          .constraintSize({ maxWidth: BAR_MAX_VP })
          // Frosted, not painted: a translucent surface with the system's own blur behind it, so the
          // desktop under the bar shows through and the bar reads as glass laid over the picture
          // rather than a white slab on it. The point-light feathering on top is the same material
          // the floating controls already use.
          //
          // (The full immersive system material — `.systemMaterial` with `uiMaterial` — is the
          // platform's newer effect, but the SDK restricts it to dialogs, sliders/toggles/selects and
          // the Navigation/Tabs chrome; an arbitrary row on a page is explicitly out of scope. For a
          // surface like this the official effect is backgroundBlurStyle, which is what this is.)
          .backgroundColor($r('app.color.surface_glass'))
          .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
          .borderRadius($r('app.float.radius_pill'))
          .visualEffect(SessionEffects.panelEdge())
          }
          .width('100%')
          // The float's margins. Applied here rather than as a margin on the pill, which would make it
          // wider than this row and push its right side out of the window.
          .padding({ left: 24, right: 24 })
          .justifyContent(FlexAlign.Center)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .margin({ bottom: $r('app.float.space_lg') })
      // Clear of the gesture indicator when the window is drawn edge to edge, where the framework
      // no longer insets anything and the bottom row of buttons would otherwise sit on top of it.
      .padding({ bottom: this.bottomInset() })
      // No expandSafeArea any more: with OFFSET avoidance the framework moves the page up by the
      // height of the keyboard, so the strip's own bottom edge lands exactly on top of it. Extending
      // into the keyboard's area would push the panel back under the keys.
      .opacity(this.chromeVisible && !this.disconnectedOpen ? 1 : 0)
      // Disabled while it is not being drawn, not merely non-hit-testable.
      //
      // This strip is the last child of the stack, so it is on top of everything, and it is wide
      // enough to cover the two floating controls. HitTestMode.None does not let a sibling through
      // -- measured twice now, once for the pointer overlay and once here, where it swallowed every
      // touch meant for the mode switch and the bar handle. Disabled is the mode that takes a node
      // out of hit testing altogether, and an invisible strip has nothing to interact with anyway.
      .enabled(this.chromeVisible && !this.disconnectedOpen)
      .hitTestBehavior(this.chromeVisible ? HitTestMode.Default : HitTestMode.None)

      // Leaving: shown and hidden with the bar, not pinned to the screen.
      //
      // A permanent red button in the corner is a permanent "you could leave" banner over the
      // desktop the user is working on. It belongs to the chrome it came with.
      if (this.chromeVisible && !this.disconnectedOpen) {
        this.buildEndControl()
      }

      // The floating capsule is for bringing the bar back (and keyboard access while it is away).
      // While the bar is up it overlaps the right end of the bar's 400vp pill on a narrow portrait
      // screen, so hide it then; the bar itself already has the same entries.
      if (!this.chromeVisible && !this.disconnectedOpen) {
        this.buildHandle()
      }

      // Wide panels are part of this page, not a separate prompt dialog. A dialog builder did not
      // re-render when @Local state changed (the pointer-mode tick stayed on the old row until the
      // dialog was closed and reopened, which flashed); in the page's own Stack a state change
      // redraws in place. Its height is also capped to the real screen, which a fixed 640vp dialog
      // was not on a landscape phone: the bottom rows sat below the display and could not scroll.
      if (this.widePanelOpen) {
        Stack() {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor($r('app.color.mask'))
            .onClick(() => {
              this.dismissWidePanel();
            })
          Column() {
            this.buildActiveSheet()
          }
          .width(this.panelDialogWidth())
          .height(this.panelDialogHeight())
          .backgroundColor($r('app.color.bg_card'))
          .borderRadius($r('app.float.radius_sheet'))
          .clip(true)
        }
        .width('100%')
        .height('100%')
        .zIndex(10)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_video'))
    // Track the page's real bottom edge so any part still under the keyboard (when the system's
    // RESIZE leaves a little behind on notched devices) can be added to the floating chrome's
    // bottom inset -- fully derived from layout, no device-specific constants.
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const bottom = Number(newArea.globalPosition.y) + Number(newArea.height);
      if (!Number.isNaN(bottom) && Math.abs(bottom - this.rootBottomVp) > 0.5) {
        this.rootBottomVp = bottom;
      }
    })
    // The area is taken from the surface's own callbacks rather than from here. This one has been
    // measured not to follow a rotation -- it went on reporting the portrait width after the screen
    // had turned -- and the surface's own is both current and in the unit the touch mapping wants.
    // The peer's password challenge. A sheet rather than a custom dialog because it is raised from
    // the event poll, where a manager-owned dialog would have to be created and torn down across
    // frames; this is a value change like every other piece of state on the page.
    .bindSheet(this.sheetOpen, this.buildActiveSheet(), {
      height: this.sheetHeight(),
      // The system header: title, close control, spacing. See sheetTitleOptions.
      title: this.sheetTitleOptions(),
      // Draggable between two heights for the list panels; fitted for the small ones.
      detents: this.sheetDetents(),
      // The grouped-list page colour, so the white rows have an edge to sit against. The password
      // prompt keeps the plain card colour: it is a form, not a list.
      backgroundColor: this.activeSheet === 'password'
        ? $r('app.color.bg_card') : $r('app.color.bg_page'),
      dragBar: this.activeSheet !== 'password' && !this.isNavSheet(),
      showClose: true,
      // A bottom sheet below 600vp, a floating panel above it: the platform picks by itself.
      preferType: SheetType.POPUP,
      // Any dismissal the page did not ask for arrives here first: the scrim, a drag down, the close
      // control. Teaching the page that the sheet is gone is what keeps the bar's entry from staying
      // lit and from closing an already-closed panel on the next tap.
      shouldDismiss: (sheetDismiss: SheetDismiss) => {
        this.sheetOpen = false;
        sheetDismiss.dismiss();
      },
      onDisappear: () => {
        const closing = this.activeSheet;
        // A sheet opened while this one was still animating out owns the state now. Without this
        // guard its content was cleared (and its visibility reset) by the previous sheet's exit,
        // which is how a password challenge could be lost between two frames.
        if (this.sheetOpen && Date.now() - this.sheetOpenedAtMs < SHEET_TAKEOVER_MS) {
          // A sheet was opened while this one was still animating out, and it owns the state now.
          return;
        }
        // Either nothing is open, or the system closed this one without asking (a path shouldDismiss
        // did not cover). Both leave a page that believes a panel is up, so both end here.
        this.sheetOpen = false;
        this.activeSheet = 'none';
        this.onPanelVisibilityChange(false);
        // The hierarchy goes with it: the next open must start at a root panel.
        this.panelPath.clear(false);
        // The password prompt is the core waiting for an answer, so dismissing it is not the same
        // as closing a panel: it leaves a session that looks connected and can never proceed.
        //
        // Only when the flag is still set, though -- that is what tells a dismissal by the user
        // apart from this page closing the sheet itself after an answer. submitPassword and
        // cancelPrompt both clear the flag first, so they do not land here.
        if (closing === 'password' && this.passwordPromptOpen) {
          this.cancelPrompt();
        }
      }
    })
  }

  /**
   * The password prompt.
   *
   * Shown with whatever the core asked -- it distinguishes a wrong password from a second factor --
   * because a user who typed the right password and is being asked again needs to know why.
   */
  @Builder
  private buildPasswordPrompt() {
    // One prompt for both challenges because they share everything but the wording: the core
    // pauses the session for either, and the answer goes to a different channel -- see submitPassword.
    Column({ space: $r('app.float.space_lg') }) {
      Text(this.promptIsSecondFactor() ? $r('app.string.session_prompt_2fa_title')
        : $r('app.string.dialog_password_title'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        // Clears the sheet's own close control.
        .padding({ top: $r('app.float.sheet_top_inset') })

      // The core's own title, in danger colour only when it is a rejection. This is the line the
      // user was missing: the question below says nothing about why they are being asked again.
      if (this.promptReason.length > 0) {
        Row({ space: $r('app.float.space_sm') }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
            .fontSize($r('app.float.font_body'))
            .fontColor([$r('app.color.danger')])
          Text(this.promptReason)
            .fontSize($r('app.float.font_body'))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.danger'))
            .layoutWeight(1)
        }
        .width('100%')
        .accessibilityGroup(true)
      }

      if (this.promptQuestion.length > 0) {
        Text(this.promptQuestion)
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }

      TextInput({
        placeholder: this.promptIsSecondFactor() ? $r('app.string.session_prompt_2fa_hint')
          : $r('app.string.dialog_password_placeholder'),
        text: this.passwordInput
      })
        // A code is read back to the user, so it is not masked; a password is.
        .type(this.promptIsSecondFactor() ? InputType.Normal : InputType.Password)
        .height($r('app.float.field_height'))
        .fontSize($r('app.float.font_subtitle'))
        .borderRadius($r('app.float.radius_control'))
        .backgroundColor($r('app.color.input_bg'))
        .placeholderColor($r('app.color.input_placeholder'))
        .onChange((value: string) => {
          this.passwordInput = value;
          this.passwordNeedsAnswer = false;
        })
        .onSubmit(() => {
          this.submitPassword();
        })

      // Said when the answer was empty: the confirm button cannot be disabled, so without this a
      // tap on it with nothing typed did nothing at all and read as a button that does not work.
      if (this.passwordNeedsAnswer) {
        Text($r('app.string.password_required'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.danger'))
          .width('100%')
      }

      // Only when the peer offers it: a checkbox that moves and changes nothing is worse than its
      // absence, and the peer may not have trusted devices enabled at all.
      if (this.promptIsSecondFactor() && this.promptCanTrustDevice) {
        Row() {
          Checkbox({ name: 'trust', group: 'pwd' })
            .select(this.promptTrustDevice)
            .selectedColor($r('app.color.brand'))
            .onChange((value: boolean) => {
              this.promptTrustDevice = value;
            })
          Text($r('app.string.session_prompt_2fa_trust'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_body'))
            .margin({ left: 4 })
            .layoutWeight(1)
        }
        .width('100%')
      }

      // Visible only from the second attempt on: on the first ask it would say "第 1 次尝试", which
      // is noise on a screen whose job is to get one answer.
      if (this.promptAttempts > 1) {
        Text($r('app.string.session_prompt_attempts', this.promptAttempts))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_hint'))
          .width('100%')
      }

      Row({ space: $r('app.float.space_md') }) {
        Button($r('app.string.common_cancel'))
          .layoutWeight(1)
          .height($r('app.float.touch_target_min'))
          .backgroundColor($r('app.color.bg_subtle'))
          .fontColor($r('app.color.text_body'))
          .borderRadius($r('app.float.radius_control'))
          .onClick(() => {
            // The core has no "cancel the login" call and will wait forever, so cancelling means
            // ending the session rather than leaving a connection that looks up and is dead.
            this.cancelPrompt();
          })

        Button($r('app.string.common_confirm'))
          .layoutWeight(1.4)
          .height($r('app.float.touch_target_min'))
          .fontWeight(FontWeight.Medium)
          .backgroundColor($r('app.color.brand'))
          .fontColor($r('app.color.on_brand'))
          .borderRadius($r('app.float.radius_control'))
          .enabled(this.passwordInput.trim().length > 0)
          .onClick(() => {
            this.submitPassword();
          })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ left: $r('app.float.space_lg'), right: $r('app.float.space_lg'), top: $r('app.float.space_md'), bottom: $r('app.float.space_lg') })
  }


  /**
   * Re-apply the keyboard avoidance mode. Both orientations use RESIZE: the page gets the space
   * the system reports above the keyboard, whatever the screen or keyboard height is.
   */
  private refreshKeyboardAvoidMode(): void {
    try {
      this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    } catch (e) {
      AppLog.w(TAG, 'could not set the keyboard avoid mode: %{public}s', messageOf(e));
    }
  }

  /** Clear the input-sync bookkeeping when the keyboard session is torn down or re-opened. */
  private resetFieldSync(): void {
    this.typed = '';
    this.lastSyncedField = '';
    this.pendingInsert = false;
    this.pendingDelete = false;
  }

  private toggleKeyboard(): void {
    this.refreshKeyboardAvoidMode();
    this.keyboardOpen = !this.keyboardOpen;
    if (!this.keyboardOpen) {
      this.keyboardRaisingUntilMs = 0;
      this.clearMods();
      // Dropping the panel is also how the system keyboard is put away; leaving focus in a field
      // that is no longer drawn keeps it up over a picture it has nothing to do with.
      try {
        this.getUIContext().getFocusController().requestFocus(KEYBOARD_FIELD_KEY);
      } catch (e) {
        // A key that is not laid out cannot take focus; nothing to do about it.
      }
      this.showChrome();
      return;
    }
    // A fresh keyboard panel: start its text and sync bookkeeping from empty, otherwise the old
    // text the previous panel left in `typed` would be re-shown and diffed against a baseline.
    this.resetFieldSync();
    this.showChrome();
    // After the panel has been laid out, not before: a field that has not been drawn cannot take
    // focus, and asking during the same frame silently does nothing.
    this.keyboardRaisingUntilMs = Date.now() + KEYBOARD_RAISE_GRACE_MS;
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus(KEYBOARD_FIELD_KEY);
      } catch (e) {
        AppLog.w(TAG, 'could not focus the keyboard field: %{public}s', messageOf(e));
      }
    }, KEYBOARD_FOCUS_DELAY_MS);
  }

  /**
   * Read the session's options from the core.
   *
   * Read when a sheet opens rather than tracked locally: the core is the one that acts on them, and
   * several can change without this page being involved -- a peer refusing privacy mode, or a
   * reconnection resetting them. Reading back is also what keeps a toggle from drifting, since the
   * core's is a toggle and asking for something already set turns it off.
   */
  private openOptionsSheet(): void {
    const options = this.options;
    const list: SessionOption[] = [];
    for (const name of SESSION_OPTIONS) {
      list.push({ name: name, label: this.optionLabel(name) });
    }
    this.options = list;
    // Kept apart from the list: it is a property of the session rather than an option the core
    // toggles, and turning it on has to reach every input path at once.
    this.viewOnly = getToggleOption(this.sessionId, 'view-only');
    this.pushPanel('options');
    this.showChrome();
  }

  /**
   * Whether one of the peer's options is on.
   *
   * The core's reader knows thirteen options by name and answers the rest with "is the stored value
   * non-empty". That is right for the rest: the toggle for a name outside its list removes the key
   * when turning it off rather than storing an N, so absent and off are the same thing. Reading the
   * raw option instead would be wrong for the thirteen, whose state lives in typed fields and not
   * in the options map at all -- view-only among them.
   */

  /**
   * The state of one option, read the way that particular option is stored.
   *
   * Almost all of them are session toggles. The wheel is not: the core keeps it in a field of its
   * own with a getter and a setter, and reading it through the toggle reported off no matter what
   * the peer had been told.
   */
  private optionState(name: string): boolean {
    if (name === 'reverse-mouse-wheel') {
      return getReverseMouseWheel(this.sessionId);
    }
    return getToggleOption(this.sessionId, name);
  }

  /** The label for an option, by the core's own name for it. */
  private optionLabel(name: string): Resource {
    switch (name) {
      case 'view-only': return $r('app.string.option_view_only');
      case OPTION_SHOW_REMOTE_CURSOR: return $r('app.string.option_show_remote_cursor');
      case 'zoom-cursor': return $r('app.string.option_zoom_cursor');
      case 'show-quality-monitor': return $r('app.string.option_show_quality_monitor');
      case 'disable-audio': return $r('app.string.option_disable_audio');
      case 'disable-clipboard': return $r('app.string.option_disable_clipboard');
      case 'lock-after-session-end': return $r('app.string.option_lock_after_session');
      case 'privacy-mode': return $r('app.string.option_privacy_mode');
      case 'i444': return $r('app.string.option_i444');
      case 'follow-remote-cursor': return $r('app.string.option_follow_cursor');
      case 'follow-remote-window': return $r('app.string.option_follow_window');
      // No 'enable-file-copy-paste' branch: the option is not in SESSION_OPTIONS (see there for
      // why), so no name can reach this switch carrying it. It used to sit here with a label,
      // which is what makes a removed feature look present in a code review.
      case 'reverse-mouse-wheel': return $r('app.string.option_reverse_wheel');
      case 'swap-left-right-mouse': return $r('app.string.option_swap_mouse');
      default: return $r('app.string.session_options');
    }
  }

  /**
   * Show a sheet, saying which one.
   *
   * One entry point because the two pieces of state -- visible, and which -- have to move together;
   * setting only one is how a sheet opens with the wrong content, or with none at all. See the note
   * on `sheetOpen` for why they are two values rather than one.
   */
  /**
   * Whether the window is wide enough for the side-rail layout.
   *
   * The breakpoint is observed via mediaquery, but after a mid-session rotation the cached value
   * can lag (or remain the landscape Md band). Reading the real screen width here prevents a
   * 560vp side panel from being laid over a 392vp portrait screen, which clipped both sides.
   */
  private useSidePanel(): boolean {
    if (!usesSideNavigation(this.breakpoint)) {
      return false;
    }
    try {
      const widthVp = this.getUIContext().px2vp(display.getDefaultDisplaySync().width);
      if (widthVp > 0 && widthVp < 600) {
        return false;
      }
    } catch (e) {
      AppLog.w(TAG, 'could not read the screen width: %{public}s', messageOf(e));
    }
    return true;
  }

  private openSheet(kind: string): void {
    this.panelPath.clear(false);
    this.activeSheet = kind;
    if (this.useSidePanel()) {
      // Beside a rail the system sheet is a phone-shaped drawer pinned to the bottom edge, and it
      // covers the picture being controlled. Use this page's own overlay instead: it is reactive
      // (a state change redraws it in place) and its height follows the actual screen.
      this.sheetOpen = false;
      this.widePanelOpen = true;
      this.onPanelVisibilityChange(true);
      return;
    }
    // A panel opened from the bar is the root of its own hierarchy.
    this.widePanelOpen = false;
    this.sheetOpen = true;
    this.sheetOpenedAtMs = Date.now();
    this.onPanelVisibilityChange(true);
  }

  /**
   * Open a panel on top of the current one.
   *
   * The hierarchy is the platform's Navigation, not a stack of this page's own: the sheet hosts a
   * Navigation whose path stack holds the deeper panels as NavDestinations. That is what gives the
   * title bar its back arrow -- fixed at the top, where a control inside the content had to be
   * scrolled back to before it could be used -- and what makes the system back gesture pop exactly
   * one level instead of closing the whole sheet.
   */
  private pushPanel(kind: string): void {
    this.panelPath.pushPathByName(kind, null);
  }

  /**
   * Dismiss the sheet.
   *
   * activeSheet is deliberately left alone: the content stays mounted for the length of the dismiss
   * animation and is cleared in the sheet's own onDisappear. Clearing it here is what made a closed
   * sheet flash an empty white card.
   */
  private closeSheet(): void {
    if (this.widePanelOpen) {
      this.widePanelOpen = false;
      this.activeSheet = 'none';
      this.panelPath.clear(false);
      this.onPanelVisibilityChange(false);
      return;
    }
    this.sheetOpen = false;
    this.onPanelVisibilityChange(false);
  }

  /** A tap on the wide overlay's scrim: same rules as dismissing a system sheet. */
  private dismissWidePanel(): void {
    if (!this.widePanelOpen) {
      return;
    }
    const closing = this.activeSheet;
    this.widePanelOpen = false;
    this.activeSheet = 'none';
    this.panelPath.clear(false);
    this.onPanelVisibilityChange(false);
    // Dismissing the password prompt without answering is a cancel, exactly as for bindSheet.
    if (closing === 'password' && this.passwordPromptOpen) {
      this.cancelPrompt();
    }
  }

  /** Wide enough to read a panel and narrow enough to leave the picture visible beside it. */
  private panelDialogWidth(): number {
    const desired = this.breakpoint === Breakpoint.Xl ? 640 : 560;
    try {
      // After a rotation the cached breakpoint can still be the old (wide) one for a moment or
      // when the media-query callback does not deliver. A 560vp overlay on a 392vp portrait phone
      // is 168vp wider than the display: its left and right text were clipped, which is the
      // portrait panel looking "not full screen". Cap to the real screen width, leaving a margin.
      const screenWidthVp = this.getUIContext().px2vp(display.getDefaultDisplaySync().width);
      if (screenWidthVp > 0) {
        return Math.max(240, Math.min(desired, Math.floor(screenWidthVp - 24)));
      }
    } catch (e) {
      AppLog.w(TAG, 'could not read the screen width: %{public}s', messageOf(e));
    }
    return desired;
  }

  private panelDialogHeight(): number {
    const desired = this.breakpoint === Breakpoint.Xl ? 720 : 640;
    try {
      // A phone in landscape has only ~400vp of height. The old fixed 640vp dialog was taller than
      // the screen: its lower part lay below the display and its Scroll still believed it had
      // 640vp, so nothing could scroll the last rows into view. Cap the dialog to the screen.
      const screenHeightVp = this.getUIContext().px2vp(display.getDefaultDisplaySync().height);
      if (screenHeightVp > 0) {
        return Math.max(240, Math.min(desired, Math.floor(screenHeightVp - 32)));
      }
    } catch (e) {
      AppLog.w(TAG, 'could not read the screen height: %{public}s', messageOf(e));
    }
    return desired;
  }

  private sheetHeight(): SheetSize {
    // A panel is a page with a title bar now, not a strip sized to its rows.
    //
    // The panels host a Navigation, and a Navigation has to be given its height: fitted to content
    // it reported the height of the title bar alone. Large is the sheet that reads as a page -- which
    // is what the platform's own settings-style drill-downs use -- and the panel body scrolls inside
    // it, so a short panel simply leaves the rest of the page empty instead of clipping its rows.
    if (this.isNavSheet()) {
      return SheetSize.LARGE;
    }
    // The forms are still sized to what they hold: the scale slider and the password prompt are a
    // couple of rows, and a large sheet of empty space above them is worse than a small one.
    return SheetSize.FIT_CONTENT;
  }

  /**
   * A short message to whoever is sitting at the peer.
   *
   * The peer shows it in its own window, which is the only way to say something to that person
   * without taking the screen over.
   */
  @Builder
  private buildNoteSheet() {
    Column({ space: $r('app.float.space_md') }) {

      TextArea({ text: this.noteText, placeholder: $r('app.string.action_note_hint') })
        .width('100%')
        .height(96)
        .fontSize($r('app.float.font_body'))
        .borderRadius($r('app.float.radius_control'))
        .backgroundColor($r('app.color.input_bg'))
        .placeholderColor($r('app.color.input_placeholder'))
        .onChange((value: string) => {
          this.noteText = value;
        })

      Button($r('app.string.action_note_send'))
        .width('100%')
        .height($r('app.float.touch_target_min'))
        .fontSize($r('app.float.font_body'))
        .backgroundColor($r('app.color.brand'))
        .fontColor($r('app.color.on_brand'))
        .borderRadius($r('app.float.radius_control'))
        .enabled(this.noteText.trim().length > 0)
        .onClick(() => {
          sendNote(this.sessionId, this.noteText);
          this.closeSheet();
        })
    }
    .width('100%')
    .padding(16)
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * The keys a phone keyboard cannot send, and the combinations used every day.
   *
   * These were two more rows in the keyboard panel, above the system keyboard, where they cost the
   * picture more than they were worth. A sheet has room for all of them at once, wraps instead of
   * scrolling sideways, and gets out of the way with the same gesture as every other panel.
   */
  @Builder
  private buildKeysSheet() {
    Scroll() {
      Column({ space: $r('app.float.space_md') }) {

        // The modifiers, first because they are what a soft keyboard needs most.
        //
        // They used to be a row above the system keyboard, where they cost the picture its bottom
        // strip for the whole time the keyboard was up. Here they cost nothing until the sheet is
        // opened, and a latched modifier still applies to the next keystroke typed on the system
        // keyboard -- the sheet is a panel over the session, not a different input mode.
        Row({ space: $r('app.float.space_sm') }) {
          ForEach(['Ctrl', 'Alt', 'Shift', 'Win'], (label: string) => {
            Button(label)
              .layoutWeight(1)
              .height($r('app.float.control_height'))
              .fontSize($r('app.float.font_caption'))
              .backgroundColor(this.modifierOn(label) ? $r('app.color.brand') : $r('app.color.bg_subtle'))
              .fontColor(this.modifierOn(label) ? $r('app.color.on_brand') : $r('app.color.text_body'))
              .borderRadius($r('app.float.radius_control'))
              .onClick(() => {
                this.toggleModifier(label);
              })
          }, (label: string) => label)
        }
        .width('100%')
        .accessibilityText($r('app.string.session_more_keys'))

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(SHORTCUTS, (item: Shortcut) => {
            Button(item.label)
              .height($r('app.float.control_height'))
              .margin({ right: $r('app.float.space_sm'), bottom: $r('app.float.space_sm') })
              .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
              .fontSize($r('app.float.font_caption'))
              .backgroundColor($r('app.color.bg_subtle'))
              .fontColor($r('app.color.text_body'))
              .borderRadius($r('app.float.radius_control'))
              .onClick(() => {
                this.sendShortcut(item);
              })
          }, (item: Shortcut) => item.key + item.ctrl.toString() + item.alt.toString())
        }
        .width('100%')

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(SPECIAL_KEYS, (name: string) => {
            Button(this.keyLabel(name))
              .height($r('app.float.control_height'))
              .margin({ right: $r('app.float.space_sm'), bottom: $r('app.float.space_sm') })
              .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
              .fontSize($r('app.float.font_caption'))
              .backgroundColor($r('app.color.bg_subtle'))
              .fontColor($r('app.color.text_body'))
              .borderRadius($r('app.float.radius_control'))
              .onClick(() => {
                this.sendSpecialKey(name);
              })
          }, (name: string) => name)
        }
        .width('100%')
      }
      .width('100%')
    }
    .width('100%')
    // The keys wrap into rows of their own width, so without this inset the first and last button of
    // each row sit flush against the sheet's edges.
    .padding({ left: 16, right: 16 })
    .scrollBar(BarState.Auto)
  }

  /**
   * The sheet's own header, as the platform draws it.
   *
   * A bindSheet can carry a title, and the system then renders it with its own type, its own close
   * control and its own spacing. The panels used to draw a heading of their own inside the content,
   * which is why they looked like a plain list with a big line of text on top rather than like a
   * system sheet -- and every panel had to repeat the same padding that clears the close button.
   *
   * Undefined for the password prompt: it draws its own title together with the core's question,
   * and a second heading above it would say the same thing twice.
   */
  private sheetTitleOptions(): SheetTitleOptions | undefined {
    // The panels carry their title in the Navigation's own title bar, which is also where the back
    // arrow lives; a sheet title above that would draw the same words twice and leave two rows of
    // chrome stacked on each other.
    if (this.activeSheet === 'password' || this.isNavSheet()) {
      return undefined;
    }
    return { title: this.sheetTitleText() };
  }

  private sheetTitleText(): ResourceStr {
    return this.sheetTitleFor(this.activeSheet);
  }

  /** The title of one panel, by the name the state uses for it. */
  private sheetTitleFor(kind: string): ResourceStr {
    if (kind === 'ops') {
      return $r('app.string.session_actions');
    }
    if (kind === 'input') {
      return $r('app.string.session_bar_input');
    }
    if (kind === 'interact') {
      return $r('app.string.session_bar_interact');
    }
    if (kind === 'screen') {
      return $r('app.string.session_bar_screen');
    }
    if (kind === 'quality') {
      return $r('app.string.session_quality');
    }
    if (kind === 'resolution') {
      return $r('app.string.session_resolution');
    }
    if (kind === 'options') {
      return $r('app.string.session_options');
    }
    if (kind === 'keys') {
      return $r('app.string.session_keys_title');
    }
    return '';
  }

  /**
   * Variable height for the list panels.
   *
   * The platform's detents let the user drag a sheet between MEDIUM and LARGE. That is what the
   * official operation-list pattern does, and it is worth having here: the command lists are longer
   * than a MEDIUM sheet on a phone, and a panel that can be pulled up beats one that has to be
   * scrolled in a fixed box. Small panels (the note editor, the scale slider) keep a fitted height.
   */
  private sheetDetents(): [SheetSize | Length, SheetSize | Length] | undefined {
    // No sheet is draggable between two heights any more.
    //
    // A second detent is what caught the content mid-layout: dragging re-laid the panel out on every
    // frame, so rows were seen half built and the panel looked torn. The panels size themselves to
    // their contents up to a cap and scroll inside that, which needs no drag.
    return undefined;
  }

  /**
   * Whether this sheet is a panel hierarchy rather than a form.
   *
   * The panels share one shape: a Navigation whose root is the panel and whose deeper panels are
   * NavDestinations. The forms -- the password prompt, the note editor, the scale slider -- keep
   * their own layout.
   */
  private isNavSheet(): boolean {
    return this.activeSheet === 'ops' || this.activeSheet === 'input'
      || this.activeSheet === 'interact' || this.activeSheet === 'screen'
      || this.activeSheet === 'keys';
  }

  /**
   * The contents of whichever sheet is up.
   *
   * Every panel is one scrolling body inside a Navigation. The single scroll container is what fixed
   * the panel that used to be a column of two separately scrolling halves and was cut off with it;
   * the Navigation is what gives the deeper panels a title bar with a back arrow.
   */
  @Builder
  private buildActiveSheet() {
    if (this.isNavSheet()) {
      Navigation(this.panelPath) {
        Scroll() {
          Column({ space: $r('app.float.space_sm') }) {
            this.buildRootPanelBody()
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .padding({
          left: $r('app.float.space_md'), right: $r('app.float.space_md'),
          top: $r('app.float.space_sm'), bottom: $r('app.float.space_lg')
        })
      }
      .title(this.sheetTitleFor(this.activeSheet))
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .hideTitleBar(false)
      .hideBackButton(true)
      .navDestination(this.panelDestination)
      .backgroundColor($r('app.color.bg_page'))
      .width('100%')
      .height('100%')
    } else if (this.activeSheet === 'scale') {
      this.buildScaleSheet()
    } else if (this.activeSheet === 'note') {
      this.buildNoteSheet()
    } else if (this.activeSheet === 'password') {
      this.buildPasswordPrompt()
    }
  }

  /**
   * One deeper panel, as a page of the sheet's Navigation.
   *
   * NavDestination is the platform's own "a level down" container: it carries the back arrow the
   * Navigation draws, and the frame is what pops it on the back gesture. Everything the sheet opens
   * from a panel row lands here, so no panel has to remember to provide a way back.
   */
  @Builder
  private panelDestination(name: string, param: object) {
    NavDestination() {
      Scroll() {
        Column({ space: $r('app.float.space_sm') }) {
          this.buildSubPanelBody(name)
        }
        .width('100%')
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .padding({
        left: $r('app.float.space_md'), right: $r('app.float.space_md'),
        top: $r('app.float.space_sm'), bottom: $r('app.float.space_lg')
      })
    }
    .title(this.sheetTitleFor(name))
    .backgroundColor($r('app.color.bg_page'))
  }

  /** The root panel of the hierarchy. */
  @Builder
  private buildRootPanelBody() {
    if (this.activeSheet === 'ops') {
      this.buildOpsSheet()
    } else if (this.activeSheet === 'input') {
      this.buildInputSheet()
    } else if (this.activeSheet === 'interact') {
      this.buildInteractSheet()
    } else if (this.activeSheet === 'screen') {
      this.buildScreenSheet()
    } else if (this.activeSheet === 'keys') {
      this.buildKeysSheet()
    }
  }

  /** A panel opened from a row of another panel. */
  @Builder
  private buildSubPanelBody(name: string) {
    if (name === 'quality') {
      this.buildQualitySheet()
    } else if (name === 'resolution') {
      this.buildResolutionSheet()
    } else if (name === 'options') {
      this.buildOptionsSheet()
    } else if (name === 'note') {
      this.buildNoteSheet()
    } else if (name === 'scale') {
      this.buildScaleSheet()
    }
  }

  /**
   * The custom fit's scale.
   *
   * Applied as the slider moves rather than on release: the picture is the only way to judge a
   * scale, so waiting for the finger to lift means judging it blind and then being shown the
   * answer.
   */
  @Builder
  private buildScaleSheet() {
    Column({ space: $r('app.float.space_md') }) {

      // The floor is the fit-to-screen size, the same limit a pinch has: below it the desktop is a
      // stamp in the middle of black, and the slider would let the user lose the picture entirely.
      Slider({ value: this.customScale, min: this.fitScalePercent(), max: SCALE_MAX, step: 5 })
        .width('100%')
        .onChange((value: number, mode: SliderChangeMode) => {
          this.resetPan();
          this.customScale = Math.round(value);
          this.zoomLivePercent = this.customScale;
          setDisplayScale(this.customScale);
          // Dragging this slider is asking for the custom fit; without the mode change the renderer
          // keeps whichever fit it had and the slider moves nothing. This sheet can be reached from
          // the display panel's own "scale" entry, which does not change the mode.
          if (this.displayMode !== DISPLAY_CUSTOM) {
            this.displayMode = DISPLAY_CUSTOM;
            this.pushedDisplayMode = DISPLAY_CUSTOM;
            setDisplayMode(DISPLAY_CUSTOM);
          }
        })

      Text(this.customScale.toString() + '%')
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .padding(16)
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * Pick up which codecs the peer can be asked for, once.
   *
   * The answer only arrives after the session has negotiated, so it is asked for from the poll and
   * stops being asked once it has one.
   */
  private refreshCodecs(): void {
    if (this.codecsAsked || this.codecs.length > 0 || this.sessionId.length === 0) {
      return;
    }
    this.codecsAsked = true;
    const raw = getAlternativeCodecs(this.sessionId);
    if (raw.length === 0) {
      return;
    }
    try {
      const parsed = JSON.parse(raw) as Record<string, boolean>;
      const list: string[] = [];
      // Ordered by how likely each is to be wanted rather than alphabetically: the hardware
      // decoders first, since those are the ones that make a difference.
      for (const name of ['h264', 'h265', 'vp8', 'av1']) {
        if (parsed[name] === true) {
          list.push(name);
        }
      }
      this.codecs = list;
      this.codec = getSessionOption(this.sessionId, 'codec-preference') || 'auto';
    } catch (e) {
      // A list that could not be read leaves the menu without a codec group, which is what an
      // unsupported peer looks like anyway.
    }
  }

  private openQualitySheet(): void {
    this.imageQuality = getImageQuality(this.sessionId);
    const custom = getCustomQuality(this.sessionId);
    if (custom[0] > 0) {
      this.customQuality = custom[0];
    }
    if (custom[1] > 0) {
      this.customFps = custom[1];
    }
    this.openSheet('quality');
    this.showChrome();
  }

  private openDisplaySheet(): void {
    this.openSheet('display');
    this.showChrome();
  }

  private chooseQuality(value: string): void {
    this.imageQuality = value;
    setImageQuality(this.sessionId, value);
    ConfigManager.getInstance().setSessionDefault(DEFAULT_QUALITY_KEY, value).catch((e: Object) => {
      AppLog.w(TAG, 'could not save the quality default: %{public}s', messageOf(e));
    });
    if (value === QUALITY_CUSTOM) {
      // The dialog that follows edits the pair; the sheet stays open behind it.
      this.customQuality = getCustomQuality(this.sessionId)[0] || QUALITY_DEFAULT;
    }
  }

  private applyCustomQuality(): void {
    setCustomQuality(this.sessionId, this.customQuality);
    setCustomFps(this.sessionId, this.customFps);
  }

  private chooseDisplayMode(mode: number): void {
    // A fit change re-centres the picture; a pan from the old zoom would leave it off-centre.
    this.resetPan();
    this.displayMode = mode;
    this.pushedDisplayMode = mode;
    if (mode === DISPLAY_CUSTOM) {
      // The slider and a pinch share this scale, so the live value has to start from what is in
      // force rather than from whatever the last gesture left behind.
      this.zoomLivePercent = this.customScale;
    }
    setDisplayMode(mode);
    setDisplayScale(this.customScale);
    // Remember the fit (and the custom scale) as the next session's starting point.
    const config = ConfigManager.getInstance();
    config.setSessionDefault(DEFAULT_DISPLAY_KEY, mode.toString()).catch((e: Object) => {
      AppLog.w(TAG, 'could not save the display default: %{public}s', messageOf(e));
    });
    if (mode === DISPLAY_CUSTOM) {
      config.setSessionDefault(DEFAULT_SCALE_KEY, this.customScale.toString()).catch((e: Object) => {
        AppLog.w(TAG, 'could not save the scale default: %{public}s', messageOf(e));
      });
    }
  }

  /**
   * Hide or show the system bars.
   *
   * Separate from the chrome this page hides itself: that is this app's own controls, and this is
   * the status and navigation bars belonging to the system. A remote desktop wants both gone, and
   * they are restored on leaving the page either way.
   */
  /**
   * Hold the session in landscape, or let the device decide.
   *
   * Asked of the window rather than forced by rotating anything: the system owns the orientation
   * and does the rotating, so the picture follows without this page knowing anything about it.
   */
  /**
   * Give the orientation back to whatever was deciding it before.
   *
   * UNSPECIFIED rather than a portrait request: this page never owned the orientation, it only
   * asked for one, and asking for a different fixed one would be the same mistake in the other
   * direction -- on a tablet, or a phone held sideways at the device list, portrait is wrong too.
   */
  /**
   * Ask for the pasteboard permission for this run.
   *
   * Fire-and-forget: a session that starts without it is still a working session, and blocking the
   * connect on a permission dialog would put a question in front of the user before they have seen
   * anything. The clipboard simply does not send until it is granted.
   */
  private requestClipboardPermission(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      ClipboardBridge.getInstance().requestPermission(context).catch((e: Object) => {
        AppLog.w(TAG, 'clipboard permission request failed: %{public}s', messageOf(e));
      });
    } catch (e) {
      AppLog.w(TAG, 'no context for the clipboard permission: %{public}s', messageOf(e));
    }
  }

  /**
   * Release the orientation.
   */
  private releaseOrientation(): void {
    try {
      const context = getContext(this) as Context;
      window.getLastWindow(context).then((w: window.Window) => {
        w.setPreferredOrientation(window.Orientation.UNSPECIFIED);
      }).catch((e: Object) => {
        AppLog.w(TAG, 'could not release the orientation: %{public}s', messageOf(e));
      });
    } catch (e) {
      AppLog.w(TAG, 'could not reach the window: %{public}s', messageOf(e));
    }
  }

  /**
   * Keep the screen awake while this page is up.
   *
   * A session is watched rather than typed into: the phone lies on a desk while a desktop is being
   * driven, and the screen dimming and then locking in the middle of that is the session ending.
   * The flag belongs to the window, so it is given back when the page goes.
   */
  private holdScreenOn(keep: boolean): void {
    try {
      const context = getContext(this) as Context;
      window.getLastWindow(context).then((w: window.Window) => {
        w.setWindowKeepScreenOn(keep).catch((e: Object) => {
          AppLog.w(TAG, 'could not set keep-screen-on: %{public}s', messageOf(e));
        });
      }).catch((e: Object) => {
        AppLog.w(TAG, 'could not reach the window: %{public}s', messageOf(e));
      });
    } catch (e) {
      AppLog.w(TAG, 'could not reach the window: %{public}s', messageOf(e));
    }
  }

  private applyOrientation(): void {
    try {
      const context = getContext(this) as Context;
      window.getLastWindow(context).then((w: window.Window) => {
        w.setPreferredOrientation(this.landspace
          ? window.Orientation.LANDSCAPE
          : window.Orientation.PORTRAIT).then(() => {
          // Re-read the band once the system has rotated: the mediaquery change can lag the
          // orientation request, and the side-panel layout must follow the actual screen width.
          this.syncBreakpointFromScreen();
          this.refreshKeyboardAvoidMode();
          // A custom zoom chosen for the wide orientation (e.g. 61%) is wider than the portrait
          // viewport. The picture then runs off both sides and reads as "竖屏不是全屏/两边看不到".
          // Re-fit after the rotation settles: switching orientation is asking for the picture to
          // suit the new screen, not to keep the previous orientation's window onto it.
          this.fitAfterRotation();
        }).catch((e: Object) => {
          AppLog.w(TAG, 'could not set the orientation: %{public}s', messageOf(e));
        });
      }).catch((e: Object) => {
        AppLog.w(TAG, 'could not reach the window: %{public}s', messageOf(e));
      });
    } catch (e) {
      AppLog.w(TAG, 'could not reach the window: %{public}s', messageOf(e));
    }
  }

  /** After a rotation settles, re-fit a picture that is larger than the new viewport. */
  private fitAfterRotation(): void {
    if (this.rotationFitTimer !== -1) {
      clearTimeout(this.rotationFitTimer);
    }
    this.rotationFitTimer = setTimeout(() => {
      this.rotationFitTimer = -1;
      if (this.displayWidth <= 0 || this.displayHeight <= 0) {
        return;
      }
      // The surface reports its post-rotation size through onAreaSize on the next layout pass;
      // switching to fit lets the renderer recompute against the real current buffer.
      if (this.displayMode === DISPLAY_CUSTOM) {
        this.chooseDisplayMode(DISPLAY_FIT);
      } else {
        setDisplayMode(this.displayMode);
        setDisplayScale(this.customScale);
      }
      this.resetPan();
    }, ROTATION_FIT_DELAY_MS);
  }

  /** Refresh the width band from the current display width (used after an orientation change). */
  private syncBreakpointFromScreen(): void {
    try {
      const widthVp = this.getUIContext().px2vp(display.getDefaultDisplaySync().width);
      if (widthVp > 0) {
        this.breakpoint = widthVp >= 1440 ? Breakpoint.Xl
          : widthVp >= 840 ? Breakpoint.Lg
          : widthVp >= 600 ? Breakpoint.Md : Breakpoint.Sm;
      }
    } catch (e) {
      AppLog.w(TAG, 'could not read the screen width: %{public}s', messageOf(e));
    }
  }

  private applyFullscreen(): void {
    try {
      const context = getContext(this) as Context;
      const win = window.getLastWindow(context);
      win.then((w: window.Window) => {
        // The layout stays full screen either way; what `fullscreen` switches is whether the
        // system draws its bars over this page. Turning layout full screening off here would make
        // the framework inset the page itself, which fights the insets topInset/bottomInset apply
        // -- and on the way back from a session it would leave the shell double-inset.
        w.setWindowLayoutFullScreen(true);
        w.setSpecificSystemBarEnabled('status', !this.fullscreen);
        w.setSpecificSystemBarEnabled('navigationIndicator', !this.fullscreen);
      }).catch((e: Object) => {
        AppLog.w(TAG, 'could not change the system bars: %{public}s', messageOf(e));
      });
    } catch (e) {
      AppLog.w(TAG, 'could not reach the window: %{public}s', messageOf(e));
    }
  }

  /**
   * The peer's own numbers, over the picture.
   *
   * Top-left and translucent: it is an instrument, not a message, and it sits over a desktop the
   * user is trying to read. Blank values are left out rather than shown as empty rows -- the peer
   * sends only what it has.
   */
  @Builder
  private buildQualityMonitor() {
    Column({ space: $r('app.float.space_xxs') }) {
      ForEach(this.statRows(), (row: StatRow) => {
        // Two spans rather than one concatenation: the label is a resource and the value is the
        // peer's own string, and adding them would have required reading the resource back into a
        // string for no reason. They share a line so the monitor still reads as one column.
        Row({ space: $r('app.float.space_xs') }) {
          Text(row.label)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.on_brand'))
          Text(row.value)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.on_brand'))
        }
      }, (row: StatRow) => String(row.label) + row.value)
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 8, right: 8, top: 6, bottom: 6 })
    .backgroundColor($r('app.color.overlay_scrim'))
    .borderRadius($r('app.float.radius_control'))
    .margin({ left: 12, top: 12 })
  }

  /**
   * A millisecond figure with its unit.
   *
   * The unit comes from the resource because it is not spelled the same in every language; a
   * bare " ms" appended in code is the one thing that cannot be translated.
   */
  private msText(value: string): string {
    try {
      const format = getContext(this).resourceManager.getStringSync($r('app.string.stat_ms').id);
      return format.replace('%s', value);
    } catch (e) {
      return value + ' ms';
    }
  }

  /** The rows worth showing: the ones the peer has actually sent something for. */
  private statRows(): StatRow[] {
    const rows: StatRow[] = [];
    if (this.stats.fps.length > 0) {
      rows.push({ label: $r('app.string.stat_fps'), value: this.stats.fps });
    }
    if (this.stats.speed.length > 0) {
      rows.push({ label: $r('app.string.stat_speed'), value: this.stats.speed });
    }
    if (this.stats.delay.length > 0) {
      rows.push({ label: $r('app.string.stat_delay'), value: this.msText(this.stats.delay) });
    }
    if (this.stats.codec.length > 0) {
      rows.push({ label: $r('app.string.stat_codec'), value: this.stats.codec });
    }
    if (this.stats.chroma.length > 0) {
      rows.push({ label: $r('app.string.stat_chroma'), value: this.stats.chroma });
    }
    if (this.stats.bitrate.length > 0) {
      rows.push({ label: $r('app.string.stat_bitrate'), value: this.stats.bitrate });
    }
    return rows;
  }

  /**
   * A panel of grouped rows.
   *
   * Sections and cards are the settings tab's arrangement, because these panels sit in the same kind
   * of sheet and should not read as a different app. No List and no scroll of its own: the rows are
   * laid out once inside the sheet's single Scroll (see buildActiveSheet), which is what stops a row
   * from being caught half built while the sheet is dragged.
   */
  @Builder
  private buildPanel(sections: PanelSection[]) {
    ForEach(sections, (section: PanelSection, index: number) => {
      Column({ space: 0 }) {
        if (section.title !== undefined) {
          Text(section.title)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding({
              left: $r('app.float.space_xs'),
              top: $r('app.float.space_md'),
              bottom: $r('app.float.space_xs')
            })
        }
        Column({ space: 0 }) {
          ForEach(section.rows, (row: PanelRow, rowIndex: number) => {
            this.buildPanelRow(row)
            if (rowIndex < section.rows.length - 1) {
              Divider()
                .strokeWidth(0.5)
                .color($r('app.color.divider'))
                .margin({
                  left: $r('app.float.space_md'), right: $r('app.float.space_md')
                })
            }
          }, (row: PanelRow) => row.key
            // The switch position is part of the row content. Include it in the key so a change
            // made outside the Toggle (e.g. the pointer mode syncing show-remote-cursor) rebuilds
            // the node instead of leaving the old switch on screen.
            + ':' + (row.on === true ? '1' : '0'))
        }
        .width('100%')
        // The card surface the platform's own settings lists are painted on.
        .backgroundColor($r('app.color.bg_card'))
        .borderRadius($r('app.float.radius_card'))
      }
      .width('100%')
      .padding({ bottom: $r('app.float.space_sm') })
    }, (section: PanelSection, index: number) => index.toString())
  }

  /**
   * One panel row: a label, its current value, and the mark that says what tapping it does.
   *
   * The checkmark wins over the chevron: a row that is already the current choice is answering the
   * question the panel asked, and a chevron on it would suggest it leads somewhere else.
   */
  @Builder
  private buildPanelRow(row: PanelRow) {
    if (row.paste === true) {
      this.buildPanelRowContent(row)
    } else {
      // A @Builder call has no modifiers, so the tap handler goes on a transparent wrapper.
      Column() {
        this.buildPanelRowContent(row)
      }
      .width('100%')
      .onClick(() => {
        if (row.opens !== undefined) {
          row.opens();
        } else if (row.action !== undefined) {
          row.action();
        }
      })
    }
  }

  /** The row's own layout, shared by the plain and the paste variants. */
  @Builder
  private buildPanelRowContent(row: PanelRow) {
    Row({ space: $r('app.float.space_md') }) {
      if (row.icon !== undefined) {
        SymbolGlyph(row.icon)
          .fontSize($r('app.float.font_subtitle'))
          .fontColor([$r('app.color.text_body')])
      }
      Column({ space: $r('app.float.space_xxs') }) {
        Text(row.label)
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.text_title'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (row.hint !== undefined) {
          Text(row.hint)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (row.value !== undefined) {
        Text(row.value)
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '50%' })
      }
      if (row.on !== undefined) {
        // A switch shows its own state and reports the change; the row's handler is what acts on it.
        // Guarded against the value the row already has, because assigning state from onChange and
        // letting that re-render would otherwise call the handler a second time.
        Toggle({ type: ToggleType.Switch, isOn: row.on })
          .selectedColor($r('app.color.brand'))
          .onChange((isOn: boolean) => {
            if (isOn !== row.on && row.action !== undefined) {
              row.action();
            }
          })
      } else if (row.paste === true) {
        // The system's own paste control: tapping it is what grants the one-shot clipboard read.
        // No child content -- the component draws its own label.
        PasteButton()
          .fontSize($r('app.float.font_caption'))
          .onClick(() => {
            if (row.action !== undefined) {
              row.action();
            }
          })
      } else if (row.opens !== undefined) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize($r('app.float.font_body'))
          .fontColor([$r('app.color.text_secondary')])
      }
    }
    .width('100%')
    .height($r('app.float.row_height'))
    .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
  }

  /**
   * Read this device's clipboard (the tap that got here granted it) and send it to the peer.
   */
  private sendLocalClipboard(): void {
    ClipboardBridge.getInstance().getText().then((text: string) => {
      if (text.length === 0) {
        promptAction.showToast({ message: $r('app.string.action_send_clipboard_empty') });
        return;
      }
      ClipboardSync.getInstance().pushText(text);
      promptAction.showToast({ message: $r('app.string.action_send_clipboard_done') });
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the clipboard: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.action_send_clipboard_empty') });
    });
  }

  /** The quality in use, as a row's value. */
  private qualityLabel(): ResourceStr {
    switch (this.imageQuality) {
      case QUALITY_BEST: return $r('app.string.quality_best');
      case QUALITY_BALANCED: return $r('app.string.quality_balanced');
      case QUALITY_LOW: return $r('app.string.quality_low');
      default: return $r('app.string.quality_custom');
    }
  }

  /** The picture quality, including the custom pair. */
  @Builder
  private buildQualitySheet() {
    Column({ space: $r('app.float.space_xs') }) {
      this.buildQualityOption($r('app.string.quality_best'), QUALITY_BEST)
      this.buildQualityOption($r('app.string.quality_balanced'), QUALITY_BALANCED)
      this.buildQualityOption($r('app.string.quality_low'), QUALITY_LOW)
      this.buildQualityOption($r('app.string.quality_custom'), QUALITY_CUSTOM)

      // The custom pair, shown only when custom is the one in use: two sliders that do nothing are
      // worse than no sliders.
      if (this.imageQuality === QUALITY_CUSTOM) {
        Column({ space: $r('app.float.space_md') }) {
          Text($r('app.string.quality_custom_quality'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          Slider({ value: this.customQuality, min: QUALITY_MIN, max: QUALITY_MAX, step: 1 })
            .width('100%')
            .onChange((value: number, mode: SliderChangeMode) => {
              this.customQuality = Math.round(value);
              if (mode === SliderChangeMode.End) {
                this.applyCustomQuality();
              }
            })
          Text(this.customQuality.toString() + '%')
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))

          Text($r('app.string.quality_custom_fps'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          Slider({ value: this.customFps, min: FPS_MIN, max: FPS_MAX, step: 1 })
            .width('100%')
            .onChange((value: number, mode: SliderChangeMode) => {
              this.customFps = Math.round(value);
              if (mode === SliderChangeMode.End) {
                this.applyCustomQuality();
              }
            })
          Text(this.customFps.toString() + ' fps')
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding({ top: 8 })
      }
    }
    .width('100%')
    .padding({ bottom: 16 })
  }

  /**
   * The peer's monitors, numbered.
   *
   * Shown only when there is more than one: a single display needs no chooser, and a row that can
   * only ever select the one thing already shown is noise. The numbers follow the original client,
   * which numbers them from one.
   */
  @Builder
  private buildDisplayChooser() {
    Column({ space: $r('app.float.space_sm') }) {
      Text($r('app.string.session_monitor'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        ForEach(this.displays, (item: PeerDisplay, index: number) => {
          Button((index + 1).toString())
            .width($r('app.float.field_height'))
            .height($r('app.float.field_height'))
            .margin(4)
            .fontSize($r('app.float.font_body'))
            .backgroundColor(index === this.currentDisplay
              ? $r('app.color.brand') : $r('app.color.bg_subtle'))
            .fontColor(index === this.currentDisplay
              ? $r('app.color.on_brand') : $r('app.color.text_body'))
            .borderRadius($r('app.float.radius_control'))
            .accessibilityText($r('app.string.session_monitor') + ' ' + (index + 1).toString())
            .onClick(() => {
              this.currentDisplay = index;
              // The picture is about to come from a differently shaped screen; until the new size
              // is read, the pointer overlay and the fit-scale must not keep measuring the old one.
              this.displaySizeFor = -1;
              switchDisplay(this.sessionId, [index]);
            })
        }, (item: PeerDisplay, index: number) => index.toString())
      }
      .width('100%')
    }
    .width('100%')
    // The same inset as the cards below it, so the label and the numbered buttons line up with them.
    .padding({ left: 16, right: 16, bottom: 8 })
  }

  /**
   * The sizes the peer's display can be asked for.
   *
   * A request to the peer's display service, not something this side renders: the desktop is
   * re-captured at the new size and the picture changes shape. That is what makes text legible
   * on a phone -- a 2560-wide desktop on a 360pt screen is a sixth of a pixel per point.
   *
   * A List rather than a column of rows, because a peer can offer a dozen of them and the sheet
   * is shorter than its contents.
   */
  @Builder
  private buildResolutionSheet() {
    Column({ space: 0 }) {
      ForEach(this.resolutions, (size: PeerResolution, sizeIndex: number) => {
          Row({ space: $r('app.float.space_md') }) {
            Text(size.width.toString() + ' x ' + size.height.toString())
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.text_body'))
              .layoutWeight(1)
              .onClick(() => {
                this.chooseResolution(size);
              })
            Radio({
              value: size.width.toString() + 'x' + size.height.toString(),
              group: 'session-resolution'
            })
              .checked(this.isCurrentResolution(size))
              .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
              .onChange((isChecked: boolean) => {
                if (isChecked) {
                  this.chooseResolution(size);
                }
              })
          }
          .width('100%')
          .height($r('app.float.row_height'))
          .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
          if (sizeIndex < this.resolutions.length - 1) {
            Divider()
              .strokeWidth(0.5)
              .color($r('app.color.divider'))
              .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
          }
      }, (size: PeerResolution) => size.width.toString() + 'x' + size.height.toString())
    }
    .width('100%')
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_card'))
  }

  /** The size the display is at, as the row that opens the chooser reads it. */
  private resolutionLabel(): ResourceStr {
    const display = this.currentDisplaySize();
    return display === undefined
      ? $r('app.string.session_resolution')
      : display.width.toString() + ' x ' + display.height.toString();
  }

  /** The display's size as a row's value; empty while the peer has not said. */
  private resolutionValue(): ResourceStr {
    const display = this.currentDisplaySize();
    return display === undefined ? '' : display.width.toString() + ' x ' + display.height.toString();
  }

  /** Whether this is the size the display being shown is already at. */
  private isCurrentResolution(size: PeerResolution): boolean {
    const display = this.currentDisplaySize();
    return display !== undefined && display.width === size.width
      && display.height === size.height;
  }

  /** The size the display being shown is at, if the peer named one. */
  private currentDisplaySize(): PeerDisplay | undefined {
    return this.displays.length > this.currentDisplay ? this.displays[this.currentDisplay] : undefined;
  }

  /**
   * Ask the peer to change the size of the display being shown.
   *
   * The sheet closes first: the peer re-captures and the picture goes black for a moment, and a
   * sheet sitting over that reads as the request having failed.
   */
  private chooseResolution(size: PeerResolution): void {
    changeResolution(this.sessionId, this.currentDisplay, size.width, size.height);
    ConfigManager.getInstance().setSessionDefault(DEFAULT_RESOLUTION_KEY,
      size.width.toString() + 'x' + size.height.toString()).catch((e: Object) => {
      AppLog.w(TAG, 'could not save the resolution default: %{public}s', messageOf(e));
    });
    this.closeSheet();
    this.showChrome();
  }

  /**
   * 操作: the commands, grouped by what they act on.
   *
   * A flat list of nine equal rows is unreadable at a glance: which ones talk to the peer's input,
   * which ones change the picture, and which ones act on the machine itself are three different
   * questions. Sections say so, and the two rows that open another panel carry the platform's
   * chevron instead of looking like commands.
   */
  @Builder
  private buildOpsSheet() {
    this.buildPanel([
      {
        title: $r('app.string.session_panel_input'),
        rows: [
          {
            key: 'ctrl-alt-del', icon: $r('sys.symbol.keyboard_badge_combination'),
            label: $r('app.string.session_shortcut_ctrl_alt_del'),
            action: () => {
              sendCtrlAltDel(this.sessionId);
              this.closeSheet();
            }
          },
          {
            key: 'screenshot', icon: $r('sys.symbol.camera'),
            label: $r('app.string.action_screenshot'),
            action: () => {
              const sent = takeScreenshot(this.sessionId, this.currentDisplay);
              promptAction.showToast({
                message: sent
                  ? $r('app.string.action_screenshot_requested')
                  : $r('app.string.action_screenshot_failed')
              });
              this.closeSheet();
            }
          },
          {
            // A paste row rather than a plain command: the read has to happen inside the security
            // control's tap, which is what replaces the restricted READ_PASTEBOARD permission.
            key: 'send-clipboard', icon: $r('sys.symbol.doc_plaintext'), paste: true,
            label: $r('app.string.action_send_clipboard'),
            action: () => {
              this.sendLocalClipboard();
            }
          },
          {
            key: 'note', icon: $r('sys.symbol.square_and_pencil'),
            label: $r('app.string.action_note'),
            action: () => {
              this.noteText = '';
              this.openSheet('note');
            }
          },
          {
            key: 'fingerprint', icon: $r('sys.symbol.doc_plaintext'),
            label: $r('app.string.action_copy_fingerprint'),
            action: () => {
              if (this.fingerprint.length === 0) {
                promptAction.showToast({ message: $r('app.string.action_fingerprint_unavailable') });
                this.closeSheet();
                return;
              }
              ClipboardBridge.getInstance().setText(this.fingerprint).then((ok: boolean) => {
                if (!ok) {
                  AppLog.w(TAG, 'could not copy the fingerprint');
                  promptAction.showToast({ message: $r('app.string.action_fingerprint_copy_failed') });
                } else {
                  promptAction.showToast({ message: $r('app.string.action_fingerprint_copied') });
                }
              });
              this.closeSheet();
            }
          }
        ]
      },
      {
        title: $r('app.string.session_panel_picture'),
        rows: [
          {
            key: 'refresh', icon: $r('sys.symbol.arrow_clockwise'),
            label: $r('app.string.action_refresh'),
            action: () => {
              refreshVideo(this.sessionId, this.currentDisplay);
              this.closeSheet();
            }
          },
          {
            key: 'reset-view', icon: $r('sys.symbol.arrow_up_left_and_arrow_down_right'),
            label: $r('app.string.action_reset_view'),
            action: () => {
              this.chooseDisplayMode(DISPLAY_FIT);
              this.closeSheet();
            }
          },
          {
            key: 'quality', icon: $r('sys.symbol.camera'),
            label: $r('app.string.session_quality'),
            value: this.qualityLabel(),
            opens: () => {
              this.pushPanel('quality');
            }
          },
          {
            key: 'resolution', icon: $r('sys.symbol.display'),
            label: $r('app.string.session_resolution'),
            value: this.resolutionValue(),
            opens: () => {
              this.pushPanel('resolution');
            }
          }
        ]
      },
      {
        title: $r('app.string.session_panel_device'),
        rows: [
          {
            key: 'lock', icon: $r('sys.symbol.lock'),
            label: $r('app.string.action_lock_screen'),
            action: () => {
              lockRemoteScreen(this.sessionId);
              this.closeSheet();
            }
          },
          {
            key: 'restart', icon: $r('sys.symbol.arrow_counterclockwise'),
            label: $r('app.string.action_restart_peer'),
            action: () => {
              // The native confirmation, because restarting a peer takes it away from whoever is
              // sitting at it and nothing on this side can undo that.
              AlertDialog.show({
                title: $r('app.string.action_restart_peer'),
                message: $r('app.string.action_restart_confirm'),
                primaryButton: {
                  value: $r('app.string.common_cancel'),
                  action: () => {}
                },
                secondaryButton: {
                  value: $r('app.string.common_confirm'),
                  action: () => {
                    restartRemoteDevice(this.sessionId);
                  }
                },
                cancel: () => {}
              });
              this.closeSheet();
            }
          }
        ]
      },
      {
        title: $r('app.string.session_panel_session'),
        rows: [
          {
            key: 'options', icon: $r('sys.symbol.gearshape'),
            label: $r('app.string.session_options'),
            opens: () => {
              this.openOptionsSheet();
            }
          }
        ]
      }
    ])
  }

  /** 键鼠: pointer mode as a single choice, plus the cursor / wheel / key switches. */
  @Builder
  private buildInputSheet() {
    this.buildPointerModeChoices()
    this.buildPanel([
      {
        title: $r('app.string.session_panel_cursor'),
        rows: [
          {
            key: OPTION_SHOW_REMOTE_CURSOR, icon: $r('sys.symbol.eye'),
            label: $r('app.string.option_show_remote_cursor'),
            hint: this.trackpad
              ? undefined
              : $r('app.string.pointer_touch_cursor_hidden'),
            on: this.showRemoteCursor,
            action: () => {
              this.setInputOption(OPTION_SHOW_REMOTE_CURSOR, !this.showRemoteCursor);
            }
          },
          {
            key: 'zoom-cursor', icon: $r('sys.symbol.magnifyingglass'),
            label: $r('app.string.option_zoom_cursor'),
            on: this.zoomCursor,
            action: () => {
              this.setInputOption('zoom-cursor', !this.zoomCursor);
            }
          }
        ]
      },
      {
        title: $r('app.string.session_panel_wheel_buttons'),
        rows: [
          {
            key: 'reverse-mouse-wheel', icon: $r('sys.symbol.repeat'),
            label: $r('app.string.option_reverse_wheel'),
            on: this.reverseWheel,
            action: () => {
              this.setInputOption('reverse-mouse-wheel', !this.reverseWheel);
            }
          },
          {
            key: 'swap-left-right-mouse', icon: $r('sys.symbol.arrow_left_arrow_right'),
            label: $r('app.string.option_swap_mouse'),
            on: this.swapMouseButtons,
            action: () => {
              this.setInputOption('swap-left-right-mouse', !this.swapMouseButtons);
            }
          }
        ]
      },
      {
        title: $r('app.string.session_panel_input'),
        rows: [
          {
            key: 'keyboard', icon: $r('sys.symbol.keyboard'),
            label: $r('app.string.session_keyboard_show'),
            on: this.keyboardOpen,
            action: () => {
              this.closeSheet();
              this.toggleKeyboard();
            }
          },
          {
            key: 'gestures', icon: $r('sys.symbol.hand_tap'),
            label: $r('app.string.session_gesture_hint_title'),
            action: () => {
              // The guide is shown on its own the first time a session gets a picture; this repeats
              // it on demand. Dismissing it does not touch the stored flag.
              this.closeSheet();
              this.gestureGuide = true;
            }
          }
        ]
      }
    ])
  }

  /**
   * Pointer mode as the platform's own Radio buttons.
   *
   * These rows are built directly here instead of going through buildPanel(): that helper takes a
   * value array, and an @Builder's by-value parameter does not re-evaluate when @Local state
   * changes, so the old checkmark stayed on the first row after a tap. Reading this.trackpad
   * directly on the Radio nodes gives each node its own dependency on the state.
   */
  @Builder
  private buildPointerModeChoices() {
    Column({ space: 0 }) {
      Text($r('app.string.settings_default_pointer'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({
          left: $r('app.float.space_xs'),
          top: $r('app.float.space_md'),
          bottom: $r('app.float.space_xs')
        })
      Column({ space: 0 }) {
        Row({ space: $r('app.float.space_md') }) {
          Radio({ value: 'trackpad', group: 'session-pointer-mode' })
            .checked(this.trackpad)
            .radioStyle({
              checkedBackgroundColor: $r('app.color.brand')
            })
            .onChange((isChecked: boolean) => {
              if (isChecked) {
                this.setPointerMode(true);
              }
            })
          Column({ space: $r('app.float.space_xxs') }) {
            Text($r('app.string.pointer_trackpad'))
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.text_title'))
            Text($r('app.string.pointer_trackpad_desc'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_secondary'))
              .maxLines(2)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({
          left: $r('app.float.space_md'), right: $r('app.float.space_md'),
          top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs')
        })
        .onClick(() => {
          this.setPointerMode(true);
        })
        Divider()
          .strokeWidth(0.5)
          .color($r('app.color.divider'))
          .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        Row({ space: $r('app.float.space_md') }) {
          Radio({ value: 'touchscreen', group: 'session-pointer-mode' })
            .checked(!this.trackpad)
            .radioStyle({
              checkedBackgroundColor: $r('app.color.brand')
            })
            .onChange((isChecked: boolean) => {
              if (isChecked) {
                this.setPointerMode(false);
              }
            })
          Column({ space: $r('app.float.space_xxs') }) {
            Text($r('app.string.pointer_touch'))
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.text_title'))
            Text($r('app.string.pointer_touch_desc'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_secondary'))
              .maxLines(2)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({
          left: $r('app.float.space_md'), right: $r('app.float.space_md'),
          top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs')
        })
        .onClick(() => {
          this.setPointerMode(false);
        })
      }
      .width('100%')
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
    }
    .width('100%')
    .padding({ bottom: $r('app.float.space_sm') })
  }

  /** 互动: everything that moves something between the two devices. */
  @Builder
  private buildInteractSheet() {
    this.buildPanel([
      {
        title: $r('app.string.session_panel_collab'),
        rows: [
          {
            key: 'files', icon: $r('sys.symbol.folder'),
            label: $r('app.string.files_title'),
            action: () => {
              this.closeSheet();
              this.onFileTransfer();
            }
          },
          {
            key: 'paste-keys', icon: $r('sys.symbol.doc_text'),
            label: $r('app.string.action_paste_keystrokes'),
            action: () => {
              this.sendClipboardAsKeystrokes();
              this.closeSheet();
            }
          },
          {
            key: 'sides', icon: $r('sys.symbol.repeat'),
            label: $r('app.string.action_switch_sides'),
            action: () => {
              // Confirmed first: it hands control of this device to the peer, which is not something
              // to do by mistaking a row for another one.
              AlertDialog.show({
                title: $r('app.string.action_switch_sides'),
                message: $r('app.string.action_switch_sides_confirm'),
                primaryButton: {
                  value: $r('app.string.common_cancel'),
                  action: () => {}
                },
                secondaryButton: {
                  value: $r('app.string.common_confirm'),
                  action: () => {
                    switchSides(this.sessionId);
                  }
                },
                cancel: () => {}
              });
              this.closeSheet();
            }
          }
        ]
      }
    ])
  }

  /** 屏幕: how the picture is fitted, shaped and encoded. */
  @Builder
  private buildScreenSheet() {
    Column({ space: $r('app.float.space_sm') }) {
      // A peer with more than one monitor gets the chooser first: which screen is being shown is the
      // most fundamental choice on this panel, and it applies before any fitting does.
      if (this.displays.length > 1) {
        this.buildDisplayChooser()
      }

      this.buildDisplayModeChoices()
      this.buildPanel([
        {
          title: $r('app.string.session_panel_encoding'),
          rows: [
            {
              key: 'quality', icon: $r('sys.symbol.camera'),
              label: $r('app.string.session_quality'),
              value: this.qualityLabel(),
              opens: () => {
                this.pushPanel('quality');
              }
            },
            {
              key: 'resolution', icon: $r('sys.symbol.display'),
              label: $r('app.string.session_resolution'),
              value: this.resolutionValue(),
              opens: () => {
                this.pushPanel('resolution');
              }
            }
          ]
        },
        {
          title: $r('app.string.session_panel_window'),
          rows: [
            {
              key: 'fullscreen', icon: $r('sys.symbol.arrow_clockwise'),
              label: $r('app.string.display_fullscreen'),
              on: this.fullscreen,
              action: () => {
                this.fullscreen = !this.fullscreen;
                this.applyFullscreen();
              }
            }
          ]
        }
      ])
      this.buildOrientationChoices()
    }
    .width('100%')
  }

  /** Landscape / portrait as one Radio group, like the pointer mode choices. */
  @Builder
  private buildOrientationChoices() {
    Column({ space: 0 }) {
      Text($r('app.string.session_panel_orientation'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({
          left: $r('app.float.space_xs'),
          top: $r('app.float.space_md'),
          bottom: $r('app.float.space_xs')
        })
      Column({ space: 0 }) {
        Row({ space: $r('app.float.space_md') }) {
          Text($r('app.string.display_landscape'))
            .fontSize($r('app.float.font_body'))
            .fontColor($r('app.color.text_body'))
            .layoutWeight(1)
          Radio({ value: 'landscape', group: 'session-orientation' })
            .checked(this.landspace)
            .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
            .onChange((isChecked: boolean) => {
              if (isChecked && !this.landspace) {
                this.setOrientation(true);
              }
            })
        }
        .width('100%')
        .height($r('app.float.row_height'))
        .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        .onClick(() => {
          this.setOrientation(true);
        })
        Divider()
          .strokeWidth(0.5)
          .color($r('app.color.divider'))
          .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        Row({ space: $r('app.float.space_md') }) {
          Text($r('app.string.display_portrait'))
            .fontSize($r('app.float.font_body'))
            .fontColor($r('app.color.text_body'))
            .layoutWeight(1)
          Radio({ value: 'portrait', group: 'session-orientation' })
            .checked(!this.landspace)
            .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
            .onChange((isChecked: boolean) => {
              if (isChecked && this.landspace) {
                this.setOrientation(false);
              }
            })
        }
        .width('100%')
        .height($r('app.float.row_height'))
        .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        .onClick(() => {
          this.setOrientation(false);
        })
      }
      .width('100%')
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
    }
    .width('100%')
    .padding({ bottom: $r('app.float.space_sm') })
  }

  /** Switch between landscape and portrait, and remember the choice for the next session. */
  private setOrientation(landscape: boolean): void {
    if (this.landspace === landscape) {
      return;
    }
    this.landspace = landscape;
    this.applyOrientation();
    ConfigManager.getInstance().setSessionDefault(DEFAULT_ORIENTATION_KEY,
      landscape ? 'landscape' : 'portrait').catch((e: Object) => {
      AppLog.w(TAG, 'could not save the orientation default: %{public}s', messageOf(e));
    });
  }

  /** One fit choice, using the platform Radio rather than a hand-drawn tick. */
  @Builder
  private buildDisplayModeOption(icon: Resource, label: ResourceStr, value: number) {
    Row({ space: $r('app.float.space_md') }) {
      Row({ space: $r('app.float.space_md') }) {
        SymbolGlyph(icon)
          .fontSize($r('app.float.font_subtitle'))
          .fontColor([$r('app.color.text_body')])
        Text(label)
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.text_body'))
          .layoutWeight(1)
      }
      .layoutWeight(1)
      .onClick(() => {
        this.activateDisplayMode(value);
      })
      Radio({ value: value.toString(), group: 'session-display-mode' })
        .checked(this.displayMode === value)
        .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
        .onChange((isChecked: boolean) => {
          if (isChecked) {
            this.activateDisplayMode(value);
          }
        })
    }
    .width('100%')
    .height($r('app.float.row_height'))
    .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
  }

  /** Pick a fit; choosing the custom one also opens its scale panel. */
  private activateDisplayMode(mode: number): void {
    this.chooseDisplayMode(mode);
    if (mode === DISPLAY_CUSTOM) {
      this.pushPanel('scale');
    }
  }

  /** The fit choices as one Radio group, above the rest of the screen panel. */
  @Builder
  private buildDisplayModeChoices() {
    Column({ space: 0 }) {
      Text($r('app.string.session_panel_fit'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({
          left: $r('app.float.space_xs'),
          top: $r('app.float.space_md'),
          bottom: $r('app.float.space_xs')
        })
      Column({ space: 0 }) {
        this.buildDisplayModeOption($r('sys.symbol.rectangle_on_rectangle'),
          $r('app.string.display_fit'), DISPLAY_FIT)
        Divider()
          .strokeWidth(0.5)
          .color($r('app.color.divider'))
          .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        this.buildDisplayModeOption($r('sys.symbol.rectangle_split_2x1'),
          $r('app.string.display_fill'), DISPLAY_FILL)
        Divider()
          .strokeWidth(0.5)
          .color($r('app.color.divider'))
          .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        this.buildDisplayModeOption($r('sys.symbol.square_grid_2x2'),
          $r('app.string.display_original'), DISPLAY_ORIGINAL)
        Divider()
          .strokeWidth(0.5)
          .color($r('app.color.divider'))
          .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        this.buildDisplayModeOption($r('sys.symbol.arrow_up_left_and_arrow_down_right'),
          $r('app.string.display_custom'), DISPLAY_CUSTOM)
      }
      .width('100%')
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
    }
    .width('100%')
    .padding({ bottom: $r('app.float.space_sm') })
  }

  /** One quality choice, using the platform Radio rather than a hand-drawn tick. */
  @Builder
  private buildQualityOption(label: ResourceStr, value: string) {
    Row({ space: $r('app.float.space_md') }) {
      Text(label)
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.text_body'))
        .layoutWeight(1)
      Radio({ value: value, group: 'session-quality' })
        .checked(this.imageQuality === value)
        .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
        .onChange((isChecked: boolean) => {
          if (isChecked) {
            this.chooseQuality(value);
          }
        })
    }
    .width('100%')
    .height($r('app.float.row_height'))
    .padding({ left: 16, right: 16 })
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_control'))
    .onClick(() => {
      if (this.imageQuality !== value) {
        this.chooseQuality(value);
      }
    })
  }

  /**
   * The peer-side options, read from the core when this opens.
   *
   * A List rather than a Column of rows. There are fourteen of them, and a Column does not scroll:
   * on a phone the sheet is shorter than its contents, so the options below the fold were simply
   * unreachable. The platform's list scrolls and recycles, and it is what a settings list is built
   * from anyway.
   */
  @Builder
  private buildOptionsSheet() {
    List() {

      ForEach(this.options, (option: SessionOption) => {
        ListItem() {
          Row() {
            Text(option.label)
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.text_body'))
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.optionState(option.name) })
              .onChange((isOn: boolean) => {
                // The wheel is the one option here that is not a session toggle; it has a setter of
                // its own, and the toggle would have changed only this side's config.
                if (option.name === 'reverse-mouse-wheel') {
                  setReverseMouseWheel(this.sessionId, isOn);
                  return;
                }
                // The core's is a toggle, so it is flipped only when it is not already what the
                // switch now shows; flipping it unconditionally would invert it on every rebuild.
                if (this.optionState(option.name) !== isOn) {
                  toggleOption(this.sessionId, option.name);
                }
                if (option.name === 'view-only') {
                  this.viewOnly = isOn;
                }
              })
          }
          .width('100%')
          .height($r('app.float.row_height'))
          // The same card as the command panels: this is a list of settings, and a setting with a
          // switch on it reads as one row when it has a surface of its own.
          .padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.bg_card'))
          .borderRadius($r('app.float.radius_control'))
          .margin({ bottom: $r('app.float.space_sm') })
        }
      }, (option: SessionOption) => option.name)

      // The codec, moved here from the bar's menu.
      //
      // It is a session setting like the rest of this sheet, and in the menu it was five rows that
      // pushed the two commands after it off the top of the screen. A list that scrolls is what
      // this sheet already is.
      //
      // Drawn only when the peer offered alternatives: with none, "auto" is the only choice and a
      // row holding one option is not a choice.
      if (this.codecs.length > 0) {
        ListItem() {
          Text($r('app.string.session_codec'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding({ left: 16, right: 16, top: $r('app.float.space_md'), bottom: $r('app.float.space_xs') })
        }
        ListItem() {
          Row() {
            Text($r('app.string.codec_auto'))
              .fontSize($r('app.float.font_body'))
              .fontColor(this.codec === 'auto' ? $r('app.color.brand_text') : $r('app.color.text_body'))
              .layoutWeight(1)
              .onClick(() => {
                this.chooseCodec('auto');
              })
            Radio({ value: 'auto', group: 'session-codec' })
              .checked(this.codec === 'auto')
              .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
              .onChange((isChecked: boolean) => {
                if (isChecked) {
                  this.chooseCodec('auto');
                }
              })
          }
          .width('100%')
          .height($r('app.float.row_height'))
          .padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.bg_card'))
          .borderRadius($r('app.float.radius_control'))
          .margin({ bottom: $r('app.float.space_sm') })
        }
        ForEach(this.codecs, (name: string) => {
          ListItem() {
            Row() {
              Text(this.codecLabelOf(name))
                .fontSize($r('app.float.font_body'))
                .fontColor(this.codec === name ? $r('app.color.brand_text') : $r('app.color.text_body'))
                .layoutWeight(1)
                .onClick(() => {
                  this.chooseCodec(name);
                })
              Radio({ value: name, group: 'session-codec' })
                .checked(this.codec === name)
                .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
                .onChange((isChecked: boolean) => {
                  if (isChecked) {
                    this.chooseCodec(name);
                  }
                })
            }
            .width('100%')
            .height($r('app.float.row_height'))
            .padding({ left: 16, right: 16 })
            .backgroundColor($r('app.color.bg_card'))
            .borderRadius($r('app.float.radius_control'))
            .margin({ bottom: $r('app.float.space_sm') })
          }
        }, (name: string) => 'codec-' + name)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16 })
    .scrollBar(BarState.Auto)
  }

  /** Choose a codec from the options sheet, and close it. */
  private chooseCodec(name: string): void {
    this.codec = name;
    setCodecPreference(this.sessionId, name);
    ConfigManager.getInstance().setSessionDefault(DEFAULT_CODEC_KEY, name).catch((e: Object) => {
      AppLog.w(TAG, 'could not save the codec default: %{public}s', messageOf(e));
    });
    this.closeSheet();
  }

  /** A codec as a user reads it. */
  private codecLabelOf(name: string): Resource {
    switch (name) {
      case 'h264': return $r('app.string.codec_h264');
      case 'h265': return $r('app.string.codec_h265');
      case 'vp8': return $r('app.string.codec_vp8');
      case 'av1': return $r('app.string.codec_av1');
      default: return $r('app.string.codec_auto');
    }
  }

  /**
   * The on-screen keyboard.
   *
   * A soft keyboard covers the bottom half of the screen, so the panel sits above it and keeps to
   * the keys that a soft keyboard has no way to send.
   */
  @Builder
  private buildKeyboardPanel() {
    Column({ space: $r('app.float.space_sm') }) {
      // The typing field, at zero size.
      //
      // It exists only to summon the system keyboard: typing happens there, and every committed
      // character is forwarded by the handlers below. A visible field took a quarter of the screen
      // to show text the user can already see on the keyboard above them; the upstream mobile
      // client does the same thing with a 0x0 box for the same reason.
      //
      // It still has to be present and laid out, so it is a real TextInput with a size of zero
      // rather than a hidden one -- ArkUI does not raise the keyboard for a field it is not
      // laying out.
      TextInput({ text: this.typed })
        .width(0)
        .height(0)
        .opacity(0)
        // No `defaultFocus`: taking focus the moment the panel is built raised the keyboard while
        // the panel was still being laid out, and the panel then vanished. Focus is asked for once
        // the panel is on screen; see focusKeyboardField.
        .key(KEYBOARD_FIELD_KEY)
        // `typed` is kept so the field's contents survive a rebuild; nothing is read back from it
        // except through the two handlers below.
        .onChange((value: string, previewText?: PreviewText) => {
          // Committed text changes that never produced an insert event -- voice input, IME paste,
          // whole-field replacement -- are forwarded here by diffing against the last synced value.
          this.onFieldChanged(value, previewText);
        })
        // The only paths that send: a committed insertion and a committed deletion.
        .onWillInsert((info: InsertValue) => {
          const ok = this.onCommittedInsert(info.insertValue);
          // A committed insert has been forwarded itself; the onChange that follows is its echo
          // and must not be sent a second time.
          if (ok) {
            this.pendingInsert = true;
          }
          return ok;
        })
        .onWillDelete((info: DeleteValue) => {
          this.onCommittedDelete(info);
          this.pendingDelete = true;
          return true;
        })
        .onSubmit(() => {
          this.sendSpecialKey('VK_RETURN');
          this.typed = '';
          this.lastSyncedField = '';
        })

    }
    .width('100%')
    // No surface, no height, nothing above the keyboard.
    //
    // The modifiers and the extra keys used to sit in a row here, and before that three rows. Every
    // version of it took picture from the desktop the keyboard exists to type into, for controls
    // used a fraction as often as the keys themselves. They live in the 按键 sheet now (opened by
    // the small chip the page draws while typing), and this builder is only the field that summons
    // the system keyboard.
    .height(0)
  }

  private modifierOn(label: string): boolean {
    if (label === 'Ctrl') {
      return this.modCtrl;
    }
    if (label === 'Alt') {
      return this.modAlt;
    }
    if (label === 'Win') {
      return this.modCmd;
    }
    return this.modShift;
  }

  private toggleModifier(label: string): void {
    if (label === 'Ctrl') {
      this.modCtrl = !this.modCtrl;
    } else if (label === 'Alt') {
      this.modAlt = !this.modAlt;
    } else if (label === 'Win') {
      this.modCmd = !this.modCmd;
    } else {
      this.modShift = !this.modShift;
    }
    this.showChrome();
  }

  /** The key's name as a user reads it, rather than the core's identifier. */
  private keyLabel(name: string): string {
    switch (name) {
      case 'VK_ESCAPE': return 'Esc';
      case 'VK_TAB': return 'Tab';
      case 'VK_LEFT': return '←';
      case 'VK_RIGHT': return '→';
      case 'VK_UP': return '↑';
      case 'VK_DOWN': return '↓';
      case 'VK_HOME': return 'Home';
      case 'VK_END': return 'End';
      case 'VK_DELETE': return 'Del';
      case 'VK_RETURN': return 'Enter';
      case 'VK_BACK': return '⌫';
      default: return name;
    }
  }

}
