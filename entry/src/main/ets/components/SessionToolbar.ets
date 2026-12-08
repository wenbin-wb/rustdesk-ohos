/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { ColorMetrics } from '@kit.ArkUI';
import { ActionBarButton, ActionBarStyle, HdsActionBar } from '@kit.UIDesignKit';
import { SessionEffects } from './SessionEffects';
import {
  QUALITY_BEST, QUALITY_BALANCED, QUALITY_LOW, QUALITY_CUSTOM,
  DISPLAY_FIT, DISPLAY_FILL, DISPLAY_ORIGINAL, DISPLAY_CUSTOM
} from '../platform/RustDeskBridge';

/**
 * The controls a session shows over the picture.
 *
 * Native components rather than a row of text buttons, which is what this replaced and which read
 * as five unrelated things rather than one control. Three parts, the way HarmonyOS does this:
 *
 *  * the session's identity, as a line of text with its state;
 *  * two icon buttons for what is used constantly -- the keyboard, and everything else;
 *  * one primary icon button for leaving.
 *
 * "Everything else" is a Menu, the platform's own popup, and it is also what the original client
 * uses: its session toolbar is a popup menu holding the same grouped commands. A Menu with
 * SubMenus is the native equivalent of that popup, so the two agree on both shape and content.
 *
 * Icons are SymbolGlyph with the system symbol set, or the one drawable the app already ships for
 * disconnecting -- all of them in use elsewhere in this app, so none of them is a guess about what
 * the symbol library contains.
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
  @Prop keyboardOpen: boolean = false;
  /** Which quality and fit are in force, so the menu can mark them. */
  @Prop quality: string = QUALITY_BALANCED;
  @Prop displayMode: number = DISPLAY_FIT;
  @Prop fullscreen: boolean = false;

  onKeyboard: () => void = () => {};
  /** Whether a drag moves a pointer rather than pointing at a spot. */
  @Prop trackpad: boolean = false;
  onPointerMode: () => void = () => {};
  onDisconnect: () => void = () => {};
  onQuality: (value: string) => void = () => {};
  /** Open the quality sheet, rather than naming a quality outright. */
  onQualitySheet: () => void = () => {};
  /** Open the display sheet: fit, fill, original, custom, full screen. */
  onDisplaySheet: () => void = () => {};
  onDisplayMode: (mode: number) => void = () => {};
  onDisplayScale: () => void = () => {};
  onOptions: () => void = () => {};
  /** Open the actions sheet: trackpad, refresh, reset view, restart, and the rest. */
  onActions: () => void = () => {};
  /**
   * Whether the bar's menu is showing.
   *
   * The menu is opened by the primary button's own tap, so it has to be a value this component
   * owns rather than something the framework tracks on its own.
   */
  @State private menuOpen: boolean = false;

  build() {
    // The platform's action bar, with the session's identity above it.
    //
    // The bar was a hand-built Row of six controls on a card. What it brings instead: the round
    // button shape and its shadow, the press and focus states, the blur strategy, and the
    // expand/collapse behaviour -- none of which this file had to draw.
    //
    // The arrangement is deliberately not the old one. An action bar holds icon buttons only, so
    // the identity line (which peer, how it is connected, what state) cannot live inside it. It
    // sits beside the bar instead, taking the room the bar does not need: the bar is a fixed width
    // and the panel is not, so the space is there for the taking.
    Row({ space: $r('app.float.space_sm') }) {
      this.buildIdentity()

      HdsActionBar({
        // Quality and display first: the two a session is adjusted with, and the reason the
        // original client keeps them on the bar rather than two menus deep.
        startButtons: [
          new ActionBarButton({
            baseIcon: $r('sys.symbol.display'),
            iconFillColor: ColorMetrics.resourceColor(
              this.displayMode !== DISPLAY_FIT || this.fullscreen
                ? $r('app.color.brand')
                : $r('app.color.text_title')),
            accessibilityText: $r('app.string.session_display'),
            onClick: () => {
              this.onDisplaySheet();
            }
          }),
          new ActionBarButton({
            baseIcon: $r('sys.symbol.performance'),
            iconFillColor: ColorMetrics.resourceColor($r('app.color.text_title')),
            accessibilityText: $r('app.string.session_quality'),
            onClick: () => {
              this.onQualitySheet();
            }
          }),
          new ActionBarButton({
            baseIcon: this.trackpad ? $r('sys.symbol.mouse') : $r('sys.symbol.hand_tap'),
            iconFillColor: ColorMetrics.resourceColor(
              this.trackpad ? $r('app.color.brand') : $r('app.color.text_title')),
            accessibilityText: $r('app.string.session_pointer_mode'),
            enabled: true,
            onClick: () => {
              this.onPointerMode();
            }
          })
        ],
        endButtons: [
          new ActionBarButton({
            baseIcon: $r('sys.symbol.keyboard'),
            iconFillColor: ColorMetrics.resourceColor(
              this.keyboardOpen ? $r('app.color.brand') : $r('app.color.text_title')),
            accessibilityText: $r('app.string.session_keyboard_show'),
            onClick: () => {
              this.onKeyboard();
            }
          }),
          // Leaving is the one destructive control on this bar, and it belongs here rather than
          // inside the menu. It was moved into the menu when this bar was rebuilt and that was
          // wrong: a destructive action that a user goes looking for is worse hidden than one tap
          // away, and it already asks for confirmation before doing anything.
          new ActionBarButton({
            baseIcon: $r('sys.symbol.power'),
            iconFillColor: ColorMetrics.resourceColor($r('app.color.danger')),
            accessibilityText: $r('app.string.session_disconnect'),
            onClick: () => {
              this.onDisconnect();
            }
          })
        ],
        // The menu is the primary button: it is the one that opens something rather than doing
        // something, and the bar gives it the emphasis a primary control gets.
        primaryButton: new ActionBarButton({
          baseIcon: $r('sys.symbol.dot_grid_2x2'),
          altIcon: $r('sys.symbol.xmark'),
          iconFillColor: ColorMetrics.resourceColor($r('app.color.text_title')),
          accessibilityText: $r('app.string.session_more'),
          onClick: () => {
            this.menuOpen = !this.menuOpen;
          }
        }),
        actionBarStyle: new ActionBarStyle({
          // The bar's own surface is transparent so the panel below paints it: two surfaces
          // stacked is the double-shadow look the system's own bar avoids.
          backgroundColor: ColorMetrics.resourceColor(Color.Transparent)
        }),
        isExpand: this.menuOpen
      })
        .bindMenu(this.menuOpen, this.buildMenu(), {
          onDisappear: () => {
            this.menuOpen = false;
          }
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({
      left: 10, right: 10, top: $r('app.float.space_sm'), bottom: $r('app.float.space_sm')
    })
    // One surface for the whole control rather than a background per button: separate cards in a
    // row is what made the previous version read as disconnected pieces.
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_pill'))
    // The system's feathered edge, so the panel reads as a surface above the picture rather than a
    // rectangle painted on it.
    .visualEffect(SessionEffects.panelEdge())
  }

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
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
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

  /**
   * The commands, grouped the way the original client groups them.
   */
  @Builder
  private buildMenu() {
    Menu() {
      // Two entries, and the codec list is not one of them.
      //
      // The codec group is a session setting like the ones in the options sheet, and it has been
      // the largest thing in this menu: five rows above two commands, which together ran past the
      // top edge of the screen. The commands below it were in the tree and could not be pressed.
      // Capping the menu's height only clipped them instead of making it scroll.
      //
      // The codec choice lives in the options sheet now, where the other session settings are and
      // where the sheet has room to scroll. What is left here is what has nowhere else to be.
      //
      // Quality and display are not here either: they have their own buttons on the bar.
      MenuItem({ content: $r('app.string.session_actions') })
        .onClick(() => {
          this.onActions();
        })

      MenuItem({ content: $r('app.string.session_options') })
        .onClick(() => {
          this.onOptions();
        })
    }
  }
}
