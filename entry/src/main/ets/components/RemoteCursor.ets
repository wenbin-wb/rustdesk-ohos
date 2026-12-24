/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { image } from '@kit.ImageKit';
import { desktopRect, desktopScale } from '../platform/RemoteInput';
import { DisplaySize } from '../platform/RustDeskBridge';

/**
 * The smallest the pointer is drawn, in the units the layout uses.
 *
 * Not a style choice: below this it cannot be found on a phone screen, and a pointer nobody can
 * find is the same as no pointer at all. It only comes into play when the desktop is scaled down a
 * long way -- a 32 pixel pointer on a display fitted at one sixth lands at five.
 */
const MIN_POINTER_VP = 5;

/** How much larger the pointer is drawn when zooming is on. */
const ZOOM_FACTOR = 2;

/** The arrow drawn when the peer has not sent a bitmap of its own. */
const FALLBACK_WIDTH_VP = 12;
const FALLBACK_HEIGHT_VP = 18;

/** One of the peer's pointers, ready to draw. */
export interface CursorShape {
  bitmap: image.PixelMap;
  /** The pixel of the bitmap that clicks -- the arrow's tip. */
  hotX: number;
  hotY: number;
  width: number;
  height: number;
}

/**
 * Where the pointer is, handed from the page to the overlay.
 *
 * The overlay draws itself, so updates arrive as calls rather than as reactive state. That matters
 * more than it looks: the pointer moves on every touch event, and holding its position in the
 * page's `@State` rebuilt the whole session page on each one -- every gesture, every frame of a
 * drag. A plain method call redraws one small canvas instead.
 *
 * Callbacks rather than a receiving interface: the page owns one of these and the overlay registers
 * with it, and nothing here is reactive state, so pushing a position through it costs a redraw and
 * nothing else.
 */
export class CursorFeed {
  private onMove: ((x: number, y: number) => void) | null = null;
  private onShape: ((shape: CursorShape | null) => void) | null = null;
  private onHide: (() => void) | null = null;
  /**
   * What has arrived, kept even when nothing is listening.
   *
   * The peer sends its pointer in the first moments of a session -- the bitmap right after the
   * connection is up, the position right after that -- and the overlay is built around the same
   * time. Updates that arrived while no overlay was listening used to be dropped, and the bitmap is
   * sent once: the session then drew the fallback arrow for its whole length. Measured on device:
   * the arrow was there, in the right place, and the peer's own pointer never appeared.
   */
  private lastX: number = 0;
  private lastY: number = 0;
  private placed: boolean = false;
  private shape: CursorShape | null = null;

  /**
   * Start listening, and replay whatever arrived before.
   *
   * Returns a token for [`detach`], so an overlay that is replaced cannot take the newer one's
   * registration with it -- which is exactly what a plain "set the sink to null on disappear" does
   * when the framework builds the new component before disposing the old one.
   */
  attach(onMove: (x: number, y: number) => void, onShape: (shape: CursorShape | null) => void,
         onHide: () => void): number {
    this.onMove = onMove;
    this.onShape = onShape;
    this.onHide = onHide;
    this.token += 1;
    if (this.shape !== null) {
      onShape(this.shape);
    }
    if (this.placed) {
      onMove(this.lastX, this.lastY);
    }
    return this.token;
  }

  detach(token: number): void {
    if (token !== this.token) {
      return;
    }
    this.onMove = null;
    this.onShape = null;
    this.onHide = null;
  }

  move(x: number, y: number): void {
    this.lastX = x;
    this.lastY = y;
    this.placed = true;
    const sink = this.onMove;
    if (sink !== null) {
      sink(x, y);
    }
  }

  setShape(shape: CursorShape | null): void {
    this.shape = shape;
    const sink = this.onShape;
    if (sink !== null) {
      sink(shape);
    }
  }

  hide(): void {
    this.placed = false;
    const sink = this.onHide;
    if (sink !== null) {
      sink();
    }
  }

  private token: number = 0;
}

/**
 * The peer's own pointer, drawn over the desktop.
 *
 * The picture the peer sends does not contain its cursor: RustDesk sends the pointer separately, as
 * a small bitmap plus a position, so the client can draw it without waiting for a whole frame. A
 * client that ignores those events shows a desktop whose pointer never moves, so a tap appears to
 * do nothing even when it lands.
 *
 * Drawn with a `Canvas` rather than an `Image` node: an `Image` of the same decoded bitmap was
 * measured on device to draw nothing at all, while the drawing commands on a canvas are the path
 * the reference client's own renderer takes (it paints the bitmap onto a canvas too). The peer's
 * bitmap is used when it has arrived; until it does, an arrow of the same shape is drawn so that
 * the pointer is never missing.
 */
@ComponentV2
export struct RemoteCursor {
  /**
   * Where the pointer is, pushed by the page; see CursorFeed.
   *
   * `@Param` rather than a plain member: V2 does not let a parent initialize a plain member, and
   * this one is owned by the page. It is only read here -- the overlay calls methods on it -- which
   * is exactly what @Param allows.
   */
  @Param feed: CursorFeed = new CursorFeed();
  /** The peer's desktop size, in its own coordinates. */
  @Param displayWidth: number = 0;
  @Param displayHeight: number = 0;
  /** The rect this overlay covers, in the units the layout uses. */
  @Param areaWidth: number = 0;
  @Param areaHeight: number = 0;
  /**
   * How the renderer is fitting the desktop into that rect, and the scale it uses when the mode is
   * the custom one.
   *
   * The pointer is drawn at the same scale as the picture, so this has to be the renderer's answer
   * rather than an assumption: with the fit assumed, a pinch or another display mode moved the
   * picture without moving the pointer.
   */
  @Param displayMode: number = 0;
  @Param displayScale: number = 100;
  /** Pan of the zoomed desktop in vp, the same shift the renderer applies in pixels. */
  @Param panX: number = 0;
  @Param panY: number = 0;
  /**
   * Whether the pointer is drawn enlarged.
   *
   * The original client's "zoom cursor" option, for a display whose pixels are much smaller than
   * the ones it is being shown on: a pointer that is the right size for the peer's screen is a
   * speck on a phone.
   */
  @Param zoom: boolean = false;
  /**
   * Whether the pointer is drawn at all.
   *
   * Mirrors the session's show-remote-cursor option in trackpad mode. When the peer sends its
   * pointer separately (instead of embedding it in the picture), draw it here. In touchscreen mode
   * the finger is the pointer, so the page keeps this false; it used to be hard-wired false in
   * both modes, which made the switch do nothing and left trackpad mode without a visible pointer.
   */
  @Param visible: boolean = false;

  /**
   * One full repaint for every change the canvas cannot see for itself.
   *
   * All eight @Param members above decide where the pointer is drawn, how large it is and whether
   * it is drawn at all; a change to any of them leaves whatever the canvas already holds out of
   * date. In V1 that was one watch callback per member; V2 monitors them together, so an update
   * that changes several of them clears and repaints once instead of once per member.
   *
   * `monitor` is unused on purpose: the repaint reads the current values, it does not need the
   * before/after pair.
   */
  @Monitor('displayMode', 'displayWidth', 'displayHeight', 'areaWidth', 'areaHeight', 'displayScale',
    'visible', 'zoom', 'panX', 'panY')
  onGeometryChanged(monitor: IMonitor): void {
    this.repaint();
  }

  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;
  /** The last position the peer named, in its own pixels. */
  private posX: number = 0;
  private posY: number = 0;
  private placed: boolean = false;
  private shape: CursorShape | null = null;
  /** The registration token from the feed, so a replaced overlay cannot detach the new one. */
  private token: number = 0;
  /** The box the pointer was last drawn in, so the next repaint erases exactly that. */
  private drawnX: number = 0;
  private drawnY: number = 0;
  private drawnW: number = 0;
  private drawnH: number = 0;

  aboutToAppear(): void {
    this.token = this.feed.attach(
      (x: number, y: number) => {
        this.posX = x;
        this.posY = y;
        this.placed = true;
        this.paint();
      },
      (shape: CursorShape | null) => {
        this.shape = shape;
        this.paint();
      },
      () => {
        this.placed = false;
        this.paint();
      });
  }

  aboutToDisappear(): void {
    this.feed.detach(this.token);
  }

  build() {
    Canvas(this.ctx)
      .width('100%')
      .height('100%')
      // The overlay sits above the surface, so without this it takes the touches meant for the
      // desktop. It is decoration: the pointer is drawn where the peer says it is, and every
      // gesture belongs to the surface underneath.
      //
      // Transparent rather than None. None reads as "this does not respond", but measured on
      // device it also stops the sibling underneath from responding: with the overlay in place the
      // surface's touch handler was never entered, and with the overlay removed every tap arrived.
      // Transparent is the mode whose contract is that the sibling below responds as well.
      .hitTestBehavior(HitTestMode.Transparent)
      .onReady(() => {
        this.ready = true;
        this.paint();
      })
  }

  /** Redraw after a change the canvas cannot see for itself. */
  repaint(): void {
    // Geometry this time, not position: the last drawn box is in the old coordinate system, so
    // erasing it would leave a ring where the pointer used to be. One full clear, once per change.
    if (this.ready && this.areaWidth > 0 && this.areaHeight > 0) {
      this.ctx.clearRect(0, 0, this.areaWidth, this.areaHeight);
      this.drawnW = 0;
      this.drawnH = 0;
    }
    this.paint();
  }

  private paint(): void {
    if (!this.ready) {
      return;
    }
    const width = this.areaWidth;
    const height = this.areaHeight;
    if (width <= 0 || height <= 0) {
      return;
    }
    // The whole overlay is cleared, not just the box the pointer was last drawn in.
    //
    // The box is cheaper -- a million and a half pixels instead of a few hundred -- and it was what
    // this did until a pointer was seen twice on screen at once: one at the current position and a
    // ghost at an older one. Any path that drew without a matching erase leaves that ghost, and a
    // ghost is indistinguishable from "the remote has two cursors". A canvas fill is a GPU
    // operation; correctness first, and it is not the cost that makes a drag feel heavy.
    this.ctx.clearRect(0, 0, width, height);
    if (!this.visible || !this.placed || this.displayWidth <= 0 || this.displayHeight <= 0) {
      return;
    }

    const display: DisplaySize = { width: this.displayWidth, height: this.displayHeight };
    // One frame pixel is this many vp. The custom scale is stated in frame pixels, everything this
    // canvas draws is in vp, and the pointer is only in the right place at the right size when the
    // two are reconciled here.
    const pxToVp = this.getUIContext().px2vp(1);
    const desktop = desktopRect(width, height, display, this.displayMode, this.displayScale, pxToVp,
      this.panX, this.panY);
    const scale = desktopScale(width, height, display, this.displayMode, this.displayScale, pxToVp);
    if (scale <= 0 || desktop.w <= 0 || desktop.h <= 0) {
      return;
    }

    // The bitmap is drawn at the size it has in the picture -- the same scale the desktop is
    // fitted at, doubled when the cursor is being zoomed. Below a floor it is enlarged instead,
    // and the hotspot is enlarged with it so the tip still lands where the peer says.
    const sourceWidth = this.shape !== null ? this.shape.width : FALLBACK_WIDTH_VP;
    const sourceHeight = this.shape !== null ? this.shape.height : FALLBACK_HEIGHT_VP;
    let drawScale = scale * (this.zoom ? ZOOM_FACTOR : 1);
    if (sourceWidth * drawScale < MIN_POINTER_VP) {
      drawScale = MIN_POINTER_VP / sourceWidth;
    }
    const drawWidth = sourceWidth * drawScale;
    const drawHeight = sourceHeight * drawScale;
    const hotX = this.shape !== null ? this.shape.hotX * drawScale : 0;
    const hotY = this.shape !== null ? this.shape.hotY * drawScale : 0;
    const x = desktop.x + this.posX * scale - hotX;
    const y = desktop.y + this.posY * scale - hotY;

    // Remembered before drawing, so the next erase covers exactly this box; the outline of the
    // arrow is why the box is grown a little rather than measured.
    const margin = 2;
    this.drawnX = x - margin;
    this.drawnY = y - margin;
    this.drawnW = drawWidth + margin * 2;
    this.drawnH = drawHeight + margin * 2;

    if (this.shape !== null) {
      this.ctx.drawImage(this.shape.bitmap, x, y, drawWidth, drawHeight);
      return;
    }
    this.drawArrow(x, y, drawWidth, drawHeight);
  }

  /**
   * The arrow drawn when no bitmap has arrived.
   *
   * White with a dark edge, in the proportions of the arrow every desktop uses, so the pointer reads
   * on a light wallpaper and on a dark one. Scalars are fractions of the box, which is what keeps
   * the tip at the hotspot for any size the desktop scales it to.
   */
  private drawArrow(x: number, y: number, width: number, height: number): void {
    const ctx = this.ctx;
    const px = (v: number) => x + v * width;
    const py = (v: number) => y + v * height;
    ctx.beginPath();
    ctx.moveTo(px(0.02), py(0.02));
    ctx.lineTo(px(0.02), py(0.88));
    ctx.lineTo(px(0.26), py(0.64));
    ctx.lineTo(px(0.42), py(0.99));
    ctx.lineTo(px(0.56), py(0.92));
    ctx.lineTo(px(0.40), py(0.58));
    ctx.lineTo(px(0.70), py(0.58));
    ctx.closePath();
    ctx.fillStyle = '#FFFFFF';
    ctx.fill();
    ctx.lineWidth = Math.max(width * 0.09, 0.4);
    ctx.strokeStyle = '#000000';
    ctx.stroke();
  }
}
