/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import {
  HdsListItemCard, PrefixCustomBuilder, SuffixCustomBuilder
} from '@kit.UIDesignKit';
/**
 * One device, as a card.
 *
 * The platform's HdsListItemCard with this row's own content in its slots, rather than a hand-built
 * Row. The card brings the surface, the corner, the pressed and focused states and the measurement
 * of its leading and trailing slots; the custom builders keep the parts this app draws itself --
 * the platform mark, the password key and tag dots, and the presence dot.
 *
 * Extracted from the address book so both lists that show devices can show them the same way. The
 * home page's recent and local-network lists were plain text rows while the address book drew a
 * platform icon, the device's name, its hostname and id, tag dots and a presence dot -- the same
 * device twice, looking like two different things depending on which tab it was seen from.
 *
 * The card owns the whole row, so the two pages cannot drift apart again. What differs between them
 * is passed in: the trailing menu is empty on the home page, where the row's tap is the only action,
 * and the tag dots are empty where the list has no tags to show.
 */

/** The icon for a platform. An unknown platform still gets one, so the rows stay aligned. */
export function platformIcon(platform: string): Resource {
  if (platform === 'Windows') {
    return $r('app.media.platform_win');
  }
  if (platform === 'Mac OS') {
    return $r('app.media.platform_mac');
  }
  if (platform === 'Android') {
    return $r('app.media.platform_android');
  }
  // HarmonyOS is its own platform on the wire, and a peer running this app reports it. Falling
  // through to the Linux mark made two different systems look like one.
  if (platform === 'HarmonyOS' || platform === 'OpenHarmony') {
    return $r('app.media.platform_harmony');
  }
  return $r('app.media.platform_linux');
}

/** How many tag dots fit on a card before the rest are counted. */
const TAG_DOTS_MAX = 5;

/**
 * The colours a tag without a colour of its own is drawn in.
 *
 * These were Material Design's primaries, which is a different system's palette and reads as one:
 * twelve hues at whatever lightness that system chose. These are the platform's own, eight of them,
 * sitting in the same range as the brand blue. The resource names are what the rest of the app uses
 * for colour, so a change to the palette is a change to the theme and not to this file.
 */
const TAG_PALETTE: Resource[] = [
  $r('app.color.avatar_1'), $r('app.color.avatar_2'), $r('app.color.avatar_3'),
  $r('app.color.avatar_4'), $r('app.color.avatar_5'), $r('app.color.avatar_6'),
  $r('app.color.avatar_7'), $r('app.color.avatar_8')
];

/**
 * A tag's colour when the account did not give it one.
 *
 * Derived from the name so it is stable: the same tag is the same colour on every device and after
 * every reload, which is what makes the dots readable as a key.
 */
export function derivedTagColor(tag: string): Resource {
  let hash = 0;
  for (let i = 0; i < tag.length; i++) {
    hash = (hash * 31 + tag.charCodeAt(i)) | 0;
  }
  const index = Math.abs(hash) % TAG_PALETTE.length;
  return TAG_PALETTE[index];
}

@ComponentV2
export struct PeerCard {
  /** What the device is called: the user's own alias when there is one. */
  @Param title: string = '';
  /**
   * The hostname, which gives way when the line is too long.
   *
   * Split from the id rather than passed as "hostname · id": the id is what a user reads out and
   * types into another client, so it must survive a long hostname. See buildTextBlock.
   */
  @Param subtitle: string = '';
  /** The device id, grouped as the rest of the app groups it. Never truncated. */
  @Param idText: string = '';
  @Param platform: string = '';
  @Param online: boolean = false;
  /**
   * Whether presence is known for this row.
   *
   * False on lists that have no presence to report. A dot is not a neutral thing to draw: it says
   * either "online" or "offline", and a grey dot on a device that is simply unknown claims the
   * second. Where the answer is not known, the row says nothing.
   */
  @Param showPresence: boolean = true;
  /** Whether this device holds a password, which is shown as a key beside its name. */
  @Param hasPassword: boolean = false;
  @Param tags: string[] = [];

  /** Called when the row itself is tapped. */
  @Event onConnect: () => void = () => {};

  /**
   * A tag's colour, where the account gave it one.
   *
   * `@Param`, not a plain member: V2 does not let a parent initialize a plain member, and this card
   * only reads it -- the address book replaces the whole map when it reloads.
   */
  @Param tagColors: Record<string, string> = {};

  /**
   * The trailing menu. The control is drawn only when there is something to put in it, so the home
   * page's rows, which have no per-device actions, do not carry a menu that opens onto nothing.
   */
  @Param menuItems: MenuElement[] = [];

  /**
   * The row as one sentence, for a screen reader.
   *
   * Without it a row is read as four unrelated pieces -- name, id, and two glyphs that are
   * deliberately hidden from the reader -- so the row's own tap target has nothing to announce.
   */
  @Param a11yText: string = '';

  build() {
    // The platform's list card, with this row's own content in its slots.
    //
    // A hand-built Row before: icon, column of texts, dots, glyph, menu, plus its own padding,
    // background, radius and press treatment. The card supplies all of that -- the surface, the
    // corner, the pressed and focused states, the measurement of the leading and trailing slots --
    // and the three custom builders keep the parts this app actually needs to draw itself.
    //
    // The trailing menu stays outside the card's own slots: it is a control, and the card's suffix
    // is where a status goes, not where a menu hangs.
    Row({ space: 0 }) {
      HdsListItemCard({
        prefixItem: new PrefixCustomBuilder(() => {
          this.buildPlatformIcon()
        }),
        textItem: {
          // The card's customBuilder for this slot takes precedence over every other text option
          // in it -- so the name and subtitle have to be drawn here too, not left to
          // primaryText/secondaryText. Setting only those and a builder put the icon and the dots
          // on screen with no text between them.
          customBuilder: () => {
            this.buildTextBlock()
          }
        },
        // Both trailing marks go in the one suffix slot: the card's C area takes a single item,
  // and this row has two -- presence and, on the lists that have per-device actions, the menu.
        suffixItem: new SuffixCustomBuilder(() => {
          this.buildTrailing()
        }),
        onClick: () => {
          this.onConnect();
        }
      })
        .layoutWeight(1)
    }
    .width('100%')
    // One row, one statement. The pieces inside are read separately otherwise, and the two glyphs
    // -- the platform icon and the presence dot -- are decoration a reader cannot use.
    .accessibilityGroup(true)
    .accessibilityText(this.a11yText.length > 0 ? this.a11yText : this.title)
  }

  /**
   * The card's trailing slot: the menu, where there is one.
   *
   * Presence used to share this slot. It is on the platform mark's corner now (see
   * buildPlatformIcon), which left this one control alone at the end of the row -- the same place
   * the platform's own list cards put theirs.
   */
  @Builder
  private buildTrailing() {
    Row({ space: $r('app.float.space_xs') }) {
      if (this.menuItems.length > 0) {
        // The system's own vertical dots, not a character that looks like them.
        SymbolGlyph($r('sys.symbol.dot_grid_1x2'))
          .fontSize($r('app.float.font_title'))
          .fontColor([$r('app.color.text_secondary')])
          .height($r('app.float.control_height'))
          .width($r('app.float.control_height'))
          .padding({ left: $r('app.float.space_xs'), right: $r('app.float.space_xs') })
          .bindMenu(this.menuItems)
          .accessibilityText($r('app.string.peer_actions'))
          .flexShrink(0)
      }
    }
  }

  /** The platform mark the card draws in its leading slot, with presence on its corner. */
  @Builder
  private buildPlatformIcon() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Image(platformIcon(this.platform))
        .width($r('app.float.avatar'))
        .height($r('app.float.avatar'))
        .objectFit(ImageFit.Contain)
        .fillColor($r('app.color.text_secondary'))
        // The platform is also part of the text, so the icon adds nothing to read out.
        .accessibilityLevel('no')

      // Presence, as a corner badge on the platform mark rather than a dot in the trailing slot.
      //
      // Two kinds of coloured dot lived in the same row -- the tag colours beside the name and the
      // green/grey presence dot at the end -- and both are just dots, so neither could be told from
      // the other at a glance. On the icon's corner the badge reads as "this device", which is what
      // it is, and the only dots left beside the text are the tag colours they stand for.
      if (this.showPresence) {
        Circle()
          .width($r('app.float.status_dot'))
          .height($r('app.float.status_dot'))
          .fill(this.online ? $r('app.color.status_online') : $r('app.color.text_hint'))
          // A ring in the card's own colour, so the badge reads on top of the glyph instead of
          // merging with it.
          .border({ width: 2, color: $r('app.color.bg_card') })
          .accessibilityText(this.online
            ? $r('app.string.peer_online')
            : $r('app.string.peer_offline'))
      }
    }
  }

  /**
   * The name, then the hostname and id line.
   *
   * Two lines, and nothing below them. The password mark and the tag dots used to sit on a third
   * line of their own, which cost a whole row for a key glyph and a few 7vp circles and pushed the
   * card's height up by a third; they belong beside the name they describe.
   */
  @Builder
  private buildTextBlock() {
    Column({ space: $r('app.float.space_xxs') }) {
      Row({ space: $r('app.float.space_xs') }) {
        Text(this.title)
          .fontSize($r('app.float.font_body'))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_title'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          // The name takes what is left after the marks, and truncates first: the marks are a few
          // pixels wide and are the thing a user scans for.
          .layoutWeight(1)

        if (this.hasPassword) {
          // The original marks devices it holds a password for, so a user can tell which will
          // connect without being asked.
          SymbolGlyph($r('sys.symbol.key'))
            .fontSize($r('app.float.font_caption'))
            .fontColor([$r('app.color.text_hint')])
            .flexShrink(0)
        }
        if (this.tags.length > 0) {
          ForEach(this.tags.slice(0, TAG_DOTS_MAX), (tag: string) => {
            Circle()
              .width(7)
              .height(7)
              .fill(this.tagColors[tag] ?? derivedTagColor(tag))
              .flexShrink(0)
          }, (tag: string) => tag)
          if (this.tags.length > TAG_DOTS_MAX) {
            Text(`+${this.tags.length - TAG_DOTS_MAX}`)
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_hint'))
              .flexShrink(0)
          }
        }
      }
      .width('100%')
      // A colour is not something a screen reader can convey, and the tag names are listed in full
      // in the filter panel, which is where they are read.
      .accessibilityLevel('no')

      Row({ space: $r('app.float.space_xxs') }) {
        // Only the hostname shrinks. The id is the one thing on this line that must survive a long
        // hostname -- it is what the user reads out or types into another client -- so it is sized
        // to its content and the hostname is what gives way.
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_hint'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        if (this.subtitle.length > 0 && this.idText.length > 0) {
          // A short spacer rather than a "·": the hostname takes the left of the line and the id
          // sits at its end, so a separator in the middle of that gap read as a stray character.
          Blank().width($r('app.float.space_xs'))
        }
        if (this.idText.length > 0) {
          Text(this.idText)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_hint'))
            .maxLines(1)
            .flexShrink(0)
        }
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }


}
