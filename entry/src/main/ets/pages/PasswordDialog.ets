/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { CustomContentDialog } from '@kit.ArkUI';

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
  /**
   * Called when the dialog is closed without a password.
   *
   * Three ways out have nothing to verify: the close control, the cancel button, and a tap on the
   * mask. All three closed the dialog and said nothing to anyone, so whatever had put the dialog
   * up went on believing a connection was under way -- the home card kept reading "正在打开会话…"
   * for the rest of the app's life. `onVerify` is the other outcome; this is the "no answer" one.
   */
  onDismiss?: () => void;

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

  /**
   * Close without an answer, and say so.
   *
   * Every path that is not `onVerify` goes through here, so the caller hears about a dismissal
   * once however it happened.
   */
  private dismiss(): void {
    this.controller.close();
    if (this.onDismiss) {
      this.onDismiss();
    }
  }

  build() {
    // The platform's content dialog rather than a hand-built card: it supplies the dialog surface,
    // the title, the button row, the maximum height and the scroll specification. What this file
    // still owns is the content between the title and the buttons -- which is the password field,
    // its error line and the remember box.
    //
    // The title used to be an HBox with a close button because a hand-built column had no title of
    // its own. The content dialog draws its own title and its own dismiss affordance, so both are
    // gone: a second close control beside the system one would be two ways to do the same thing.
    CustomContentDialog({
      controller: this.controller,
      primaryTitle: $r('app.string.dialog_password_title'),
      secondaryTitle: $r('app.string.dialog_password_hint'),
      contentBuilder: () => {
        this.buildContent()
      },
      buttons: [
        {
          value: $r('app.string.common_cancel'),
          action: () => {
            this.dismiss();
          }
        },
        {
          value: $r('app.string.devices_connect'),
          buttonStyle: ButtonStyleMode.EMPHASIZED,
          action: () => {
            this.submit();
          }
        }
      ]
    })
  }

  /**
   * What goes between the dialog's title and its buttons.
   *
   * The target id, the field, its error line and the remember box -- the parts the dialog cannot
   * know about.
   */
  @Builder
  private buildContent() {
    Column({ space: $r('app.float.space_md') }) {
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
            this.hasError = false;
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
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * Submit the field, or say what is missing and keep the dialog open.
   *
   * Kept apart from the button's own action so the validation does not have to be written into a
   * builder: a dialog button closes the dialog when it returns, and this has to be able to refuse.
   */
  private submit(): void {
    if (!this.passwordInput.trim()) {
      this.errorMessage = $r('app.string.password_required');
      this.hasError = true;
      return;
    }
    if (this.onVerify) {
      this.onVerify(this.passwordInput.trim(), this.rememberPassword);
    }
    this.controller.close();
  }
}
