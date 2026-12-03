/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * One device, as a card.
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

@Component
export struct PeerCard {
  /** What the device is called: the user's own alias when there is one. */
  @Prop title: string = '';
  /** The hostname and id line. */
  @Prop subtitle: string = '';
  @Prop platform: string = '';
  @Prop online: boolean = false;
  /**
   * Whether presence is known for this row.
   *
   * False on lists that have no presence to report. A dot is not a neutral thing to draw: it says
   * either "online" or "offline", and a grey dot on a device that is simply unknown claims the
   * second. Where the answer is not known, the row says nothing.
   */
  @Prop showPresence: boolean = true;
  /** Whether this device holds a password, which is shown as a key beside its name. */
  @Prop hasPassword: boolean = false;
  @Prop tags: string[] = [];

  /** Called when the row itself is tapped. */
  onConnect: () => void = () => {};

  /**
   * A tag's colour, where the account gave it one.
   *
   * A plain member rather than a @Prop: the tags that carry colours arrive with the address book
   * and change with it, and a reload replaces the rows anyway.
   */
  tagColors: Record<string, string> = {};

  /**
   * The trailing menu. The control is drawn only when there is something to put in it, so the home
   * page's rows, which have no per-device actions, do not carry a menu that opens onto nothing.
   */
  menuItems: MenuElement[] = [];

  /**
   * The row as one sentence, for a screen reader.
   *
   * Without it a row is read as four unrelated pieces -- name, id, and two glyphs that are
   * deliberately hidden from the reader -- so the row's own tap target has nothing to announce.
   */
  @Prop a11yText: string = '';

  build() {
    Row({ space: $r('app.float.space_md') }) {
      // The icon identifies the platform at a glance, which is how the original client lets a user
      // pick between several machines without reading every name.
      Image(platformIcon(this.platform))
        .width($r('app.float.avatar'))
        .height($r('app.float.avatar'))
        .objectFit(ImageFit.Contain)
        .fillColor($r('app.color.text_secondary'))
        .flexShrink(0)
        // The platform is also part of the text below, so the icon adds nothing to read out.
        .accessibilityLevel('no')

      Column({ space: 3 }) {
        Row({ space: $r('app.float.space_tight') }) {
          Text(this.title)
            .fontSize($r('app.float.font_body'))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_title'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          if (this.hasPassword) {
            // The original marks devices it holds a password for, so a user can tell which will
            // connect without being asked.
            SymbolGlyph($r('sys.symbol.key'))
              .fontSize($r('app.float.font_body_small'))
              .fontColor([$r('app.color.text_hint')])
          }
        }
        .width('100%')

        Text(this.subtitle)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_hint'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        // The tags, as coloured dots only -- the same as the original client's card.
        //
        // The names would take the room the device's own name needs, and a list is scanned by name.
        // The dots are read against the filter panel, where every tag is listed with a dot of its
        // colour beside it; that is where the colour is learned, and it is the only place it needs
        // to be spelled out.
        if (this.tags.length > 0) {
          Row({ space: $r('app.float.space_xs') }) {
            ForEach(this.tags.slice(0, TAG_DOTS_MAX), (tag: string) => {
              Circle()
                .width(7)
                .height(7)
                .fill(this.tagColors[tag] ?? derivedTagColor(tag))
            }, (tag: string) => tag)
            if (this.tags.length > TAG_DOTS_MAX) {
              Text(`+${this.tags.length - TAG_DOTS_MAX}`)
                .fontSize($r('app.float.font_caption'))
                .fontColor($r('app.color.text_hint'))
            }
          }
          .margin({ top: $r('app.float.space_xs') })
          // A colour is not something a screen reader can convey, and the tag names are listed in
          // full in the filter panel, which is where they are read.
          .accessibilityLevel('no')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      // The dot sits at the end of the row: it changes on its own, and putting it beside the name
      // would shift the text every time a device came online.
      if (this.showPresence) {
        Circle()
          .width($r('app.float.status_dot'))
          .height($r('app.float.status_dot'))
          .fill(this.online ? $r('app.color.status_online') : $r('app.color.text_hint'))
          .flexShrink(0)
          // Presence is shown here and nowhere else on the row, and the colour cannot be read out.
          .accessibilityText(this.online
            ? $r('app.string.peer_online')
            : $r('app.string.peer_offline'))
      }

      if (this.menuItems.length > 0) {
        // The row's own tap connects, so the menu sits at the end where it cannot be hit while
        // reaching for the row. It is kept narrow for that reason, but not short: 40vp is the
        // minimum a finger can reliably hit, and the glyph alone is about 28.
        // The system's own vertical dots, not a character that looks like them. A font glyph is
        // drawn by whichever font the system picked, at whatever size was written here, and it
        // matches nothing else on the screen.
        SymbolGlyph($r('sys.symbol.dot_grid_1x2'))
          .fontSize($r('app.float.font_title'))
          .fontColor([$r('app.color.text_secondary')])
          .height($r('app.float.control_height'))
          .padding({ left: $r('app.float.space_sm'), right: $r('app.float.space_sm') })
          .bindMenu(this.menuItems)
          .accessibilityText($r('app.string.peer_actions'))
          .flexShrink(0)
      }
    }
    .width('100%')
    .padding({ left: $r('app.float.space_lg'), right: $r('app.float.space_md'), top: $r('app.float.space_md'), bottom: $r('app.float.space_md') })
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_control'))
    // One row, one statement. The pieces inside are read separately otherwise, and the two glyphs
    // -- the platform icon and the presence dot -- are decoration a reader cannot use.
    .accessibilityGroup(true)
    .accessibilityText(this.a11yText.length > 0 ? this.a11yText : this.title)
    .onClick(() => {
      this.onConnect();
    })
  }
}
