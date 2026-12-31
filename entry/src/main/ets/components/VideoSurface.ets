/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppLog } from '../common/AppLog';
import { videoAttachAndStart, videoDetach, DisplaySize, debugLog,
  DISPLAY_FIT } from '../platform/RustDeskBridge';
import { RemoteInput, RemoteButton, Modifiers, noModifiers, DesktopRect, desktopRect, desktopScale,
  toRemotePoint, toRemoteDelta } from '../platform/RemoteInput';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;

/** The largest a pinch may grow the picture, in percent of one to one. */
const MAX_SCALE_PERCENT = 400;

const TAG = 'RustDeskVideo';

/** A tap moves the pointer less than this, in vp; more is treated as a drag. */
const TAP_SLOP_VP = 8;

/**
 * Minimum change of the two fingers' separation before a pinch starts.
 *
 * A two-finger scroll moves both fingers together; their distance only jitters by a few vp.
 * PinchGesture's default 5vp threshold is small enough that this jitter was recognised as a
 * zoom and took the touch stream away from scrolling. A real zoom moves the separation by at
 * least a fingertip's width, so this leaves pinch feel the same while scrolls stay scrolls.
 */
const PINCH_MIN_DISTANCE_VP = 24;
/** Two fingers whose distance changes by more than this ratio are pinching, not scrolling. */
/**
 * How far GestureEvent.scale must move from 1 before a recognised PinchGesture is treated as a
 * real zoom rather than a two-finger scroll. Scrolls keep the fingers a nearly constant distance
 * apart (scale ~1); a pinch changes it.
 */
const PINCH_SCALE_DEADBAND = 0.05;

/** How close together in time two taps must be to read as a double click. */
const DOUBLE_TAP_MS = 300;
/** A press held at least this long counts as a right click. */
const LONG_PRESS_MS = 500;
/**
 * How much the pointer moves per unit of finger travel in trackpad mode.
 *
 * Greater than one because the two scales have nothing to do with each other: a finger has a few
 * centimetres of glass and the desktop has thousands of pixels. This is the same reason a laptop
 * trackpad is not one to one.
 */
const TRACKPAD_SENSITIVITY = 2.0;

/**
 * How many remote pixels one vp of finger travel is worth.
 *
 * The inverse of the fit the picture is drawn with, per axis. Taken from the sibling port, which
 * scales a local delta by the remote rectangle over the painted one for exactly this reason.
 */
interface DeltaScale {
  x: number;
  y: number;
}

/**
 * How long a finger must rest without travelling before the left button goes down.
 *
 * Shorter than a long press, so a hold that turns into a drag does not instead come out as a right
 * click when it is released -- once the button is down the release only releases it.
 */
const HOLDDOWN_MS = 180;
/** Distance per scroll notch, in vp. */
const SCROLL_NOTCH_VP = 20;

/**
 * The remote desktop surface, with touch input.
 *
 * An XComponent rather than an Image: ArkUI's PixelMap cannot signal that its contents changed,
 * so mutating one does not redraw, and building a new one per frame would allocate
 * `width * height * 4` every time -- around 8 MB per frame at 1080p. A surface is a buffer the
 * compositor owns and we write into, and the frames go there straight from Rust without crossing
 * the N-API boundary. See flutter/ohos/native/src/surface.rs for the drawing side.
 *
 * ### Touch mapping
 *
 * Touch is translated into mouse input, which is what a remote desktop expects: there is no way
 * to reach a desktop's pointer and menus from a touchscreen without a mouse model. The gestures
 * are the usual ones for a remote desktop client --
 *
 *   one finger drag        move the pointer (and drag, if it started as a press)
 *   tap                    left click
 *   long press             right click (menus)
 *   two finger drag        scroll
 *
 * Positions are converted into the peer's pixel space by RemoteInput. That conversion is the
 * part that is easy to get wrong, so it lives there and is clamped to the display.
 */
/**
 * The XComponent's own surface lifecycle.
 *
 * The platform's way of saying when a surface exists, how big it is, and when it has gone. This
 * port used the component's onLoad and read the surface id out of the controller, which works
 * until the device rotates: the surface is then destroyed and made again, and onLoad is a
 * component callback that does not fire for that. The surface's own callbacks do, and
 * onSurfaceChanged carries the real pixel size -- the number the touch mapping needs, which no
 * layout callback on this component was reporting.
 */
class SurfaceLifecycle extends XComponentController {
  onCreated: (surfaceId: string) => void = () => {};
  onChanged: (surfaceId: string, width: number, height: number) => void = () => {};
  onDestroyed: () => void = () => {};

  onSurfaceCreated(surfaceId: string): void {
    this.onCreated(surfaceId);
  }

  onSurfaceChanged(surfaceId: string, rect: SurfaceRect): void {
    this.onChanged(surfaceId, rect.surfaceWidth, rect.surfaceHeight);
  }

  onSurfaceDestroyed(surfaceId: string): void {
    this.onDestroyed();
  }
}

@ComponentV2
export struct VideoSurface {
  /** The session to draw. Empty means "show nothing yet". */
  @Param sessionId: string = '';
  @Param display: number = 0;
  /**
   * How the renderer is fitting the desktop into the surface, and the scale it uses when the mode
   * is the custom one.
   *
   * Needed because the touch mapping has to undo exactly the fit the renderer applies. It used to
   * assume the fit mode, so after a pinch or with another mode chosen the picture and the mapping
   * disagreed and taps landed somewhere else.
   */
  @Param displayMode: number = 0;
  /**
   * The committed scale, as a percentage.
   *
   * Watched because a change means the renderer has been asked to draw at a new size: the stretched
   * preview has to come off in the same update, or the fresh render would be stretched as well.
   */
  @Param displayScale: number = 100;
  /**
   * Pan of the zoomed desktop, in vp: the same shift `desktopRect` adds for the pointer overlay.
   * Only meaningful in DISPLAY_CUSTOM (the renderer ignores it elsewhere).
   */
  @Param panX: number = 0;
  @Param panY: number = 0;
  /**
   * The peer's display size as the page last knew it, in the peer's pixels.
   *
   * A fallback for the very first input of a session: the peer announces its size a little after
   * the first frame, and the first slide can land before that. Without this the whole gesture was
   * swallowed until a settings poll had read the size -- the "first connection: trackpad pointer
   * does not move until something redraws the page" report.
   */
  @Param fallbackDisplayWidth: number = 0;
  @Param fallbackDisplayHeight: number = 0;
  /** The surface's own size in vp, reported so the page can place something over it. */
  @Event onAreaSize: (width: number, height: number) => void = () => {};
  /** A pinch started; the page records the scale it started from. */
  @Event onZoomStart: () => void = () => {};
  /** The scale the pinch has reached, in percent of one to one. */
  @Event onZoom: (percent: number) => void = () => {};
  @Event onZoomEnd: () => void = () => {};
  /** Called once per gesture when the pinch is already at its smallest. */
  @Event onZoomLimit: () => void = () => {};
  /** Three fingers tapped without travelling. */
  @Event onThreeFingerTap: () => void = () => {};
  /** Reported back so the page can show why there is no picture. */
  @Event onError: (message: string) => void = () => {};
  /** The peer's desktop size, once known, so the page can show it. */
  @Event onDisplaySize: (width: number, height: number) => void = () => {};
  /**
   * Whether input may be sent to the peer.
   *
   * False in view-only mode, where the session is meant to be watched and not driven. The peer
   * would refuse the events anyway once it has been told the session is view-only -- but only after
   * they have crossed the network, and a client that keeps sending them is a client whose user
   * cannot tell whether they are in control.
   */
  @Param inputAllowed: boolean = true;
  /**
   * Where the pointer now is, after this component moved it.
   *
   * Absolute coordinates for a direct touch, and a running position for the trackpad, which is why
   * it is one callback rather than one per mode.
   */
  @Event onPointerMoved: (x: number, y: number) => void = () => {};
  /** A finger has landed on the desktop. The page uses this to get its toolbar out of the way. */
  @Event onTouchStarted: () => void = () => {};
  /**
   * Bumped by the page whenever the peer has named the pointer's position.
   *
   * The peer reports where its cursor is at the start of a session and whenever it moves it by
   * itself; each of those is an oracle for the trace, and the trace should take it rather than
   * carry on from a guess.
   */
  @Param pointerRevision: number = 0;
  /** Bumped by the page when the session's picture first appears: drop any half-finished gesture state. */
  @Param newSessionRevision: number = 0;

  @Monitor('newSessionRevision')
  onNewSessionRevisionChanged(monitor: IMonitor): void {
    this.resetPointerTrace();
  }
  /**
   * Whether the position above is the peer's own or a guess.
   *
   * A trace may only start from a fact. The page has to draw something before the peer says
   * anything, and what it draws is the middle of the desktop -- fine to look at, and wrong as an
   * origin: everything after it is that far out, for the rest of the session, because both sides
   * only ever exchange deltas.
   */
  @Param pointerKnown: boolean = false;
  /** The revision the trace was last seeded from. */
  private seededRevision: number = -1;
  /** Where the pointer is known to be, so the trackpad can accumulate from somewhere real. */
  @Param pointerX: number = 0;
  @Param pointerY: number = 0;
  /** Whether the button was pressed by holding, rather than by a tap. */
  private heldDown: boolean = false;
  /** A pinch is in progress, so the raw touch stream is not a single-finger gesture. */
  /** The last three-finger touch, so a tap can be told from a slide. */
  private threeDownAtMs: number = 0;
  private threeMoved: boolean = false;
  private threeFingersHeld: boolean = false;
  /** A two-finger tap, which is the right button in mouse mode. */
  private twoHeld: boolean = false;
  private twoMoved: boolean = false;
  private twoDownAtMs: number = 0;
  private twoDownX: number = 0;
  private twoDownY: number = 0;
  /** When the previous tap ended, and where, so a second one can be read as a double click. */
  private lastTapAtMs: number = 0;
  private lastTapX: number = 0;
  private lastTapY: number = 0;
  /** Whether the finger has travelled at all since it landed. */
  private moved: boolean = false;
  /** Whether the finger has left the slop, which decides a drag from a press. */
  private movedFar: boolean = false;
  /** Set when a gesture started before the pointer's position was known, so it is not completed. */
  private suppressGesture: boolean = false;
  /**
   * The compositor factor for the picture while a pinch is in progress; 1 when there is none.
   *
   * The content is not re-rendered for it: the surface keeps the frame it has and the compositor
   * stretches it, which costs nothing and follows the fingers. The real render happens once, when
   * the scale is committed (see onCommittedScale).
   */
  /** Whether a pinch owns the touch stream; the raw handler keeps off it while one does. */
  private pinching: boolean = false;
  /**
   * Whether the touch sequence in progress contained a pinch.
   *
   * `pinching` is cleared by the gesture's own end, and the raw touch stream reports its last Up
   * separately -- with no guaranteed order between the two. When the Up arrived after that clear,
   * the two-finger tap rule below saw "two fingers lifted without moving" and sent a right click:
   * a pinch produced a context menu on the peer. This flag stays set until every finger is up, so
   * the rest of that sequence is never read as a tap.
   */
  private pinchOwnedTouches: boolean = false;
  /** Whether the current two-finger sequence is a scroll; while true a pinch may not start. */
  private scrollOwnsTouches: boolean = false;
  /** PinchGesture has recognised the gesture but the scale has not clearly left 1 yet. */
  private pinchCandidate: boolean = false;
  /** The scale a pinch started from, and the smallest it may leave the picture at, both in percent. */
  private pinchBase: number = 0;
  private pinchFloor: number = 0;
  /** The scale the current pinch has reached. */
  private pinchPercent: number = 0;
  /** Whether this gesture has already said it is at the limit, so it says it once. */
  private zoomLimitTold: boolean = false;
  /** The peer's display size, cached for the scale arithmetic below. */
  private peerDisplay: DisplaySize | undefined = undefined;
  /** Fractions of a remote pixel not yet sent, so rounding cannot lose them. */

  /** Whether the trackpad has taken its starting position yet. */
  private trackpadStarted: boolean = false;
  private trackpadX: number = 0;
  private trackpadY: number = 0;
  /**
   * Whether a drag moves the pointer relatively instead of pointing at a spot.
   *
   * The original client's trackpad mode. Without it a touch maps a screen position onto a desktop
   * pixel, and on a phone that means the whole of a 2560-wide desktop is under the width of a
   * hand: nothing can be aimed at. Relative movement makes the finger's travel the pointer's
   * travel, which is coarser but aimable, and it does not move when the picture is rescaled.
   */
  @Param trackpad: boolean = false;
  private controller: SurfaceLifecycle = new SurfaceLifecycle();
  /**
   * The surface's own size in vp, which is the unit touch coordinates arrive in.
   *
   * Kept from the surface's callbacks rather than from a layout callback: it is reported when the
   * surface is made and whenever it changes, so it follows a rotation, which the component's own
   * reports did not.
   */
  @Local private surfacePxWidth: number = 0;
  @Local private surfacePxHeight: number = 0;
  /** What the surface id was last bound for, so a rebind is not attempted needlessly. */
  private boundFor: string = '';
  /** Input for the current session; replaced when the session changes. */
  private input: RemoteInput | null = null;
  /**
   * The peer's display size, kept for the gesture in progress.
   *
   * Every touch event needs it to map a position, and reading it is a synchronous N-API call; a
   * gesture is a hundred of those and the answer cannot change halfway through one.
   */
  private cachedDisplay: DisplaySize | undefined = undefined;

  // Gesture state. Held as plain fields rather than @Local: they change on every touch move, and
  // making them reactive would rebuild the surface on each frame of a drag.
  private downX: number = 0;
  private downY: number = 0;
  private lastX: number = 0;
  private lastY: number = 0;
  private downAtMs: number = 0;
  private dragging: boolean = false;
  private scrolled: boolean = false;
  /** Travel not yet worth a scroll notch, carried between move events -- per axis. */
  private scrollRemainderPx: number = 0;
  private scrollRemainderX: number = 0;
  private modifiers: Modifiers = noModifiers();

  /**
   * The surface's size in vp, from the component's layout.
   *
   * Reactive because a rotation or a fold changes it and the touch mapping depends on it, but it
   * only changes on layout, not per frame. There is no getter on the controller for this -- only
   * setters -- so the layout callback is the way to learn it.
   */
  @Local private surfaceW: number = 0;
  @Local private surfaceH: number = 0;
  /**
   * The page's own size, which is this component's size.
   *
   * Preferred over the values above, because onAreaChange on an XComponent is not called when the
   * device rotates: the page above it re-lays-out and reports the new size, this node keeps the one
   * it had, and the touch mapping goes on mapping into a portrait rectangle on a landscape screen.
   * Measured -- every tap clamped to the far edge, because the width it was dividing by was less
   * than half the real one.
   */
  @Param areaWidth: number = 0;
  @Param areaHeight: number = 0;

  aboutToAppear(): void {
    // The surface's lifecycle, wired to this component's methods. Set here rather than as field
    // initialisers because the callbacks need to reach back into the component.
    this.controller.onCreated = (surfaceId: string) => {
      this.attachWith(surfaceId);
    };
    this.controller.onChanged = (surfaceId: string, width: number, height: number) => {
      this.surfacePxWidth = width;
      this.surfacePxHeight = height;
      // The page needs this to place anything over the picture: the page's own layout size has been
      // measured not to follow a rotation, and a full-size wrapper cannot be used to position a
      // small control -- a full-size sibling above this surface stops it being hit at all.
      this.onAreaSize(this.getUIContext().px2vp(width), this.getUIContext().px2vp(height));
      // A surface that changed is a surface that may not be bound any more; making sure costs
      // nothing when it already is.
      this.attachWith(surfaceId);
    };
    this.controller.onDestroyed = () => {
      // The surface is gone. Anything still holding it -- the render loop, the frame buffer --
      // has to let go, or the loop writes into a surface nothing is showing.
      this.input = null;
      this.peerDisplay = undefined;
      videoDetach();
      this.boundFor = '';
    };
  }

  build() {
    XComponent({
      id: 'rustdesk_surface',
      type: XComponentType.SURFACE,
      controller: this.controller
    })
      .width('100%')
      .height('100%')
      .onLoad(() => {
        // A second road to the same place as the surface's own onSurfaceCreated. Kept because the
        // two have not both been seen to fire on every path, and attaching twice costs nothing:
        // the second call finds the surface already bound.
        this.attach();
      })
      .onAreaChange((_oldValue: Area, newValue: Area) => {
        // The layout size, in vp -- the unit touch coordinates arrive in. Used only when the
        // surface's own callbacks have not reported a size; they are the ones that follow a
        // rotation, and this one has been measured not to.
        const w = Number(newValue.width);
        const h = Number(newValue.height);
        this.surfaceW = w;
        this.surfaceH = h;
        // Also tell the page. The page's trackpad path bails out when its surfaceW/surfaceH are
        // 0, and those only came from the surface's onChanged callback -- which on the very first
        // connection was not delivered before the user touched the trackpad, so the pointer did
        // not move until something (opening the keyboard, which resizes the page) fired onChanged.
        // The layout callback always runs when the page is laid out, so it is the reliable source.
        if (w > 0 && h > 0) {
          this.onAreaSize(w, h);
        }
      })
      // --- gestures ---------------------------------------------------------
      //
      // The single-finger gestures are read from the raw touch stream, because they have to be told
      // apart by hand: a tap, a double tap, a long press, a press that turns into a drag. The
      // multi-finger ones are the platform's recognisers, running in parallel with it -- ArkUI is
      // what can tell a pinch from a two-finger slide, and doing that from raw points means
      // reimplementing it badly.
      //
      // The set is the original client's, from its own gesture help:
      //
      //   one finger tap          left button
      //   one finger, twice       double click
      //   one finger, held        right button
      //   one finger move         drag (touch mode) / move the pointer (mouse mode)
      //   two fingers move        scroll
      //   pinch                   zoom the canvas
      //   three fingers, held     scroll
      //   three fingers, tapped   the keyboard
      .onTouch((event: TouchEvent) => {
        this.handleTouch(event);
      })
      .gesture(
        GestureGroup(GestureMode.Parallel,
          PinchGesture({ fingers: 2, distance: PINCH_MIN_DISTANCE_VP })
            .onActionStart(() => {
              // PinchGesture fires after the fingers have moved 24vp. A two-finger SCROLL also moves
              // the fingers 24vp, so it fires there too -- but a scroll's scale stays ~1.0. So do
              // NOT reject a pinch here based on scrollOwnsTouches (that was why zoom never worked
              // when the scroll path latched first). Instead: remember that the gesture has been
              // recognised, and only start actually zooming once the scale clearly differs from 1.
              this.pinchCandidate = true;
              // Both read once, from what is on screen and from the peer's own size. Read per event
              // they would compound the gesture; read from the page's props they can be stale, and a
              // stale floor is a floor that is not there -- which is how a pinch still shrank the
              // picture to a stamp after the limit was added.
              this.pinchBase = this.scalePercentNow(this.displayScale);
              this.pinchFloor = Math.min(this.fitPercentNow(), this.pinchBase);
              this.pinchPercent = this.pinchBase;
              this.zoomLimitTold = false;
            })
            .onActionUpdate((event: GestureEvent) => {
              if (!this.pinchCandidate) {
                return;
              }
              // The separation ratio (GestureEvent.scale) tells a real pinch from a two-finger
              // scroll: scroll keeps the fingers at a nearly constant distance (scale ~1), a pinch
              // changes it. Only commit to zooming once the change is clear; before that the raw
              // touch stream keeps scrolling (see scrollOwnsTouches logic below).
              if (!this.pinching) {
                if (Math.abs(event.scale - 1) < PINCH_SCALE_DEADBAND) {
                  return;
                }
                // It is a pinch: take over from scrolling. Whatever one-finger gesture was in
                // flight is over, and raw touch must stop reading these two fingers as a scroll.
                const input = this.input;
                if (input) {
                  this.resetGestureState(input);
                }
                this.pinching = true;
                this.pinchOwnedTouches = true;
                this.scrollOwnsTouches = false;
                this.onZoomStart();
              }
              const base = this.pinchBase > 0 ? this.pinchBase : 100;
              // One clamp, and both the preview and the value handed to the page come from it: a
              // preview that keeps growing under a value already clamped is a picture that jumps
              // back the moment the clamp is committed.
              const floor = Math.min(this.pinchFloor, base);
              const percent = Math.round(Math.min(Math.max(base * event.scale, floor), MAX_SCALE_PERCENT));
              this.pinchPercent = percent;
              // The fingers asked for less than the screen can usefully show. Stopping silently
              // reads as a broken gesture, so say why it stopped -- once, not on every event.
              if (base * event.scale < floor && !this.zoomLimitTold) {
                this.zoomLimitTold = true;
                this.onZoomLimit();
              }
              this.onZoom(percent);
            })
            .onActionEnd(() => {
              this.pinchCandidate = false;
              if (!this.pinching) {
                return;
              }
              this.pinching = false;
              this.pinchOwnedTouches = false;
              this.onZoomEnd();
            })
            .onActionCancel(() => {
              // The gesture was taken away instead of ending -- by the system, or by another
              // recogniser. Without this the pinch would go on owning the touch stream: every later
              // one-finger gesture would be ignored and the picture would keep the stretch.
              this.pinchCandidate = false;
              if (!this.pinching) {
                return;
              }
              this.pinching = false;
              this.pinchOwnedTouches = false;
              this.onZoomEnd();
            })
        )
      )
  }

  /**
   * Bind the surface and start the render loop for the current session.
   *
   * Safe to call repeatedly: it only acts when the session has actually changed, which matters
   * because onLoad and a resize both land here.
   */
  attach(): void {
    if (this.sessionId.length === 0) {
      return;
    }
    // getXComponentSurfaceId returns a decimal string; the core parses it.
    const surfaceId = this.controller.getXComponentSurfaceId();
    if (!surfaceId || surfaceId.length === 0) {
      this.onError('surface is not ready');
      return;
    }
    this.attachWith(surfaceId);
  }

  /**
   * Bind a surface the platform has named.
   *
   * Safe to call repeatedly: it only acts when the session has actually changed, which matters
   * because several callbacks land here -- the surface's own creation and every change to it, and
   * the component's load.
   */
  attachWith(surfaceId: string): void {
    if (this.sessionId.length === 0 || surfaceId.length === 0) {
      return;
    }
    if (this.boundFor === this.sessionId) {
      // Bound already, but the input channel still has to exist: it is what every gesture needs,
      // and this early return used to leave it null. The surface being destroyed clears both, so a
      // surface rebuilt by a rotation could come back bound with nothing to send through, and
      // every touch would be quietly dropped.
      if (!this.input) {
        this.input = new RemoteInput(this.sessionId);
        this.cachedDisplay = undefined;
      }
      return;
    }
    const err = videoAttachAndStart(surfaceId, this.sessionId, this.display);
    if (err.length > 0) {
      AppLog.w(TAG, 'could not start video: %{public}s', err);
      this.onError(err);
      return;
    }
    this.boundFor = this.sessionId;
    this.input = new RemoteInput(this.sessionId);
    this.cachedDisplay = undefined;
    // The peer announces its display size a little after the first frame, so it is read here and
    // the page is told; input mapping does not depend on this having happened yet.
    const size = this.input.displaySize();
    if (size) {
      this.peerDisplay = size;
      this.onDisplaySize(size.width, size.height);
    }
    AppLog.i(TAG, 'video attached for session %{public}s', this.sessionId);
  }

  /** Called by the page once the session exists, so the surface can be bound then. */
  attachIfNeeded(): void {
    this.attach();
  }

  /**
   * Translate a touch into remote input.
   *
   * A multi-touch gesture is treated as scrolling, because there is no second button on a
   * touchscreen and a two-finger drag is the conventional way to scroll a remote desktop. The
   * first finger of such a gesture must not also click, so anything that becomes a scroll
   * suppresses the click on release -- see `scrolled`.
   */
  /**
   * A drag moves the pointer by its own travel; a tap clicks where the pointer already is.
   *
   * The sensitivity is greater than one because the finger has a few centimetres to work with and
   * the desktop has thousands of pixels; the same reason a laptop trackpad is not one to one.
   */
  /**
   * Whether this tap completes a double click.
   *
   * By time and by distance: two taps far apart are two taps, however quick, and two taps close
   * together but seconds apart are two taps however close. The window and the slop are the ones a
   * desktop uses, so the peer's own double-click threshold agrees with what arrives.
   */
  private isSecondTap(x: number, y: number): boolean {
    if (this.lastTapAtMs === 0) {
      return false;
    }
    const within = Date.now() - this.lastTapAtMs <= DOUBLE_TAP_MS;
    const near = Math.abs(x - this.lastTapX) <= TAP_SLOP_VP * 2 &&
      Math.abs(y - this.lastTapY) <= TAP_SLOP_VP * 2;
    return within && near;
  }

  private handleTrackpad(event: TouchEvent, input: RemoteInput, x: number, y: number,
                         fingersDown: number, rect: DesktopRect, size: DisplaySize): void {
    // A new single-finger gesture must never inherit a suppressed state from an earlier sequence:
    // if the Up or Cancel of the previous gesture was eaten by a pinch recogniser, suppressGesture
    // stayed true and every later slide was dropped until the user pinched again. Down is proof a
    // fresh gesture started, so clear it unconditionally before deciding whether we have an origin.
    if (event.type === TouchType.Down) {
      this.suppressGesture = false;
      this.pinching = false;
      this.pinchOwnedTouches = false;
      this.scrollOwnsTouches = false;
    }
    // A gesture that began before the origin was known is not completed against a different one:
    // the press would land wherever the trace happened to start instead of where the finger is.
    if (this.suppressGesture) {
      if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.suppressGesture = false;
      }
      this.lastX = x;
      this.lastY = y;
      return;
    }
    switch (event.type) {
      case TouchType.Down:
        if (fingersDown > 1) {
          this.scrolled = true;
          input.releaseAll(this.modifiers);
          break;
        }
        input.releaseAll(this.modifiers);
        this.downX = x;
        this.downY = y;
        this.lastX = x;
        this.lastY = y;
        this.downAtMs = Date.now();
        this.dragging = false;
        this.heldDown = false;
        this.moved = false;
        this.movedFar = false;
        this.scrolled = false;
        this.scrollRemainderPx = 0;
        this.scrollRemainderX = 0;
        // The trace starts wherever the pointer actually is.
        //
        // Seeded again whenever the peer has named a position since the last one, because the
        // starting point is the whole story in this mode: both sides move by the same deltas, so an
        // error in where the trace began is an error in where it is for the rest of the session.
        // The page puts the pointer in the middle of the desktop before the peer has said anything,
        // and taking that guess as the origin is what left the drawn pointer to the right of the
        // real one -- by however far the guess was out, which is not a small number.
        // Only ever from a position the peer named. Until it has, there is no origin and the
        // trace has not started -- a nudge moves nothing rather than moving from the wrong place.
        // Seed from whatever position the page has (a confirmed remote position or its centre
        // guess), so the very first slide after connecting moves the pointer without needing a
        // pinch to kick the trace into life. Later peer positions re-seed through pointerRevision.
        if (this.pointerKnown &&
          (!this.trackpadStarted || this.pointerRevision !== this.seededRevision)) {
          this.trackpadX = this.pointerX;
          this.trackpadY = this.pointerY;
          this.trackpadStarted = true;
          this.seededRevision = this.pointerRevision;
        } else if (!this.trackpadStarted && !this.pointerKnown &&
          (this.pointerX > 0 || this.pointerY > 0)) {
          this.trackpadX = this.pointerX;
          this.trackpadY = this.pointerY;
          this.trackpadStarted = true;
          this.seededRevision = this.pointerRevision;
        }
        if (!this.trackpadStarted) {
          // No position at all yet (page has not reported one): ignore this gesture, but a fresh
          // Down clears suppressGesture above so the next slide is not locked out.
          this.lastX = x;
          this.lastY = y;
          this.suppressGesture = true;
          return;
        }
        // Nothing is sent on the way down: in this mode the pointer is already somewhere, and a
        // press has to land there rather than at the finger.
        break;

      case TouchType.Move:
        if (fingersDown > 1 || this.scrolled) {
          const dy = this.lastY - y;
          const dx = this.lastX - x;
          this.accumulateScroll(input, dx, dy);
          this.lastX = x;
          this.lastY = y;
          break;
        }
        // Moving the pointer does not press a button.
        //
        // It used to: the moment the finger travelled past the tap slop the left button went down,
        // so every attempt to move the pointer dragged whatever was under it. On a trackpad the
        // finger moves the pointer and a press is a separate act, and this now behaves that way.
        //
        // A press is still available for dragging a window or selecting text, as a hold: rest the
        // finger without travelling for HOLDDOWN_MS and the button goes down, then moving carries
        // whatever is held. Anything quicker is a move, and a tap is a click.
        // Only a finger that has not moved since it landed can arm the button. Timing alone was the
        // first attempt and it was wrong: a slow drag crosses any threshold, so a careful attempt to
        // aim would press whatever it passed over. Resting first is a deliberate act and moving
        // first is not, and that is the distinction that matters.
        // A press wobbles, and the wobble is not a decision.
        //
        // This used to require that the finger had not moved at all, which no real press satisfies:
        // the same finger reports a vp or two of travel between the down and the hold, so the button
        // never armed and a press-and-draw only moved the pointer. The reference client arms from a
        // two-hundred-millisecond hold inside a small slop, which is what a hand actually does.
        if (!this.dragging && !this.heldDown && !this.movedFar &&
          Date.now() - this.downAtMs >= HOLDDOWN_MS) {
          this.heldDown = true;
          this.dragging = true;
          input.down(RemoteButton.Left, this.modifiers);
        }
        if (Math.abs(x - this.downX) > TAP_SLOP_VP || Math.abs(y - this.downY) > TAP_SLOP_VP) {
          this.movedFar = true;
        }
        this.moved = true;
        // The finger's travel, converted by the geometry rather than by a number chosen here.
        //
        // A drag of so many vp across the picture is worth however many remote pixels that many vp
        // of the picture covers -- the same rectangle the absolute mapping uses, applied to a
        // distance rather than to a point. A fixed multiplier was a guess, and it made the same
        // drag mean something different on every screen and at every zoom.
        // The size the touch handler already read: asking the core again would be a second
        // N-API round trip per move event, and it cannot change mid-gesture.
        const step = toRemoteDelta(x - this.lastX, y - this.lastY, rect, size);
        // Rounded once and the same number both sent and added to the trace: the wire takes whole
        // pixels, and a trace that accumulated the unrounded value would be a copy of a different
        // number, a fraction apart on every event and thousands of events to a session.
        // The remainder is carried, not dropped.
        //
        // The wire takes whole pixels and a finger's travel arrives in fractions of one, so
        // rounding each step alone loses up to half a pixel every time -- and in one direction,
        // because 0.86 vp is 3.4 remote pixels and that rounds to 3 for ever. Measured on device:
        // about 0.4 pixels lost per event, some 230 events to a 700 px drag, which is the drift
        // that gets worse the further the finger goes. Carrying the fraction makes the sum of what
        // is sent equal the whole travel, to one pixel at the end.
        // The trace is kept in fractions; only the position sent is whole.
        if (size) {
          this.trackpadX = Math.min(Math.max(this.trackpadX + step.x, 0), size.width - 1);
          this.trackpadY = Math.min(Math.max(this.trackpadY + step.y, 0), size.height - 1);
        } else {
          this.trackpadX += step.x;
          this.trackpadY += step.y;
        }
        // Sent as a position, not as a distance.
        //
        // This is the difference between a pointer that stays where the user put it and one that
        // wanders. A relative delta is only correct if every one of them arrives and none is
        // clamped: the peer stops at its own screen edge and the client's running total does not,
        // and from then on the two disagree by everything that was dropped -- which is what "the
        // further I move the further it is off" was. Telling the peer where the pointer is has
        // nothing to accumulate and cannot drift. Taken from the sibling port, which sends its
        // virtual cursor position the same way.
        input.move({ x: Math.round(this.trackpadX), y: Math.round(this.trackpadY) },
          this.modifiers);
        this.lastX = x;
        this.lastY = y;
        // In this mode the pointer travels by the finger's own travel, so the drawn position is
        // whatever the deltas have added up to rather than anything mapped from the screen.
        this.onPointerMoved(this.trackpadX, this.trackpadY);
        break;

      case TouchType.Up:
        if (this.scrolled) {
          this.scrolled = false;
          break;
        }
        if (this.dragging) {
          input.up(RemoteButton.Left, this.modifiers);
        } else if (this.heldDown) {
          // A hold that armed the button is a drag that never moved, so it is released, not clicked.
          input.up(RemoteButton.Left, this.modifiers);
        } else if (this.movedFar) {
          // The finger travelled: this was the pointer being driven, not a tap.
          //
          // Without this the release of *every* swipe came out as a left click, because a swipe
          // neither drags nor holds -- it only moves -- and the branch below is what is left. On
          // device that read as "every time I slide, it clicks something": the click landed wherever
          // the pointer had just been pushed to.
        } else {
          // A tap in this mode is the left button, however long the finger rested.
          //
          // It used to be the right button past the long-press mark, which in a trackpad is wrong:
          // the official client reserves the right button for two fingers here and keeps the long
          // press for direct touch, where a hold has no other meaning. With the hold meaning right,
          // an unhurried tap -- which is most taps -- came out as a right click.
          // A tap with no travel is a left click at wherever the pointer is -- which in this mode
          // is where the finger left it, not where the finger itself is.
          input.down(RemoteButton.Left, this.modifiers);
          input.up(RemoteButton.Left, this.modifiers);
        }
        this.dragging = false;
        this.heldDown = false;
        this.moved = false;
        this.scrolled = false;
        break;

      default:
        break;
    }
  }

  // --- pinch ----------------------------------------------------------------

  /** The peer's display size, cached; the scale arithmetic below cannot do without it. */
  private peerSize(): DisplaySize | undefined {
    if (this.peerDisplay && this.peerDisplay.width > 0 && this.peerDisplay.height > 0) {
      return this.peerDisplay;
    }
    const input = this.input;
    const size = input ? input.displaySize() : undefined;
    if (size && size.width > 0 && size.height > 0) {
      this.peerDisplay = size;
    }
    return this.peerDisplay;
  }

  /**
   * The scale the picture is drawn at now, in percent of one to one -- the renderer's own unit.
   *
   * Pixels on BOTH sides. An earlier version measured the surface in vp and the desktop in pixels,
   * mixed the two, and handed the result to a renderer that reads a percentage of the picture's own
   * pixels: on this tablet fit came out as 36% where the renderer meant 118%, so every pinch landed
   * in a desktop a third of its proper size. The touch mapping may work in vp, because a vp and a
   * remote pixel are both "logical"; a scale handed to the renderer may not.
   */
  private scalePercentNow(fallback: number): number {
    const size = this.peerSize();
    const w = this.surfacePxWidth;
    const h = this.surfacePxHeight;
    if (size && size.width > 0 && size.height > 0 && w > 0 && h > 0) {
      // Both sides are surface pixels, so the ratio is already one surface pixel per desktop
      // pixel: pxToVp is explicitly 1 here, and the result is a percentage the renderer accepts.
      const scale = desktopScale(w, h, size, this.displayMode, fallback, 1);
      if (scale > 0) {
        return Math.round(scale * 100);
      }
    }
    return fallback > 0 ? fallback : 100;
  }

  /**
   * The fit-to-screen scale, in percent: the smallest a pinch may leave the picture at.
   *
   * Recomputed rather than remembered, so it follows a rotation and a display switch. Below it the
   * desktop is a stamp in the middle of black, which is not a view anybody asked for.
   */
  private fitPercentNow(): number {
    const size = this.peerSize();
    const w = this.surfacePxWidth;
    const h = this.surfacePxHeight;
    if (size && size.width > 0 && size.height > 0 && w > 0 && h > 0) {
      // Surface pixels on both sides; see scalePercentNow.
      const scale = desktopScale(w, h, size, DISPLAY_FIT, this.displayScale, 1);
      if (scale > 0) {
        return Math.round(scale * 100);
      }
    }
    // Nothing to compute with: refuse to shrink rather than let a guess through.
    return this.pinchBase > 0 ? this.pinchBase : 100;
  }

  /**
   * Put the gesture state back to idle.
   *
   * Also releases the left button if one was held: the peer would otherwise keep it pressed, and
   * everything the user touched afterwards would drag. Called when a fresh single finger lands,
   * which is the one moment that proves no gesture is in progress.
   */
  private resetGestureState(input: RemoteInput): void {
    if (this.dragging || this.heldDown) {
      input.up(RemoteButton.Left, this.modifiers);
    }
    this.dragging = false;
    this.heldDown = false;
    this.moved = false;
    this.movedFar = false;
    this.scrolled = false;
    this.suppressGesture = false;
    this.scrollRemainderPx = 0;
    this.scrollRemainderX = 0;
    this.twoHeld = false;
    this.twoMoved = false;
    this.scrollOwnsTouches = false;
    this.threeFingersHeld = false;
    this.threeMoved = false;
  }

  /** Drop the trackpad trace so the next finger starts from the pointer the page now reports. */
  private resetPointerTrace(): void {
    this.trackpadStarted = false;
    this.seededRevision = -1;
    this.suppressGesture = false;
    this.twoHeld = false;
    this.twoMoved = false;
    this.scrollOwnsTouches = false;
    this.pinching = false;
    this.pinchOwnedTouches = false;
  }

  private handleTouch(event: TouchEvent): void {
    // Self-healing: the channel is what every gesture needs, and it is created in attach(), which
    // returns early when the surface is already bound. A surface rebuilt by a rotation had it
    // cleared and not put back, and every touch after that was dropped in silence. Creating it here
    // costs nothing when it already exists and removes a whole class of silence.
    let input = this.input;
    if (!input && this.sessionId.length > 0) {
      input = new RemoteInput(this.sessionId);
      this.input = input;
    }
    if (!input) {
      debugLog('touch: no input channel, session is empty');
      return;
    }
    if (!this.inputAllowed) {
      // Swallowed rather than forwarded. The gesture state is left alone, so leaving view-only
      // mid-drag does not resume with a button the peer was never told was pressed.
      debugLog('touch: input is not allowed (view-only)');
      return;
    }
    if (event.type === TouchType.Down) {
      this.onTouchStarted();
    }
    // The peer's size, read once per gesture rather than once per event: it is a synchronous N-API
    // call, and a screen does not change shape in the middle of a drag. A new gesture asks again,
    // which is what picks up a resolution change made between two of them.
    if (event.type === TouchType.Down) {
      this.cachedDisplay = undefined;
    }
    let size = this.cachedDisplay !== undefined ? this.cachedDisplay : input.displaySize();
    if (size) {
      this.peerDisplay = size;
    } else if (this.fallbackDisplayWidth > 0 && this.fallbackDisplayHeight > 0) {
      // The peer has not announced its size yet (it arrives a little after the first frame).
      // Rather than swallow the gesture, map onto the size the page already knows from the last
      // poll / the first frame; the next gesture picks up the announced one.
      size = { width: this.fallbackDisplayWidth, height: this.fallbackDisplayHeight };
      this.peerDisplay = size;
      debugLog('touch: using fallback peer display ' + size.width + 'x' + size.height);
    }
    if (!size) {
      // The peer has not announced its size yet, so there is nothing to map onto.
      debugLog('touch: the peer has not announced its size');
      return;
    }
    this.cachedDisplay = size;
    // Three sources, best first.
    //
    // The surface's own size is what the platform reports for the thing actually being drawn into,
    // and it is reported again whenever that changes -- including a rotation, which the component's
    // layout callback has been measured not to report at all. It arrives in pixels and touch
    // coordinates are in vp, so it is converted.
    //
    // Then the page's size, which does follow a rotation, and then this component's own layout
    // size, which is the last resort and the one that goes stale.
    let width = 0;
    let height = 0;
    let px = 0;
    if (this.surfacePxWidth > 0 && this.surfacePxHeight > 0) {
      try {
        px = this.getUIContext().px2vp(this.surfacePxWidth);
      } catch (e) {
        debugLog('touch: px2vp threw: ' + messageOf(e));
        px = 0;
      }
    }
    if (px > 0) {
      width = px;
      height = this.getUIContext().px2vp(this.surfacePxHeight);
    } else if (this.areaWidth > 0 && this.areaHeight > 0) {
      width = this.areaWidth;
      height = this.areaHeight;
    } else {
      width = this.surfaceW;
      height = this.surfaceH;
    }
    if (width <= 0 || height <= 0) {
      // The layout has not settled; the next event will have real numbers.
      debugLog('touch: no area, page ' + this.areaWidth.toString() + 'x'
        + this.areaHeight.toString() + ', surface ' + this.surfaceW.toString() + 'x'
        + this.surfaceH.toString());
      return;
    }
    // The area is vp and the custom scale is stated in frame pixels -- see desktopScale.
    const rect: DesktopRect = desktopRect(width, height, size, this.displayMode, this.displayScale,
      this.getUIContext().px2vp(1), this.panX, this.panY);

    // Which finger to read depends on the event.
    //
    // `touches` is every point currently down; `changedTouches` is the point that triggered this
    // event. On the final Up of a single-finger gesture the lifted finger is the changed one and
    // `touches` is empty, so reading `touches` here returned early and no click was ever sent --
    // and a drag never released, leaving the button held on the peer. On a Move the moving finger
    // is in both, but `touches` is the right one because a move with several fingers down should
    // track the set rather than the last one to report.
    const points = event.type === TouchType.Move ? event.touches : event.changedTouches;
    const touch = points && points.length > 0 ? points[0] : undefined;
    if (!touch) {
      debugLog('touch: no point on ' + event.type.toString());
      return;
    }
    const x = touch.x;
    const y = touch.y;
    // How many fingers are down after this event: 1 for the first finger down, 0 for the last one
    // up. Read from `touches`, because it is the count that survives that decides whether a
    // gesture is still in progress.
    const fingersDown = event.touches ? event.touches.length : 0;

    // A pinch owns the stream: these two fingers are zooming, not scrolling, and reading them here
    // as well both scrolled the desktop under the gesture and left half-finished state behind.
    if (this.pinching || this.pinchOwnedTouches) {
      // The end of the sequence is the last lift, and `touches` is not reliably empty on it -- the
      // lifted fingers may still be listed. Requiring zero left this flag set for the rest of the
      // session, which blocked every later gesture: "after zooming, the pointer stops working".
      // A single finger landing again (below) is the other way out.
      if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        if (fingersDown <= 1) {
          this.pinchOwnedTouches = false;
        }
      }
      if (event.type === TouchType.Cancel) {
        // Taken away rather than finished: the pinch is over whether or not it said so.
        this.pinching = false;
      }
      return;
    }

    // A new gesture starts clean.
    //
    // A gesture can end without this handler seeing the end: a pinch claims the touch stream, and the
    // release of the fingers that made it never arrives here. Whatever was half-finished at that
    // moment used to stay half-finished for the rest of the session -- a `scrolled` left set turns
    // every later one-finger slide into a scroll instead of a pointer move, and a `suppressGesture`
    // left set drops every later gesture without a word. On device that is exactly "after zooming,
    // both touch and the pointer stopped working". One finger landing afresh is the signal that
    // whatever came before is over.
    if (event.type === TouchType.Down && fingersDown <= 1) {
      // Whatever a pinch left behind is over the moment one finger lands again on its own.
      this.pinchOwnedTouches = false;
      this.pinching = false;
      this.pinchCandidate = false;
      this.resetGestureState(input);
    }

    // Three fingers belong to the wheel and the keyboard, and mean the same in both modes.
    //
    // Held and moved, they scroll -- the original client's "Three-Finger vertically: Mouse Wheel".
    // Tapped without travelling, they bring up the keyboard, which is the one control a touchscreen
    // session cannot do without and the one the original puts nowhere. A tap and a slide are told
    // apart by whether the finger ever travelled, the same distinction that separates a click from
    // a drag.
    if (fingersDown >= 3 || this.threeFingersHeld) {
      if (event.type === TouchType.Down) {
        this.threeFingersHeld = true;
        this.threeMoved = false;
        this.threeDownAtMs = Date.now();
        this.downX = x;
        this.downY = y;
        this.lastX = x;
        this.lastY = y;
        input.releaseAll(this.modifiers);
        return;
      }
      if (event.type === TouchType.Move) {
        const dx = this.lastX - x;
        const dy = this.lastY - y;
        if (Math.abs(x - this.downX) > TAP_SLOP_VP || Math.abs(y - this.downY) > TAP_SLOP_VP) {
          this.threeMoved = true;
        }
        if (this.threeMoved) {
          this.accumulateScroll(input, dx, dy);
        }
        this.lastX = x;
        this.lastY = y;
        return;
      }
      // The gesture was taken away before the fingers left -- by the system, or by another
      // recogniser. Without this the "three fingers are down" flag stayed set, and the next single
      // tap was read as a three-finger tap: the tap was swallowed and the keyboard came up instead.
      if (event.type === TouchType.Cancel) {
        this.threeFingersHeld = false;
        this.threeMoved = false;
        return;
      }
      // The count only reaches zero when the last of the three lifts.
      if (fingersDown === 0) {
        if (!this.threeMoved && Date.now() - this.threeDownAtMs < LONG_PRESS_MS) {
          this.onThreeFingerTap();
        }
        this.threeFingersHeld = false;
        this.threeMoved = false;
      }
      return;
    }

    // Two fingers: a pinch or a slide, and in mouse mode also the right button.
    //
    // The pinch recogniser runs in parallel, so anything that reaches here with two down has not
    // been claimed as a pinch yet. Two fingers that travel together are a scroll; two that go down
    // and up without travelling are the right button in trackpad mode (a hold is the right button
    // in touch mode, handled below). Both need this branch to see the whole sequence: without it
    // the trackpad's single-finger path turned the second finger into a left click.
    // twoHeld is part of the condition, not just fingersDown >= 2, because the fingers do not
    // leave together: the count goes two, then one, then zero. Without it the remaining finger
    // fell through to the trackpad and its release became a LEFT click -- so a two-finger tap,
    // which is meant to be the right button, also pressed the left one on the way out. While the
    // gesture is owed a decision it absorbs every event, and the decision is made when the last
    // finger lifts.
    if (fingersDown >= 2 || this.twoHeld) {
      if (event.type === TouchType.Down && !this.twoHeld) {
        this.twoHeld = true;
        this.twoMoved = false;
        this.scrollOwnsTouches = false;
        this.twoDownAtMs = Date.now();
        this.twoDownX = x;
        this.twoDownY = y;
        this.lastX = x;
        this.lastY = y;
        this.scrollRemainderPx = 0;
        this.scrollRemainderX = 0;
        this.pinchCandidate = false;
        input.releaseAll(this.modifiers);
      } else if (event.type === TouchType.Move) {
        if (Math.abs(x - this.twoDownX) > TAP_SLOP_VP || Math.abs(y - this.twoDownY) > TAP_SLOP_VP) {
          this.twoMoved = true;
        }
        // Two fingers moving together scroll. Whether the gesture is really a PINCH is decided by
        // PinchGesture's own scale (see its onActionUpdate): a scroll keeps the finger separation
        // nearly constant (scale ~1), a pinch changes it. So the raw stream does not guess from
        // distances here -- it scrolls until the pinch recogniser has taken over (`pinching`), and
        // once taken over the early return at the top of handleTouch keeps the stream out.
        if (this.twoMoved && fingersDown >= 2 && !this.pinching) {
          this.scrollOwnsTouches = true;
          this.accumulateScroll(input, this.lastX - x, this.lastY - y);
        }
        this.lastX = x;
        this.lastY = y;
      } else if (event.type === TouchType.Up && fingersDown === 0) {
        // The last finger has lifted, and only now is the gesture complete.
        if (!this.twoMoved && this.trackpad &&
          Date.now() - this.twoDownAtMs < LONG_PRESS_MS) {
          input.down(RemoteButton.Right, this.modifiers);
          input.up(RemoteButton.Right, this.modifiers);
        }
        this.twoHeld = false;
        this.twoMoved = false;
        this.scrollOwnsTouches = false;
      } else if (event.type === TouchType.Cancel) {
        this.twoHeld = false;
        this.twoMoved = false;
        this.scrollOwnsTouches = false;
      }
      return;
    }

    // The trackpad's own handling, kept apart from the direct one rather than woven into it: the
    // two disagree about what a drag means, and interleaving them is how a mode ends up half
    // applied.
    if (this.trackpad) {
      this.handleTrackpad(event, input, x, y, fingersDown, rect, size);
      return;
    }

    switch (event.type) {
      case TouchType.Down:
        if (fingersDown > 1) {
          // A second finger arrived: this is a scroll, not a click.
          this.scrolled = true;
          input.releaseAll(this.modifiers);
          break;
        }
        // A button left held cannot be released from this side, so release defensively before
        // starting a new gesture. If the previous release went missing -- a dropped event, or a
        // gesture the system took away -- this is what recovers from it.
        input.releaseAll(this.modifiers);
        this.downX = x;
        this.downY = y;
        this.lastX = x;
        this.lastY = y;
        this.downAtMs = Date.now();
        this.dragging = false;
        this.scrolled = false;
        // Drop any leftover travel: it belongs to the previous gesture, and carrying it would
        // make the next scroll jump by an amount the user did not just move.
        this.scrollRemainderPx = 0;
        this.scrollRemainderX = 0;
        // Move the pointer to where the finger landed before pressing, so a tap lands where the
        // user aimed rather than wherever the pointer happened to be.
        this.sendMove(input, x, y, rect, size);
        break;

      case TouchType.Move: {
        if (fingersDown > 1 || this.scrolled) {
          // Two-finger drag scrolls. Whichever axis moved more is the one being scrolled; sending
          // both would scroll diagonally on a gesture the user meant as vertical.
          const dy = this.lastY - y;
          const dx = this.lastX - x;
          this.accumulateScroll(input, dx, dy);
          this.lastX = x;
          this.lastY = y;
          break;
        }
        const travelled = Math.abs(x - this.downX) > TAP_SLOP_VP ||
          Math.abs(y - this.downY) > TAP_SLOP_VP;
        if (!this.dragging) {
          if (Date.now() - this.downAtMs >= LONG_PRESS_MS) {
            // Held, and now moved: that is a drag. The button goes down where the finger landed --
            // not where it is now -- so what is dragged is what the user put their finger on.
            this.dragging = true;
            this.sendMove(input, this.downX, this.downY, rect, size);
            input.down(RemoteButton.Left, this.modifiers);
          } else if (travelled) {
            // Everything else is a scroll.
            //
            // This used to press the left button the moment the finger passed the slop, so a swipe
            // on a page dragged whatever was under it -- selecting text, dragging a window, painting
            // -- instead of scrolling. A swipe on a phone means "scroll this", the peer is a desktop
            // where scrolling is what a finger is usually asked for, and the drag is still here as a
            // hold followed by a move.
            this.scrolled = true;
            const dy = this.lastY - y;
            const dx = this.lastX - x;
            this.accumulateScroll(input, dx, dy);
            this.lastX = x;
            this.lastY = y;
            break;
          }
        }
        if (this.dragging) {
          this.sendMove(input, x, y, rect, size);
        }
        this.lastX = x;
        this.lastY = y;
        break;
      }

      case TouchType.Up:
        if (this.scrolled) {
          this.scrolled = false;
          break;
        }
        this.sendMove(input, x, y, rect, size);
        if (this.dragging) {
          input.up(RemoteButton.Left, this.modifiers);
        } else if (Date.now() - this.downAtMs >= LONG_PRESS_MS) {
          // Held without moving far: a right click, which is how the peer's context menus are
          // reached from a touchscreen.
          input.down(RemoteButton.Right, this.modifiers);
          input.up(RemoteButton.Right, this.modifiers);
          this.lastTapAtMs = Date.now();
          this.lastTapX = x;
          this.lastTapY = y;
        } else if (this.isSecondTap(x, y)) {
          // The second tap of a pair: a real double click, sent as one so the peer reads it as a
          // double click rather than as two single ones that happened to land together.
          this.lastTapAtMs = 0;
          input.down(RemoteButton.Left, this.modifiers);
          input.up(RemoteButton.Left, this.modifiers);
          input.down(RemoteButton.Left, this.modifiers);
          input.up(RemoteButton.Left, this.modifiers);
        } else if (!this.lastTapAtMs || Date.now() - this.lastTapAtMs > DOUBLE_TAP_MS) {
          // Single tap: not part of a double-click pattern and not a repeat within debounce.
          input.down(RemoteButton.Left, this.modifiers);
          input.up(RemoteButton.Left, this.modifiers);
          this.lastTapAtMs = Date.now();
          this.lastTapX = x;
          this.lastTapY = y;
        }
        this.dragging = false;
        break;

      case TouchType.Cancel:
        // The gesture was taken away from us. Release whatever is held, or the peer keeps the
        // button down with no way to release it from this side.
        input.releaseAll(this.modifiers);
        this.dragging = false;
        this.scrolled = false;
        break;
    }
  }

  private sendMove(input: RemoteInput, x: number, y: number, rect: DesktopRect,
                   size: DisplaySize): void {
    const point = toRemotePoint(x, y, rect, size);
    if (point) {
      input.move(point, this.modifiers);
      // The pointer has moved, so this is where it is now.
      //
      // The peer sends its own position, but only when something moves it at that end -- it reports
      // once when the session opens and then stays quiet while the client is the one doing the
      // moving, which is most of the time. A client that draws the pointer only where the peer
      // says leaves it parked in a corner for the whole session, which reads as a broken cursor and
      // as an unusable desktop. Where the client put it is where it is.
      this.onPointerMoved(point.x, point.y);
    }
  }

  /**
   * Scroll by a pixel delta, converted into the notches the core expects.
   *
   * The remainder is carried between events, per axis. Rounding each event on its own would make a
   * slow drag scroll nothing at all: a move event covers only a few vp, and a notch is 40, so every
   * event would round to zero and the accumulated travel would be discarded over and over.
   *
   * Which axis a drag is scrolling on is decided here rather than at the call site. It used to be
   * decided there -- `Math.abs(dy) > Math.abs(dx) ? dy : dx` -- and then handed to a wheel call
   * that only ever sent `y`, so a sideways drag scrolled the page vertically. The core's wheel
   * message has an `x` and the peer honours it.
   */
  private accumulateScroll(input: RemoteInput, dxPx: number, dyPx: number): void {
    // The sign is flipped on the way out.
    //
    // Every caller passes finger travel as `last - now`, so a finger moving *up* is positive. The
    // core's wheel is positive for content moving *down* the document, which is the opposite: with
    // the sign passed straight through, dragging a finger down scrolled towards the end of the page.
    // Measured on device, twice, before flipping it.
    if (Math.abs(dyPx) >= Math.abs(dxPx)) {
      this.scrollRemainderPx -= dyPx;
      const notches = Math.trunc(this.scrollRemainderPx / SCROLL_NOTCH_VP);
      if (notches !== 0) {
        // The remainder belongs to the axis that produced it: carrying a vertical remainder into a
        // horizontal scroll would make the next sideways swipe move further than it was dragged.
        this.scrollRemainderPx -= notches * SCROLL_NOTCH_VP;
        this.scrollRemainderX = 0;
        input.wheel(notches, this.modifiers, 0);
      }
      return;
    }
    this.scrollRemainderX -= dxPx;
    const notches = Math.trunc(this.scrollRemainderX / SCROLL_NOTCH_VP);
    if (notches !== 0) {
      this.scrollRemainderX -= notches * SCROLL_NOTCH_VP;
      this.scrollRemainderPx = 0;
      input.wheel(0, this.modifiers, notches);
    }
  }
}


