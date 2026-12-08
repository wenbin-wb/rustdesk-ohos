/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { ColorMetrics, LengthMetrics } from '@kit.ArkUI';
import { ActionBarButton, ActionBarStyle, HdsActionBar } from '@kit.UIDesignKit';
import { SessionEffects } from './SessionEffects';

/**
 * The controls a session shows over the picture.
 *
 * Three controls, not six: the session's identity above, then a compact bar with the pointer-mode
 * toggle, the button that opens the session's sheets, and leaving. Everything else a session can do
 * -- display, quality, actions, options -- is in the sheet that primary button opens, which is the
 * same arrangement the reference client uses: a small bar of things used while looking at the
 * picture, and one panel for the rest.
 *
 * The keyboard is deliberately not on the bar. In a remote session it is used more than anything
 * else, and a control used that often should not disappear with the chrome or need a second tap:
 * it lives on the floating handle at the edge of the screen (see RemoteSessionPage.buildHandle).
 *
 * The buttons are sized down here (40vp button, 20vp icon, 56vp bar height) rather than left at
 * their defaults. The defaults are 56vp/24vp on a 72vp plate, which on a phone reads as three large
 * circles on a slab -- heavier than the desktop it is floating over. These are the component's own
 * knobs (ActionBarButton.width / iconSize, ActionBarStyle.height / spaces); nothing is hand-drawn.
 */
@Component
export struct SessionToolbar {
  /** The peer, and what the session is doing. */
  @Prop peerId: string = '';
  @Prop status: ResourceStr = '';
  @Prop statusIsError: boolean = false;
  @Prop connected: boolean = false;
  /**
   * How the session is being carried, appended to the status line once connected.
   *
   * Empty until the core's connection_ready event arrives, which is what tells this from a
   * relayed session: both say "connected", and only one of them is fast.
   */
  @Prop connectionKind: ResourceStr = '';

  /** Whether a drag moves a pointer rather than pointing at a spot. */
  @Prop trackpad: boolean = false;
  onPointerMode: () => void = () => {};
  onDisconnect: () => void = () => {};
  /** Open the session's sheet list: display, quality, actions, options. */
  onMore: () => void = () => {};

  build() {
    Column({ space: $r('app.float.space_sm') }) {
      this.buildIdentity()

      HdsActionBar({
        startButtons: [
          new ActionBarButton({
            baseIcon: this.trackpad ? $r('sys.symbol.mouse') : $r('sys.symbol.hand_tap'),
            iconFillColor: ColorMetrics.resourceColor(
              this.trackpad ? $r('app.color.brand') : $r('app.color.text_title')),
            width: LengthMetrics.vp(40),
            iconSize: LengthMetrics.vp(20),
            accessibilityText: $r('app.string.session_pointer_mode'),
            enabled: true,
            onClick: () => {
              this.onPointerMode();
            }
          })
        ],
        // The primary button opens the sheet list. It is the one control that opens something
        // rather than doing something, which is what the primary slot is for.
        primaryButton: new ActionBarButton({
          baseIcon: $r('sys.symbol.dot_grid_2x2'),
          iconFillColor: ColorMetrics.resourceColor($r('app.color.text_title')),
          width: LengthMetrics.vp(48),
          iconSize: LengthMetrics.vp(22),
          accessibilityText: $r('app.string.common_more'),
          onClick: () => {
            this.onMore();
          }
        }),
        endButtons: [
          new ActionBarButton({
            baseIcon: $r('sys.symbol.power'),
            iconFillColor: ColorMetrics.resourceColor($r('app.color.danger')),
            width: LengthMetrics.vp(40),
            iconSize: LengthMetrics.vp(20),
            accessibilityText: $r('app.string.session_disconnect'),
            onClick: () => {
              this.onDisconnect();
            }
          })
        ],
        actionBarStyle: new ActionBarStyle({
          // The bar's own plate, at a height that matches the buttons inside it. Transparent so the
          // rows above and below are the only surfaces on screen; the plate still draws its blur.
          height: LengthMetrics.vp(56),
          innerSpace: LengthMetrics.vp(12),
          startSpace: LengthMetrics.vp(8),
          endSpace: LengthMetrics.vp(8),
          backgroundColor: ColorMetrics.resourceColor(Color.Transparent)
        }),
        // Permanently expanded: with three buttons there is nothing to hide, and the control that
        // leaves the session must never be behind a "show more" tap.
        isExpand: true
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    // No surface of our own: HdsActionBar draws its plate (height, colour, blur, spaces are all
    // ActionBarStyle), and an extra card behind it painted a second surface that stretched.
    .padding({ left: 10, right: 10 })
  }

  /**
   * The peer and what the session is doing.
   *
   * Its own small surface, because it sits over the picture: the bar has a plate and dark text on a
   * bright desktop is otherwise unreadable. A chip that hugs the two lines rather than a full-width
   * card, so it covers as little of the picture as possible.
   */
  @Builder
  private buildIdentity() {
    Column({ space: $r('app.float.space_xxs') }) {
      Row({ space: $r('app.float.space_tight') }) {
        Circle()
          .width($r('app.float.status_dot'))
          .height($r('app.float.status_dot'))
          .fill(this.connected ? $r('app.color.status_online') : $r('app.color.status_offline'))
          .accessibilityLevel('no')
        Text(this.peerId)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_title'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Row({ space: $r('app.float.space_xs') }) {
        Text(this.status)
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.statusIsError ? $r('app.color.danger') : $r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .flexShrink(1)
        // How it is being carried, beside the state rather than in place of it: "connected" alone
        // reads the same whether the picture came straight from the peer or by way of a relay.
        if (this.connected && this.connectionKindIsSet()) {
          Text('·')
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_hint'))
            .flexShrink(0)
          Text(this.connectionKind)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_hint'))
            .maxLines(1)
            .flexShrink(0)
        }
      }
    }
    .alignItems(HorizontalAlign.Start)
    .constraintSize({ maxWidth: '100%' })
    .padding({
      left: $r('app.float.space_sm'), right: $r('app.float.space_sm'),
      top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs')
    })
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_pill'))
    .visualEffect(SessionEffects.panelEdge())
    // One statement to a screen reader: the dot is decoration, and the peer together with its
    // state belongs together.
    .accessibilityGroup(true)
  }

  /** Whether a transport has been reported yet. `@Prop ResourceStr` holds either kind. */
  private connectionKindIsSet(): boolean {
    return typeof this.connectionKind === 'string'
      ? this.connectionKind.length > 0
      : true;
  }
}
