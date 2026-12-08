/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * The one empty state, for every list that can have nothing in it.
 *
 * Three lists had drawn their own: the address book a card with a heading and a hint, the remote tab
 * two lines of plain text, and the file transfer page a single line that did not even say what to do
 * about it. The same absence looked like three different situations, and the one that needed an
 * action most was the one with nowhere to put it.
 *
 * What the situations have in common is a symbol, a heading, a hint and, optionally, one control to
 * get out of the state. Those are the four inputs; everything else -- the surface, the padding, the
 * type sizes, the reading order for a screen reader -- is decided here.
 *
 * `compact` is the only variation, and it is a difference of context rather than of style: inside a
 * list section, on a card that already has its own surface, a second card inset in it is a card in a
 * card. Compact keeps the same content, drops the surface and halves the padding.
 */
@ComponentV2
export struct EmptyState {
  /**
   * The symbol above the heading.
   *
   * Decoration: the heading says what happened, so a screen reader is told only the heading and the
   * hint. A state with no natural symbol still passes one, because the gap it leaves is the same gap
   * on every other empty state and rows that start at different heights read as broken layout.
   */
  @Param icon: Resource = $r('sys.symbol.doc');
  /** What is true: "no devices", "not signed in", "nothing matches". */
  @Param title: ResourceStr = '';
  /** What to do about it. Omitted when there is nothing to say beyond the heading. */
  @Param hint: ResourceStr = '';
  /**
   * Whether this sits inside a surface that is already a card.
   *
   * Used for empty states nested in a section, where the outer card supplies the background; the
   * loose page-level state draws its own.
   */
  @Param compact: boolean = false;

  /**
   * The one control that leaves this state, if there is one.
   *
   * A builder rather than a callback plus a label: what belongs here is a Button, or nothing, and
   * the component should not have to guess which kind of control the caller wants. It takes no
   * arguments -- a builder that did could not be supplied with the trailing block syntax.
   */
  @BuilderParam action: () => void = this.noAction;

  /** Nothing to do about it, which is the ordinary case. */
  @Builder
  private noAction() {}

  build() {
    Column({ space: $r('app.float.space_sm') }) {
      SymbolGlyph(this.icon)
        .fontSize(this.compact ? $r('app.float.icon_md') : $r('app.float.icon_lg'))
        .fontColor([$r('app.color.text_hint')])
        // The heading beside it is what is read out; a symbol would only repeat it.
        .accessibilityLevel('no')

      Text(this.title)
        .fontSize($r('app.float.font_body'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)

      if (this.hint !== '') {
        Text(this.hint)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_hint'))
          .textAlign(TextAlign.Center)
      }

      this.action()
    }
    .width('100%')
    .padding({
      top: this.compact ? $r('app.float.space_xl') : $r('app.float.empty_state_pad'),
      bottom: this.compact ? $r('app.float.space_xl') : $r('app.float.empty_state_pad'),
      left: $r('app.float.space_lg'),
      right: $r('app.float.space_lg')
    })
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.compact ? Color.Transparent : $r('app.color.bg_card'))
    .borderRadius(this.compact ? 0 : $r('app.float.radius_card'))
    // Heading and hint are one announcement rather than two lines in the reading order.
    .accessibilityGroup(true)
  }
}
