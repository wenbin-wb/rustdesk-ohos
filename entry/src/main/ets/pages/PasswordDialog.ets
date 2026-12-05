/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
@CustomDialog
export struct PasswordDialog {
  controller: CustomDialogController;

  /**
   * The peer being authorised, linked to the page's state.
   *
   * This has to be @Link, not a plain member. The dialog instance is created once per
   * controller and reused for every open, and a plain member is only read when the instance is
   * built -- so the dialog would show an empty target on the first open and the *previous*
   * peer on later ones, while the flow itself authorised whichever peer was actually chosen.
   * The user would then be typing peer A's password for peer B.
   */
  @Link @Watch('onTargetChanged') targetId: string;

  /**
   * Bumped by the page on every open, and watched here, so the fields are cleared per open.
   *
   * @Watch on targetId only fires when the peer actually differs, so reopening for the same
   * peer -- the common case -- would leave the previously typed password on screen and let a
   * second tap resubmit it unnoticed. Relying on aboutToAppear for that would depend on the
   * framework calling it on each open of a reused dialog instance, which is not something the
   * code can guarantee; a value the page changes explicitly is.
   */
  @Link @Watch('onOpenRequested') openRevision: number;

  @State passwordInput: string = '';
  @State rememberPassword: boolean = true;
  /** A resource rather than a string, so the line is shown in the user's language. */
  @State errorMessage: ResourceStr = '';
  /** Whether there is anything to show: a resource has no emptiness of its own. */
  @State hasError: boolean = false;
  onVerify?: (password: string, remember: boolean) => void;

  onTargetChanged(): void {
    this.reset();
  }

  onOpenRequested(): void {
    this.reset();
  }

  private reset(): void {
    this.passwordInput = '';
    this.errorMessage = '';
    this.rememberPassword = true;
  }

  build() {
    Column({ space: $r('app.float.space_lg') }) {
      Row() {
        Text($r('app.string.dialog_password_title'))
          .fontSize($r('app.float.font_subtitle'))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_title'))
        Blank()
        Button($r('app.string.common_close'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            this.controller.close();
          })
      }
      .width('100%')

      Text($r('app.string.dialog_password_hint'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')

      Text(this.targetId)
        .fontSize($r('app.float.font_subtitle'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.brand_text'))
        .width('100%')

      Column({ space: $r('app.float.space_tight') }) {
        TextInput({
          text: this.passwordInput,
          placeholder: $r('app.string.dialog_password_placeholder')
        })
          .type(InputType.Password)
          .height($r('app.float.field_height'))
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.input_placeholder'))
          .backgroundColor($r('app.color.input_bg'))
          .borderRadius($r('app.float.radius_control'))
          .onChange((val: string) => {
            this.passwordInput = val;
            this.errorMessage = '';
          })

        if (this.hasError) {
          Text(this.errorMessage)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.danger'))
            .width('100%')
        }
      }
      .width('100%')

      Row() {
        Checkbox({ name: 'remember', group: 'pwd' })
          .select(this.rememberPassword)
          .selectedColor($r('app.color.brand'))
          .onChange((value: boolean) => {
            this.rememberPassword = value;
          })

        Text($r('app.string.dialog_password_remember'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_body'))
          .margin({ left: 4 })

        Blank()
      }
      .width('100%')

      Row({ space: $r('app.float.space_md') }) {
        Button($r('app.string.common_cancel'))
          .layoutWeight(1)
          .height($r('app.float.control_height'))
          .fontSize($r('app.float.font_body'))
          .backgroundColor($r('app.color.bg_subtle'))
          .fontColor($r('app.color.text_body'))
          .borderRadius($r('app.float.radius_control'))
          .onClick(() => {
            this.controller.close();
          })

        Button($r('app.string.devices_connect'))
          .layoutWeight(1.4)
          .height($r('app.float.control_height'))
          .fontSize($r('app.float.font_body'))
          .fontWeight(FontWeight.Medium)
          .backgroundColor($r('app.color.brand'))
          .fontColor($r('app.color.on_brand'))
          .borderRadius($r('app.float.radius_control'))
          .onClick(() => {
            if (!this.passwordInput.trim()) {
              this.errorMessage = $r('app.string.password_required');
    this.hasError = true;
              return;
            }
            if (this.onVerify) {
              this.onVerify(this.passwordInput.trim(), this.rememberPassword);
            }
            this.controller.close();
          })
      }
      .width('100%')
      .margin({ top: 6 })
    }
    .width('92%')
    .padding($r('app.float.space_lg'))
    .backgroundColor($r('app.color.dialog_bg'))
    .borderRadius($r('app.float.radius_card'))
  }
}
