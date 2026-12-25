/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { platformIcon } from './PeerCard';

/**
 * The device action panel opened by tapping a device row.
 *
 * Tapping a device used to connect immediately, which made a mistap on a list into a remote
 * session attempt. This puts the device's identity and its actions on one sheet first: connect
 * is a deliberate button, file transfer sits beside it, and the management actions follow below.
 *
 * It is shared by the address book and the recent list so the same device offers the same actions
 * whichever list it is seen in. The events are supplied by the owning tab: favourite state,
 * removal semantics and the rename dialogs differ between the two lists.
 */
@ComponentV2
export struct PeerActionSheet {
  @Param title: string = '';
  @Param subtitle: string = '';
  @Param idText: string = '';
  @Param platform: string = '';
  @Param online: boolean = false;
  @Param showPresence: boolean = false;
  @Param hasPassword: boolean = false;
  /** The management block, hidden for a LAN discovery row that has no stored record to edit. */
  @Param showManagement: boolean = true;

  @Event onConnect: () => void = () => {};
  @Event onFileTransfer: () => void = () => {};
  @Event onRename: () => void = () => {};
  @Event onNote: () => void = () => {};
  @Event onCopyId: () => void = () => {};
  @Event onForgetPassword: () => void = () => {};
  @Event onRemove: () => void = () => {};

  build() {
    Column({ space: $r('app.float.space_lg') }) {
      Row({ space: $r('app.float.space_md') }) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Image(platformIcon(this.platform))
            .width($r('app.float.avatar'))
            .height($r('app.float.avatar'))
            .objectFit(ImageFit.Contain)
            .fillColor($r('app.color.text_secondary'))
            .accessibilityLevel('no')
          if (this.showPresence) {
            Circle()
              .width($r('app.float.status_dot'))
              .height($r('app.float.status_dot'))
              .fill(this.online ? $r('app.color.status_online') : $r('app.color.status_offline'))
              .border({ width: 2, color: $r('app.color.bg_card') })
          }
        }
        Column({ space: $r('app.float.space_xxs') }) {
          Text(this.title)
            .fontSize($r('app.float.font_title'))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_title'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          if (this.subtitle.length > 0) {
            Text(this.subtitle)
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
          Row({ space: $r('app.float.space_xs') }) {
            Text(this.idText)
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_hint'))
              .maxLines(1)
            if (this.hasPassword) {
              SymbolGlyph($r('sys.symbol.key'))
                .fontSize($r('app.float.font_caption'))
                .fontColor([$r('app.color.text_hint')])
            }
            if (this.showPresence) {
              Text(this.online ? $r('app.string.peer_online') : $r('app.string.peer_offline'))
                .fontSize($r('app.float.font_caption'))
                .fontColor(this.online ? $r('app.color.status_online') : $r('app.color.text_hint'))
            }
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Row({ space: $r('app.float.space_sm') }) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: $r('app.float.space_xs') }) {
            SymbolGlyph($r('sys.symbol.link'))
              .fontSize($r('app.float.font_body'))
              .fontColor([$r('app.color.on_brand')])
            Text($r('app.string.home_connect'))
              .fontSize($r('app.float.font_body'))
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.on_brand'))
          }
        }
        .layoutWeight(1)
        .height($r('app.float.control_height'))
        .backgroundColor($r('app.color.brand'))
        .borderRadius($r('app.float.radius_control'))
        .onClick(() => {
          this.onConnect();
        })

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: $r('app.float.space_xs') }) {
            SymbolGlyph($r('sys.symbol.folder'))
              .fontSize($r('app.float.font_body'))
              .fontColor([$r('app.color.brand_text')])
            Text($r('app.string.home_file_transfer'))
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.brand_text'))
          }
        }
        .layoutWeight(1)
        .height($r('app.float.control_height'))
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
        .onClick(() => {
          this.onFileTransfer();
        })
      }
      .width('100%')

      if (this.showManagement) {
        Column() {
          this.buildAction($r('sys.symbol.square_and_pencil'),
            $r('app.string.address_book_rename'), false, () => {
              this.onRename();
            })
          Divider()
            .strokeWidth(0.5)
            .color($r('app.color.divider'))
            .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
          this.buildAction($r('sys.symbol.doc_text'),
            $r('app.string.address_book_note'), false, () => {
              this.onNote();
            })
          Divider()
            .strokeWidth(0.5)
            .color($r('app.color.divider'))
            .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
          this.buildAction($r('sys.symbol.doc_plaintext'),
            $r('app.string.peer_copy_id'), false, () => {
              this.onCopyId();
            })
          Divider()
            .strokeWidth(0.5)
            .color($r('app.color.divider'))
            .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
          this.buildAction($r('sys.symbol.key'),
            $r('app.string.peer_forget_password'), false, () => {
              this.onForgetPassword();
            })
          Divider()
            .strokeWidth(0.5)
            .color($r('app.color.divider'))
            .margin({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
          this.buildAction($r('sys.symbol.xmark'),
            $r('app.string.peer_remove'), true, () => {
              this.onRemove();
            })
        }
        .width('100%')
        .backgroundColor($r('app.color.bg_card'))
        .borderRadius($r('app.float.radius_card'))
      } else {
        Column() {
          this.buildAction($r('sys.symbol.doc_plaintext'),
            $r('app.string.peer_copy_id'), false, () => {
              this.onCopyId();
            })
        }
        .width('100%')
        .backgroundColor($r('app.color.bg_card'))
        .borderRadius($r('app.float.radius_card'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({
      left: $r('app.float.space_lg'),
      right: $r('app.float.space_lg'),
      top: $r('app.float.sheet_top_inset'),
      bottom: $r('app.float.space_lg')
    })
  }

  @Builder
  private buildAction(icon: Resource, label: Resource, danger: boolean, action: () => void) {
    Row({ space: $r('app.float.space_md') }) {
      SymbolGlyph(icon)
        .fontSize($r('app.float.font_body'))
        .fontColor([danger ? $r('app.color.danger') : $r('app.color.text_secondary')])
      Text(label)
        .fontSize($r('app.float.font_body'))
        .fontColor(danger ? $r('app.color.danger') : $r('app.color.text_title'))
        .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize($r('app.float.font_caption'))
        .fontColor([$r('app.color.text_hint')])
    }
    .width('100%')
    .height($r('app.float.control_height'))
    .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
    .accessibilityText(label)
    .onClick(() => {
      action();
    })
  }
}
