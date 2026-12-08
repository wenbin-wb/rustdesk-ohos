/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { login as accountLogin, LoginStep } from '../platform/AccountService';
import { UserProfile } from '../platform/ConfigStorage';
import { CustomContentDialog } from '@kit.ArkUI';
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

  /**
   * The second step, when the server asked for one.
   *
   * Empty kind means the dialog is still asking for the password. Once set, the password fields
   * give way to a code field: repeating them would invite the user to retype a password that has
   * already been accepted, and the server would then treat the call as a fresh first step.
   */
  @State stepKind: string = '';
  @State stepCode: string = '';
  /** The secret that ties the code to the half-finished login. */
  private stepSecret: string = '';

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
    if (this.stepKind.length === 0) {
      if (!this.account.trim()) {
        this.fail($r('app.string.login_need_account'));
        return;
      }
      if (!this.password.trim()) {
        this.fail($r('app.string.login_need_password'));
        return;
      }
    } else if (!this.stepCode.trim()) {
      this.fail($r('app.string.login_need_code'));
      return;
    }

    this.isLoading = true;
    this.hasError = false;

    try {
      const step: LoginStep | undefined = this.stepKind.length > 0
        ? { kind: this.stepKind === 'tfa' ? 'tfa' : 'email', code: this.stepCode, secret: this.stepSecret }
        : undefined;
      const res = await accountLogin(this.account, this.password, undefined, step);
      if (res.success && res.user) {
        if (this.onLoginSuccess) {
          this.onLoginSuccess(res.user);
        }
        this.controller.close();
        return;
      }
      // The password was accepted and the server wants a second factor. Asking here is the whole
      // point: the previous build reported this as a plain failure, so an account with 2FA on
      // could not sign in at all and the message gave no way forward.
      if (res.requires2fa === true || res.requiresVerification === true) {
        this.stepKind = res.requires2fa === true ? 'tfa' : 'email';
        this.stepSecret = res.secret ?? '';
        this.stepCode = '';
        this.hasError = false;
        this.errorMsg = res.message;
        return;
      }
      this.fail(res.message);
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
    // The platform's content dialog: title, content area, button row. The hand-built column had
    // its own title row, close button, surface and corner; all four come with the component.
    //
    // The submit button's label follows the state -- "signing in", "submit code", "sign in" --
    // which a static button list cannot express on its own. It can here because the value is read
    // when this component is built, and `isLoading` / `stepKind` are @State on it: a change to
    // either rebuilds it.
    CustomContentDialog({
      controller: this.controller,
      primaryTitle: $r('app.string.dialog_login_title'),
      secondaryTitle: $r('app.string.dialog_login_hint'),
      contentBuilder: () => {
        this.buildContent()
      },
      buttons: [
        {
          value: $r('app.string.common_cancel'),
          action: () => {
            this.controller.close();
          }
        },
        {
          value: this.submitLabel(),
          buttonStyle: ButtonStyleMode.EMPHASIZED,
          action: () => {
            this.doLogin();
          }
        }
      ]
    })
  }

  /**
   * What the submit button says, which depends on where the dialog is.
   *
   * `isLoading` is checked first: while a request is in flight the label is what tells the user
   * the tap was heard. There is no way to disable this button -- ButtonOptions carries no
   * `enabled` -- so `doLogin` refuses a second call itself.
   */
  private submitLabel(): ResourceStr {
    if (this.isLoading) {
      return $r('app.string.dialog_login_submitting');
    }
    return this.stepKind.length > 0
      ? $r('app.string.login_code_submit')
      : $r('app.string.dialog_login_submit');
  }

  /**
   * The fields, and the line under them that says what went wrong -- or what the server wants.
   *
   * The second step replaces the password pair with a single code field on purpose: the password
   * has been accepted, and retyping it would make the server treat the call as a first step again.
   */
  @Builder
  private buildContent() {
    Column({ space: $r('app.float.space_md') }) {
      if (this.stepKind.length === 0) {
        Column({ space: $r('app.float.space_md') }) {
          this.field($r('app.string.dialog_login_account'),
            $r('app.string.dialog_login_account_placeholder'), this.account, false,
            (v: string) => { this.account = v; })
          this.field($r('app.string.dialog_login_password'),
            $r('app.string.dialog_login_password_placeholder'), this.password, true,
            (v: string) => { this.password = v; })
        }
        .width('100%')
      } else {
        Column({ space: $r('app.float.space_md') }) {
          Text(this.stepKind === 'tfa'
            ? $r('app.string.login_tfa_title')
            : $r('app.string.login_email_title'))
            .fontSize($r('app.float.font_body'))
            .fontColor($r('app.color.text_title'))
            .width('100%')
          this.field($r('app.string.login_code_label'),
            $r('app.string.login_code_placeholder'), this.stepCode, false,
            (v: string) => { this.stepCode = v; })
        }
        .width('100%')
      }

      if (this.hasError) {
        Text(this.errorMsg)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.danger'))
          .width('100%')
      } else if (this.stepKind.length > 0) {
        // The server's own words for what it wants ("enter the code from your authenticator"),
        // shown as information rather than as an error.
        Text(this.errorMsg)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
