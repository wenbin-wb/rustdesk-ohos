/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { pasteboard } from '@kit.BasicServicesKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskClipboard';

/**
 * Reading the pasteboard needs a user-granted permission.
 *
 * `READ_PASTEBOARD` is declared in module.json5, but a declaration is not a grant: this is one of
 * HarmonyOS's `user_grant` permissions, so it has to be asked for at run time and the user has to
 * say yes. Nothing in this class ever asked, so every `getData()` answer was refused -- the log
 * shows `permission denied, perm=ohos.permission.READ_PASTEBOARD` on each poll -- and the failure
 * was swallowed by the `catch` around the read. That is why clipboard sync never carried anything
 * *to* the peer: the local side never had a value to send.
 */
const PASTEBOARD_PERMISSION: Permissions = 'ohos.permission.READ_PASTEBOARD';

export class ClipboardBridge {
  private static instance: ClipboardBridge | null = null;
  private onClipboardChangedCallback?: (text: string) => void;

  /** Whether the permission has been asked for, so the dialog is not raised on every poll. */
  private permissionAsked: boolean = false;
  private permissionGranted: boolean = false;

  /**
   * Resolved lazily, not in a field initializer.
   *
   * A field initializer runs when getInstance() constructs this, which happens from
   * EntryAbility's own field initializer -- that is, during ability construction, before
   * onCreate and outside any try/catch. A throw there would fail the launch. Resolving on
   * first use keeps the failure inside the guarded methods below.
   */
  private sysPasteboard: pasteboard.SystemPasteboard | null = null;

  private constructor() {}

  public static getInstance(): ClipboardBridge {
    if (!ClipboardBridge.instance) {
      ClipboardBridge.instance = new ClipboardBridge();
    }
    return ClipboardBridge.instance;
  }

  private getPasteboard(): pasteboard.SystemPasteboard | null {
    if (!this.sysPasteboard) {
      try {
        this.sysPasteboard = pasteboard.getSystemPasteboard();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'clipboard unavailable: %{public}s', messageOf(e));
        return null;
      }
    }
    return this.sysPasteboard;
  }

  public init(callback?: (text: string) => void): void {
    this.onClipboardChangedCallback = callback;
    const board = this.getPasteboard();
    if (!board) {
      return;
    }
    // Only subscribe when there is somewhere for the events to go. EntryAbility calls init()
    // with no callback, so registering regardless would leave a listener whose handler returns
    // immediately on every update -- dead weight that also hides the fact that nothing consumes
    // clipboard changes yet.
    if (!this.onClipboardChangedCallback) {
      return;
    }
    try {
      board.on('update', () => {
        this.notifyClipboardUpdate();
      });
    } catch {
      // Ignore listener error if system pasteboard service unavailable
    }
  }

  /**
   * Ask for the pasteboard permission, once.
   *
   * Called from the start of a session rather than from the first poll: a permission dialog has to
   * appear while the user is looking at the app and can answer it, and a clipboard read is often
   * the result of them having copied something elsewhere.
   *
   * `context` is the UIAbility context the dialog is presented against. A refusal is recorded and
   * not asked again this run -- re-asking on every poll would put a dialog in front of the user
   * every half second.
   */
  public async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    if (this.permissionGranted) {
      return true;
    }
    if (this.permissionAsked) {
      return false;
    }
    this.permissionAsked = true;
    try {
      const manager = abilityAccessCtrl.createAtManager();
      const result = await manager.requestPermissionsFromUser(context, [PASTEBOARD_PERMISSION]);
      // Every requested permission gets a code; 0 is granted.
      const codes = result.authResults ?? [];
      this.permissionGranted = codes.length > 0 && codes[0] === 0;
      if (!this.permissionGranted) {
        hilog.info(DOMAIN, TAG, 'pasteboard read permission not granted; clipboard sync will not send');
      }
      return this.permissionGranted;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'could not ask for the pasteboard permission: %{public}s',
        messageOf(e));
      return false;
    }
  }

  /** Whether the last attempt was granted. */
  public canRead(): boolean {
    return this.permissionGranted;
  }

  public async getText(): Promise<string> {
    const board = this.getPasteboard();
    if (!board) {
      return '';
    }
    try {
      const pasteData = await board.getData();
      if (pasteData && pasteData.getRecordCount() > 0) {
        return pasteData.getPrimaryText() ?? '';
      }
    } catch {
      return '';
    }
    return '';
  }

  public async setText(text: string): Promise<boolean> {
    const board = this.getPasteboard();
    if (!board) {
      return false;
    }
    try {
      const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      await board.setData(pasteData);
      return true;
    } catch {
      return false;
    }
  }

  /**
   * Deliver a clipboard change to the registered callback.
   *
   * The invocation is guarded: this runs from the system's update event, where a throw inside a
   * consumer's handler would become an unhandled rejection rather than something the consumer
   * can see.
   */
  private async notifyClipboardUpdate(): Promise<void> {
    const callback = this.onClipboardChangedCallback;
    if (!callback) {
      return;
    }
    try {
      const text = await this.getText();
      callback(text);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'clipboard change handler failed: %{public}s', messageOf(e));
    }
  }
}
