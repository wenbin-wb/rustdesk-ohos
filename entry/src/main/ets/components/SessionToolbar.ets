/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { ColorMetrics } from '@kit.ArkUI';
import { ActionBarButton, ActionBarStyle, HdsActionBar } from '@kit.UIDesignKit';
import { SessionEffects } from './SessionEffects';
import {
  QUALITY_BALANCED,
  DISPLAY_FIT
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
    // The identity gets its own line rather than sitting beside the bar. Beside it, the bar's own
    // width (six buttons at 168vp plus the gaps, about 1317vp) left the identity nothing: on the
    // emulator's 1256px-wide screen the text column measured 0 wide and only its status dot was
    // visible, and the bar itself overflowed the right edge -- the power button was clipped to a
    // 24px sliver that could not be tapped, so the session could not be left from the bar at all.
    //
    // Two buttons were moved into the menu for the same reason: quality and display have their own
    // sheets, which the menu now opens, and the bar keeps the four controls that are used while
    // looking at the picture -- pointer mode, keyboard, more, and leaving.
    Column({ space: $r('app.float.space_sm') }) {
      this.buildIdentity()

      HdsActionBar({
        // The pointer-mode toggle is the one control that changes how the next touch behaves, so it
        // stays on the bar rather than one level down.
        startButtons: [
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
        // Permanently expanded. The bar's collapse state was tied to the menu being open, which
        // meant the session opened with a single button on it: keyboard, pointer mode and --
        // worst -- leaving were all one tap away behind a control that does not say it hides them.
        // With four buttons on the bar there is room for all of them at once.
        isExpand: true
      })
        .bindMenu(this.menuOpen, this.buildMenu(), {
          onDisappear: () => {
            this.menuOpen = false;
          }
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    // No surface of our own.
    //
    // HdsActionBar draws its own backing plate: its height, background colour, blur material and the
    // spaces around the buttons are all ActionBarStyle, and its default material is the one the
    // system uses for a floating bar over content. Wrapping it in a card of ours painted a second
    // surface behind it -- and, as a full-width child of a bottom-aligned column, that card also
    // stretched: measured on the emulator in landscape, the white panel was 683px of the 1256px
    // screen (54%) while its contents came to about 300px. What the bar needs from this file is a
    // column to sit in, nothing more.
    .padding({ left: 10, right: 10 })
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
    }
    .alignItems(HorizontalAlign.Start)
    // The whole width of the panel, on its own line: sharing the row with the action bar left this
    // column 0 wide (see build()).
    .constraintSize({ maxWidth: '100%' })
    // Its own small surface, because it sits over the picture: the bar below has a backing plate,
    // and dark text on a bright desktop is otherwise unreadable. A chip rather than a full-width
    // card so it hugs the two lines instead of covering the picture.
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

  /**
   * The commands, grouped the way the original client groups them.
   */
  @Builder
  private buildMenu() {
    Menu() {
      // Two rows that open the two sheets which used to have buttons on the bar, then the two
      // command groups.
      //
      // Display and quality left the bar because the bar could not hold them and the other four
      // controls at once on a phone-width screen (see build()). They are still one tap from the
      // picture, and the menu is where the original client keeps the less frequent commands.
      //
      // The codec group is not here: it is a session setting like the ones in the options sheet,
      // and it has been the largest thing in this menu -- five rows above two commands, which
      // together ran past the top edge of the screen. It lives in the options sheet now, where
      // the other session settings are and where the sheet has room to scroll.
      MenuItem({ content: $r('app.string.session_display') })
        .onClick(() => {
          this.onDisplaySheet();
        })

      MenuItem({ content: $r('app.string.session_quality') })
        .onClick(() => {
          this.onQualitySheet();
        })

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
