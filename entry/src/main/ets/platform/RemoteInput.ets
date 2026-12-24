/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import {
  DisplaySize, DISPLAY_FILL, DISPLAY_ORIGINAL, DISPLAY_CUSTOM,
  getDisplaySize, sendMouse, inputKey, inputString, debugLog
} from './RustDeskBridge';

/**
 * Turns touch gestures on the surface into the core's input messages.
 *
 * The message shapes are the core's own contract and are all strings, which is easy to get
 * subtly wrong from several call sites -- `session_send_mouse` in src/flutter_ffi.rs documents
 * them -- so they are built here and nowhere else.
 *
 * ### Coordinate spaces
 *
 * Mouse events carry positions in the *peer's* pixels, not the surface's. A touch lands in
 * surface pixels, so it is scaled by `displaySize / surfaceSize` before being sent. Without that
 * the pointer lands in the wrong place whenever the two differ, which is almost always: a phone
 * surface is not the shape of a desktop.
 *
 * The scale factor is recomputed on each gesture rather than cached, because the surface is
 * re-laid out on rotation and on a fold, and a stale factor would misplace every touch after it.
 */

/** Which mouse buttons the core accepts, by the name it expects. */
export enum RemoteButton {
  Left = 'left',
  Right = 'right',
  Wheel = 'wheel'
}

/** A pointer position in the peer's pixels. */
export interface RemotePoint {
  x: number;
  y: number
}

/**
 * The core's mouse message shape.
 *
 * Declared as an interface because ArkTS requires an object literal to correspond to a named type;
 * every field is a string, including the numbers, because that is what the core parses.
 */
interface MouseMessage {
  type: string;
  x?: string;
  y?: string;
  buttons?: string;
  ctrl?: string;
  shift?: string;
  alt?: string;
  command?: string;
}

/** Modifier state, as held during the current gesture. */
export interface Modifiers {
  ctrl: boolean;
  shift: boolean;
  alt: boolean;
  command: boolean;
}

export function noModifiers(): Modifiers {
  return { ctrl: false, shift: false, alt: false, command: false };
}

/**
 * The rect the desktop occupies inside a surface of this size.
 *
 * The renderer has four ways of fitting the peer's desktop into the surface -- fit, fill, one to
 * one, and a scale the user chose -- and this has to produce the same rect for all four. It used to
 * compute only the fit rect, which meant that as soon as anything else was in force (a pinch, or
 * "fill" from the display panel) the picture was drawn at one scale and touches were mapped through
 * another: every tap after a pinch landed somewhere other than where it was aimed.
 *
 * The renderer works this out in the buffer's own pixels and this in the component's vp. The two
 * agree because both rectangles have the same shape, which is why nothing here needs a pixel
 * density.
 */
export interface DesktopRect {
  x: number;
  y: number;
  w: number;
  h: number;
}

/**
 * How many surface vp one desktop pixel covers, for the display mode in force.
 *
 * The same choice the renderer makes: fit takes the smaller of the two ratios, fill the larger, one
 * to one is 1, and custom is the percentage the user asked for.
 *
 * `pxToVp` converts a surface **pixel** into a vp, which is the unit this function answers in.
 * Passing 1 (the default) means the caller is already working in surface pixels, which is true when
 * both inputs came from the surface: a ratio of two pixel measurements needs no conversion. The
 * touch and cursor paths hand in vp-sized areas instead, so they pass the real factor.
 */
export function desktopScale(surfaceWidth: number, surfaceHeight: number, display: DisplaySize,
                             mode: number, customScale: number, pxToVp: number = 1): number {
  if (display.width <= 0 || display.height <= 0 || surfaceWidth <= 0 || surfaceHeight <= 0) {
    return 0;
  }
  const width = surfaceWidth / display.width;
  const height = surfaceHeight / display.height;
  if (mode === DISPLAY_FILL) {
    return Math.max(width, height);
  }
  if (mode === DISPLAY_ORIGINAL) {
    // One desktop pixel to one surface pixel -- the renderer's own definition, from surface.rs:
    // `DisplayMode::Original => 1.0` on a surface-pixel scale.
    //
    // In vp that is `pxToVp`, not 1: on this tablet one frame pixel is 0.31 vp. Returning a bare 1
    // said "one desktop pixel covers one vp", which drew the picture at 1/pxToVp of its size and
    // put every touch pxToVp too far out -- right only on a display whose density is 1.
    //
    // When the caller is already in surface pixels (`pxToVp` left at 1) this is also correct: the
    // ratio it wants is one surface pixel per desktop pixel, which 1 expresses exactly.
    return pxToVp;
  }
  if (mode === DISPLAY_CUSTOM) {
    // The custom scale is a percentage of the picture's own pixels -- the renderer converts each
    // frame pixel into that many of its own. This function answers in the local coordinate space,
    // which is vp, so the two are not the same number: on this tablet one frame pixel is 0.31 vp.
    // Returning the percentage unconverted drew the picture at a third of its size and put the
    // pointer in the wrong place by the same factor, after any pinch.
    return (customScale / 100) * pxToVp;
  }
  return Math.min(width, height);
}

export function desktopRect(surfaceWidth: number, surfaceHeight: number, display: DisplaySize,
                            mode: number, customScale: number, pxToVp: number = 1,
                            panX: number = 0, panY: number = 0): DesktopRect {
  const scale = desktopScale(surfaceWidth, surfaceHeight, display, mode, customScale, pxToVp);
  const w = display.width * scale;
  const h = display.height * scale;
  return {
    x: (surfaceWidth - w) / 2 + panX,
    y: (surfaceHeight - h) / 2 + panY,
    w: w,
    h: h
  };
}

/**
 * Map a point on the surface to the peer's coordinate space.
 *
 * The bars are discarded rather than scaled through: a touch in the black margin beside the
 * desktop is outside the picture, so it is clamped to the nearest edge instead of being stretched
 * across the desktop to wherever the ratio happened to put it.
 *
 * Clamped to the display: a drag can leave the surface, and a negative or out-of-range position
 * would move the peer's pointer somewhere the user cannot see.
 */
export function toRemotePoint(x: number, y: number, rect: DesktopRect,
                              display: DisplaySize | undefined): RemotePoint | null {
  if (!display || display.width === 0 || display.height === 0) {
    return null;
  }
  if (rect.w <= 0 || rect.h <= 0) {
    return null;
  }
  const nx = (x - rect.x) / rect.w;
  const ny = (y - rect.y) / rect.h;
  const rx = Math.round(nx * (display.width - 1));
  const ry = Math.round(ny * (display.height - 1));
  return {
    x: Math.min(Math.max(rx, 0), display.width - 1),
    y: Math.min(Math.max(ry, 0), display.height - 1)
  };
}

/**
 * Map a distance travelled on the surface to a distance on the peer's desktop.
 *
 * The companion of toRemotePoint, and it has to use the same rectangle: a drag of so many vp
 * across the picture is worth however many remote pixels that many vp of the picture covers. One
 * over the rect, per axis, which is exactly what toRemotePoint applies going the other way.
 *
 * A fixed multiplier is not a substitute. It makes the same drag mean different things on a
 * different screen and at a different zoom, and in this mode the two sides only ever exchange
 * distances -- there is nothing later that can correct a wrong one.
 */
export function toRemoteDelta(dx: number, dy: number, rect: DesktopRect,
                              display: DisplaySize | undefined): RemotePoint {
  if (!display || display.width === 0 || display.height === 0 || rect.w <= 0 || rect.h <= 0) {
    return { x: dx, y: dy };
  }
  return {
    x: dx * (display.width / rect.w),
    y: dy * (display.height / rect.h)
  };
}

/** Attach the held modifiers, matching what the Flutter client does. */
function applyModifiers(msg: MouseMessage, mods: Modifiers): MouseMessage {
  if (mods.ctrl) { msg.ctrl = 'true'; }
  if (mods.shift) { msg.shift = 'true'; }
  if (mods.alt) { msg.alt = 'true'; }
  if (mods.command) { msg.command = 'true'; }
  return msg;
}

/**
 * Sends input to one session.
 *
 * Constructed per session page and used only while the session is live, so it holds no state that
 * could outlive the connection it belongs to.
 */
export class RemoteInput {
  private sessionId: string;
  /** The button currently held, if any, so a move reports the same button as its press. */
  private heldButton: string = '';

  constructor(sessionId: string) {
    this.sessionId = sessionId;
  }

  /** The peer's display size, or undefined until the peer announces it. */
  displaySize(): DisplaySize | undefined {
    try {
      // The native module answers `null` for "not announced yet", not `undefined`.
      //
      // Every caller on this side -- the page's settings poll, the surface, the pointer overlay --
      // tests `!== undefined`, so an absent size used to arrive as an object and the first read of
      // `.width` threw. One throw was enough to turn the whole settings poll into a failure, and
      // the page reported 核心状态读取失败 while the peer was only still asking for its password.
      // Normalised here, at the single door to the value.
      const size: DisplaySize | undefined = getDisplaySize(this.sessionId, 0);
      return size ? size : undefined;
    } catch (e) {
      return undefined;
    }
  }


  /**
   * Move the peer's pointer to a position.
   *
   * The trackpad mode goes through here too, with the position its own trace has reached: what
   * crosses the wire is where the pointer now is, not how far it went. A delta cannot work here --
   * the peer clamps at its own screen edge and the client's running total does not, so every delta
   * that was dropped stayed lost and the pointer walked further away the more it was moved.
   */
  move(point: RemotePoint, mods: Modifiers): void {
    const msg: MouseMessage = {
      type: 'mousemove',
      x: point.x.toString(),
      y: point.y.toString(),
      // The core expects the held button on a move so a drag is distinguishable from a hover.
      buttons: this.heldButton
    };
    this.send(applyModifiers(msg, mods));
  }

  /**
   * Press a button at the current position.
   *
   * The type is "down", which is the core's word for it. The Flutter client calls the same event
   * "mousedown" and translates it before it sends; this port took the Flutter name and sent it
   * straight through, and the core's parser answers anything it does not recognise with a move --
   * so every click went out as "pointer moved with the button held". The peer moved its cursor and
   * never saw a press or a release, which is a desktop that cannot be operated.
   */
  down(button: RemoteButton, mods: Modifiers): void {
    this.heldButton = button;
    this.send(applyModifiers({ type: 'down', buttons: button }, mods));
  }

  /** Release a button. */
  up(button: RemoteButton, mods: Modifiers): void {
    if (this.heldButton === button) {
      this.heldButton = '';
    }
    this.send(applyModifiers({ type: 'up', buttons: button }, mods));
  }

  /**
   * Release whatever is held.
   *
   * Called when a gesture is interrupted -- a cancellation, or the surface going away -- because
   * a button left down on the peer keeps it held there with no way to release it from this side.
   */
  releaseAll(mods: Modifiers): void {
    if (this.heldButton.length > 0) {
      this.up(this.heldButton as RemoteButton, mods);
    }
  }

  /**
   * Scroll. `ticksY` is positive for down, `ticksX` positive for right.
   *
   * Both axes, because the core's wheel message carries both and the peer uses `x` for horizontal
   * scrolling. Sending only `y` -- which this did -- meant a sideways drag scrolled vertically.
   * The touch layer picks the dominant axis, so that was every horizontal swipe.
   */
  wheel(ticksY: number, mods: Modifiers, ticksX: number = 0): void {
    const msg: MouseMessage = { type: 'wheel', y: ticksY.toString() };
    if (ticksX !== 0) {
      msg.x = ticksX.toString();
    }
    this.send(applyModifiers(msg, mods));
  }

  /**
   * Send a key by name.
   *
   * `press` sends a complete press and release in one message, which is what a soft keyboard
   * wants; it has no way to report a release separately.
   */
  key(name: string, press: boolean, mods: Modifiers): void {
    try {
      // `down` is the inverse of `press`: a press already carries its own release.
      inputKey(this.sessionId, name, !press, press, mods.alt, mods.ctrl, mods.shift, mods.command);
    } catch (e) {
      // Nothing useful to do: the session is gone or the name is unknown to the core.
    }
  }

  /**
   * Send typed text.
   *
   * Preferred over per-key messages: it is one message, and the peer receives the text rather
   * than a sequence of keys, so it does not depend on the peer's keyboard layout.
   */
  text(value: string): void {
    if (value.length === 0) {
      return;
    }
    try {
      inputString(this.sessionId, value);
    } catch (e) {
      // As above.
    }
  }

  private send(msg: MouseMessage): void {
    try {
      sendMouse(this.sessionId, JSON.stringify(msg));
    } catch (e) {
      // A dropped input event is not worth failing the session over; the next one will follow.
    }
  }
}
