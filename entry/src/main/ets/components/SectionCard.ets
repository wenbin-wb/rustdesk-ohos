/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * A titled card, the standard container for grouped settings and status blocks.
 *
 * Exists so the padding, corner radius, surface colour and divider treatment are decided
 * once. Every value comes from a resource token, so light and dark are handled by the
 * `dark` resource qualifier rather than by a theme branch in code.
 */

@Component
export struct SectionCard {
  /** Section heading; omitted when empty, for a bare card. */
  @Prop title: ResourceStr = '';
  /** Optional short text on the trailing edge of the heading row. */
  @Prop trailing: ResourceStr = '';
  /** Optional status dot colour, shown left of the heading. */
  @Prop statusColor: ResourceColor = Color.Transparent;

  /** Card body. */
  @BuilderParam content: () => void;

  build() {
    Column({ space: $r('app.float.space_md') }) {
      if (this.title !== '') {
        Row({ space: $r('app.float.space_tight') }) {
          if (this.statusColor !== Color.Transparent) {
            Row()
              .width($r('app.float.status_dot'))
              .height($r('app.float.status_dot'))
              // Half the dot, so it is a circle rather than a rounded square: geometry, not style.
              .borderRadius(4)
              .backgroundColor(this.statusColor)
              // A dot carries no name of its own; the heading beside it is what is read out.
              .accessibilityLevel('no')
          }
          Text(this.title)
            .fontSize($r('app.float.font_body'))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_title'))
          Blank()
          if (this.trailing !== '') {
            Text(this.trailing)
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_secondary'))
          }
        }
        .width('100%')
      }

      this.content()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding($r('app.float.space_lg'))
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_card'))
  }
}
