/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { login as accountLogin } from '../platform/AccountService';
import { UserProfile } from '../platform/ConfigStorage';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskLogin';

@CustomDialog
export struct LoginDialog {
  controller: CustomDialogController;
  @State account: string = '';
  @State password: string = '';
  @State isLoading: boolean = false;
  /**
   * What went wrong, and whether anything did.
   *
   * The message is a resource where this file wrote it and a plain string where the server did, so
   * the two cannot share a type and emptiness cannot be read off the message. Hence the flag.
   */
  @State errorMsg: ResourceStr = '';
  @State hasError: boolean = false;
  onLoginSuccess?: (profile: UserProfile) => void;

  /**
   * Sign in.
   *
   * The loading flag is cleared in a finally block, so a rejection anywhere in the chain --
   * including the profile write that follows a successful login -- cannot leave the button
   * permanently disabled with no explanation. That was the previous behaviour: isLoading
   * stayed true and the dialog showed nothing.
   */
  private fail(message: ResourceStr): void {
    this.errorMsg = message;
    this.hasError = true;
  }

  async doLogin(): Promise<void> {
    if (!this.account.trim()) {
      this.fail($r('app.string.login_need_account'));
      return;
    }
    if (!this.password.trim()) {
      this.fail($r('app.string.login_need_password'));
      return;
    }

    this.isLoading = true;
    this.hasError = false;

    try {
      const res = await accountLogin(this.account, this.password);
      if (res.success && res.user) {
        if (this.onLoginSuccess) {
          this.onLoginSuccess(res.user);
        }
        this.controller.close();
      } else {
        this.fail(res.message);
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'login failed: %{public}s', messageOf(e));
      this.fail($r('app.string.account_sign_in_failed'));
    } finally {
      this.isLoading = false;
    }
  }

  @Builder
  private field(label: ResourceStr, placeholder: ResourceStr, value: string, isPassword: boolean,
                onText: (v: string) => void) {
    Column({ space: $r('app.float.space_xs') }) {
      Text(label)
        .fontSize($r('app.float.font_caption'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({ text: value, placeholder: placeholder })
        .type(isPassword ? InputType.Password : InputType.Normal)
        .height($r('app.float.field_height'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.input_placeholder'))
        .backgroundColor($r('app.color.input_bg'))
        .borderRadius($r('app.float.radius_control'))
        .onChange(onText)
    }
    .width('100%')
  }

  build() {
    Column({ space: $r('app.float.space_lg') }) {
      Row() {
        Text($r('app.string.dialog_login_title'))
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

      Text($r('app.string.dialog_login_hint'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_hint'))
        .width('100%')

      Column({ space: $r('app.float.space_md') }) {
        this.field($r('app.string.dialog_login_account'),
          $r('app.string.dialog_login_account_placeholder'), this.account, false,
          (v: string) => { this.account = v; })
        this.field($r('app.string.dialog_login_password'),
          $r('app.string.dialog_login_password_placeholder'), this.password, true,
          (v: string) => { this.password = v; })
      }
      .width('100%')

      if (this.hasError) {
        Text(this.errorMsg)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.danger'))
          .width('100%')
      }

      Button(this.isLoading
        ? $r('app.string.dialog_login_submitting')
        : $r('app.string.dialog_login_submit'))
        .width('100%')
        .height($r('app.float.control_height'))
        .fontSize($r('app.float.font_body'))
        .fontWeight(FontWeight.Medium)
        .backgroundColor($r('app.color.brand'))
        .fontColor($r('app.color.on_brand'))
        .borderRadius($r('app.float.radius_control'))
        .enabled(!this.isLoading)
        .onClick(() => {
          this.doLogin();
        })
    }
    .width('92%')
    .padding($r('app.float.space_lg'))
    .backgroundColor($r('app.color.dialog_bg'))
    .borderRadius($r('app.float.radius_card'))
  }
}
