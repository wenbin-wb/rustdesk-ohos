/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { SymbolGlyphModifier } from '@kit.ArkUI';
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
  /** The codecs the peer can be asked for, and the one in force. */
  @Prop codecs: string[] = [];
  /**
   * Whether the bar's menu is showing.
   *
   * The menu is opened by the same tap that lights the button -- see moreButton -- so it has to be
   * a value the button owns rather than something the framework tracks on its own.
   */
  @State private menuOpen: boolean = false;
  @Prop codec: string = 'auto';
  onCodec: (value: string) => void = () => {};
  /** Which control has a finger on it, so its light can come up. */
  @State private pressed: string = '';
  /**
   * Whether the bar has to fit in a narrow window.
   *
   * Seven controls and a name do not fit across a phone held upright: the fixed part measures about
   * 350 vp and a portrait phone is 360, which leaves the name nothing and pushes the last control
   * off the edge. Below the md breakpoint the mode switch loses its word and the name keeps its
   * room. The word is worth having when there is space for it, and the mode is still legible from
   * the button's lit state.
   */
  @Prop compact: boolean = false;

  build() {
    Row({ space: $r('app.float.space_tight') }) {
      this.buildIdentity()

      // What the picture looks like, on the bar rather than in the menu.
      //
      // These two are the ones a session is adjusted with -- a slow connection wants a lower
      // quality, a differently shaped screen wants another fit -- and they were two taps deep in a
      // menu that is two taps deep. The original's mobile bar carries a display button for the same
      // reason.
      this.iconButton('display', $r('sys.symbol.display'), $r('app.string.session_display'),
        this.displayMode !== DISPLAY_FIT || this.fullscreen, () => {
          this.onDisplaySheet();
        })

      this.iconButton('quality', $r('sys.symbol.performance'), $r('app.string.session_quality'),
        false, () => {
          this.onQualitySheet();
        })

      this.iconButton('keyboard', $r('sys.symbol.keyboard'), $r('app.string.session_keyboard_show'),
        this.keyboardOpen, () => {
          this.onKeyboard();
        })

      // Touch or mouse, named and one press away.
      //
      // The one setting that changes what every gesture means, and it has been in three places: a
      // menu three levels down, an icon on this bar that looked like the others, and finally a chip
      // floating over the picture. It says which mode is in force in words, here, where the rest of
      // the session's controls live.
      this.modeButton()

      // The Menu hangs off this button, and holds everything the original client's popup holds.
      // Its own builder rather than the shared one: an attribute cannot be attached to a @Builder
      // call, so the binding has to be inside.
      this.moreButton()

      // A system symbol, not the SVG that was here. That one is filled hard white, and SymbolGlyph
      // takes a symbol rather than an image resource -- so the button was there, was tappable, and
      // drew nothing at all.
      this.iconButton('disconnect', $r('sys.symbol.power'),
        $r('app.string.session_disconnect'), false, () => {
          this.onDisconnect();
        })
    }
    .width('100%')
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
   * One control.
   *
   * A round icon button at the platform's minimum touch target, filled when its state is on so the
   * keyboard reads as toggled rather than merely present.
   */
  @Builder
  private iconButton(key: string, icon: Resource, label: Resource, active: boolean,
                    action: () => void) {
    // Normal rather than Circle: a Circle button takes a label rather than a child, so an icon
    // inside one does not compile. The round shape is the corner radius.
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      SymbolGlyph(icon)
        .fontSize($r('app.float.font_title'))
        .fontColor([active ? $r('app.color.on_brand') : $r('app.color.text_title')])
    }
    .width($r('app.float.control_height'))
    .height($r('app.float.control_height'))
    // Half the side, so the control is a circle: DESIGN.md §4 treats that as geometry, not a style
    // choice, and radius_pill (16) would leave it a rounded square.
    .borderRadius($r('app.float.radius_round'))
    .backgroundColor(active ? $r('app.color.brand') : Color.Transparent)
    // The system's point light, brought up under the finger and left lit for a control that is on,
    // so a toggle and a press are told apart by the same effect.
    .visualEffect(SessionEffects.control(active || this.pressed === key,
      $r('app.color.brand')))
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = key;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = '';
      }
    })
    .accessibilityText(label)
    .onClick(action)
  }

  /**
   * The pointer mode, as a word rather than a silhouette.
   *
   * A hand and a mouse are told apart at a glance only by someone who already knows which is which,
   * and the difference between the two modes is not visible at all until it is written down: a tap
   * lands where the finger is in one and where the pointer is in the other.
   */
  @Builder
  private modeButton() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 5 }) {
        SymbolGlyph(this.trackpad ? $r('sys.symbol.mouse') : $r('sys.symbol.hand_tap'))
          .fontSize($r('app.float.font_body'))
          .fontColor([this.trackpad ? $r('app.color.on_brand') : $r('app.color.text_title')])
        if (!this.compact) {
          Text(this.trackpad ? $r('app.string.mode_mouse') : $r('app.string.mode_touch'))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.trackpad ? $r('app.color.on_brand') : $r('app.color.text_title'))
        }
      }
    }
    .height($r('app.float.control_height'))
    .width(this.compact ? $r('app.float.control_height') : undefined)
    .padding({
      left: this.compact ? 0 : $r('app.float.space_md'),
      right: this.compact ? 0 : $r('app.float.space_md')
    })
    .borderRadius($r('app.float.radius_round'))
    .backgroundColor(this.trackpad ? $r('app.color.brand') : Color.Transparent)
    .visualEffect(SessionEffects.control(this.trackpad || this.pressed === 'pointer',
      $r('app.color.brand')))
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = 'pointer';
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = '';
      }
    })
    .accessibilityText($r('app.string.session_pointer_mode'))
    .onClick(() => {
      this.onPointerMode();
    })
  }

  /** The same shape as the others, carrying the menu. */
  @Builder
  private moreButton() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
        .fontSize($r('app.float.font_title'))
        .fontColor([$r('app.color.text_title')])
    }
    .width($r('app.float.control_height'))
    .height($r('app.float.control_height'))
    .borderRadius($r('app.float.radius_round'))
    .backgroundColor(Color.Transparent)
    .visualEffect(SessionEffects.control(this.pressed === 'more', $r('app.color.brand')))
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = 'more';
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = '';
      }
    })
    .accessibilityText($r('app.string.session_more'))
    // The controlled form of bindMenu, driven by this button's own click.
    //
    // The uncontrolled `bindMenu(this.buildMenu())` never opened. Every other control in this bar
    // calls `onClick` and works, and this was the only one that did not -- so the menu was waiting
    // for a click recogniser the Button never got. Having the click set the flag, and the flag open
    // the menu, removes the guesswork: the same tap that lights the button opens the menu.
    .onClick(() => {
      this.menuOpen = !this.menuOpen;
    })
    .bindMenu(this.menuOpen, this.buildMenu(), {
      onDisappear: () => {
        this.menuOpen = false;
      }
    })
  }

  /** A codec as a user reads it, rather than as the core names it. */
  private codecLabel(name: string): Resource {
    switch (name) {
      case 'h264': return $r('app.string.codec_h264');
      case 'h265': return $r('app.string.codec_h265');
      case 'vp8': return $r('app.string.codec_vp8');
      case 'av1': return $r('app.string.codec_av1');
      default: return $r('app.string.codec_auto');
    }
  }

  /**
   * A menu entry, marked when it is the one in force.
   *
   * The original client's menus are radio buttons rather than commands, and a list of five ways to
   * fit a picture with nothing saying which is in use is a list the user has to remember the
   * meaning of. MenuItem takes a symbol only through the modifier, not through startIcon.
   */
  private entry(label: Resource, chosen: boolean): MenuItemOptions {
    return chosen
      ? { content: label, symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.checkmark')) }
      : { content: label };
  }

  /** The commands, grouped the way the original client groups them. */
  @Builder
  private buildMenu() {
    Menu() {
      // Quality and display are not here.
      //
      // They have their own buttons on the bar, and a menu that repeated them ran to seventeen
      // entries and four headings -- taller than the screen, so its last group was cut off and the
      // entries in it could not be reached at all. A menu should hold what has nowhere else to be.

      // Only when the peer offered alternatives. A group holding one entry is not a choice.
      if (this.codecs.length > 0) {
        MenuItemGroup({ header: $r('app.string.session_codec') }) {
          MenuItem(this.entry($r('app.string.codec_auto'), this.codec === 'auto'))
            .onClick(() => {
              this.onCodec('auto');
            })
          ForEach(this.codecs, (name: string) => {
            MenuItem(this.entry(this.codecLabel(name), this.codec === name))
              .onClick(() => {
                this.onCodec(name);
              })
          }, (name: string) => name)
        }
      }

      // One entry, not eight.
      //
      // These were eight rows in this menu and, with the codec list, made it taller than the
      // screen -- the last group was cut off and its rows could not be pressed at all. They have a
      // sheet of their own, which scrolls and has room for the labels the menu was abbreviating.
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
