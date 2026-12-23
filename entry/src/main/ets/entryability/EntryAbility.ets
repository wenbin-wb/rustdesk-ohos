/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppLog } from '../common/AppLog';
import { UIAbility, AbilityConstant, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { deviceInfo, settings } from '@kit.BasicServicesKit';
import { ClipboardBridge } from '../platform/ClipboardBridge';
import { FilePickerBridge } from '../platform/FilePickerBridge';
import { ScreenCaptureBridge } from '../platform/ScreenCaptureBridge';
import { ConfigManager } from '../platform/ConfigStorage';
import { initCore, getLastError } from '../platform/RustDeskBridge';
import { applyStoredTheme, applySystemBarIcons } from '../platform/ThemeService';
import { messageOf } from '../common/errors';
import { installLog } from '../common/AppLog';
import { writeReportSnapshot } from '../platform/DiagnosticsReport';
import {
  KEYBOARD_INSET_KEY, NAV_INDICATOR_INSET_KEY, STATUS_BAR_INSET_KEY, windowInsets
} from '../common/WindowInsets';
import { setAppActive } from '../common/AppLifecycle';

const DOMAIN = 0x0000;
const TAG = 'RustDeskCore';

/**
 * Application entry.
 *
 * The window is laid out full screen, so the app draws beneath the status bar and the
 * gesture indicator instead of being letterboxed by them -- without this the system reserves
 * those bands and the page shows a strip of window background at the top and bottom. Pages
 * then take responsibility for keeping content clear of the bars via expandSafeArea, which is
 * what the HarmonyOS immersive guidance prescribes.
 */
export default class EntryAbility extends UIAbility {
  private clipboardBridge = ClipboardBridge.getInstance();
  private filePickerBridge: FilePickerBridge | null = null;
  private screenCaptureBridge: ScreenCaptureBridge | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // Before the core starts, so that the first line it logs is already going to a file a user can
    // send. Everything this app logs goes through AppLog, which writes hilog and this file.
    installLog(this.context);
    // Start the core first. Until it has a data directory it cannot persist anything, which
    // is why the device id used to change on every launch and why saved options were not
    // found on the next run. Everything below depends on a started core.
    this.startCore();
    // A diagnostics snapshot, once the core has had time to answer for its versions. Written to the
    // log directory, so support can be given one file; failures here are logged, never shown.
    setTimeout(() => {
      writeReportSnapshot();
    }, 4000);

    // Nothing ever opened the preferences store, so every read came back empty and every
    // save returned early -- which is why a self-hosted server appeared to save and then
    // showed as unset. This is the call that was missing.
    ConfigManager.getInstance().init(this.context);
    this.filePickerBridge = new FilePickerBridge(this.context);
    this.screenCaptureBridge = new ScreenCaptureBridge(this.context);
    this.clipboardBridge.init();
  }

  /**
   * Hand the core its identity and working directory, then start it.
   *
   * `filesDir` is this application's own directory inside the sandbox and is the only place
   * the process may write, so it backs both the config path and the home path. Failures are
   * logged rather than thrown: a core that did not start still leaves a usable UI, and this
   * runs before the first frame.
   */
  private startCore(): void {
    try {
      const dir = this.context.filesDir;
      initCore(dir, this.resolveDeviceName());
      const err = getLastError();
      if (err.length > 0) {
        AppLog.w(TAG, 'core reported an error after init: %{public}s', err);
      }
    } catch (e) {
      AppLog.e(TAG, 'core init failed: %{public}s', messageOf(e));
    }
  }

  /**
   * The name this device advertises to a peer.
   *
   * This is the device's own name, not the app's: the name the user gave the phone in Settings,
   * then the market name ("HUAWEI Pura 80 Pro+"), then the product model. The app label is only a
   * last resort -- and never the raw `$string:app_name` resource reference, which is what the
   * platform's `applicationInfo.label` actually holds.
   */
  private resolveDeviceName(): string {
    try {
      const configured = settings.getValueSync(this.context, settings.general.DEVICE_NAME, '');
      if (configured.trim().length > 0 && !configured.startsWith('$string:')) {
        return configured.trim();
      }
    } catch (e) {
      AppLog.w(TAG, 'could not read the system device name: %{public}s', messageOf(e));
    }
    try {
      if (deviceInfo.marketName.length > 0) {
        return deviceInfo.marketName;
      }
      if (deviceInfo.productModel.length > 0) {
        return deviceInfo.productModel;
      }
    } catch (e) {
      AppLog.w(TAG, 'could not read the device model: %{public}s', messageOf(e));
    }
    const info = this.context.applicationInfo;
    if (info) {
      try {
        if (info.labelId > 0) {
          const resolved = this.context.resourceManager.getStringSync(info.labelId);
          if (resolved.length > 0 && !resolved.startsWith('$string:')) {
            return resolved;
          }
        }
      } catch (e) {
        AppLog.w(TAG, 'could not resolve the app label: %{public}s', messageOf(e));
      }
      const label = info.label ?? '';
      if (label.length > 0 && !label.startsWith('$string:')) {
        return label;
      }
    }
    return 'RD远控助手';
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // The page is loaded only after the stored theme has been applied. Starting both at once -- as
    // this first did -- leaves the ordering to chance, and a user who chose dark would watch the
    // app draw itself in the system's theme and then switch. Waiting costs one preference read
    // before the first frame.
    //
    // A failure must not stop the page loading. The theme is presentation: an app in the wrong
    // theme is still an app, and one that shows nothing is not.
    applyStoredTheme(this.context)
      .catch((e: Object) => {
        AppLog.w(TAG, 'could not restore the theme: %{public}s', messageOf(e));
      })
      .then(() => {
        windowStage.loadContent('pages/Index', (err) => {
          if (err.code) {
            return;
          }
          this.applyImmersiveWindow(windowStage);
          // Applied again once there is a window to apply it to.
          //
          // Setting the colour mode before the first frame was measured not to survive: the choice
          // is written, and the next launch still came up in the system's theme. The call is cheap
          // and idempotent, so it is made on both sides of the UI being created rather than
          // guessing which side the framework honours.
          applyStoredTheme(this.context).catch((e: Object) => {
            AppLog.w(TAG, 'could not reapply the theme: %{public}s', messageOf(e));
          });
        });
      });
  }

  /**
   * Tell the pages when the window is hidden.
   *
   * The continuous task keeps the session's connection alive in the background; without this
   * notice the UI's own polls (the session's 20ms event loop, the address book's 15s presence
   * question, the LAN scan) would keep waking the process for pages nobody can see. Timers are
   * restored on the way back, so the session's picture resumes without a reconnect.
   */
  onForeground(): void {
    setAppActive(true);
  }

  onBackground(): void {
    setAppActive(false);
  }

  /**
   * Lay the window out full screen and publish the areas the page must inset against.
   *
   * Wrapped in try/catch as a whole: this is best-effort presentation, and it runs from the
   * loadContent callback, where a throw escapes. The per-call `.catch()` below only handles
   * async rejection -- getMainWindowSync and getWindowAvoidArea are flagged as throwing
   * synchronously, which `.catch()` does not cover. Cosmetics are not worth failing a launch
   * for, and the rest of the app already treats this as best-effort.
   */
  private applyImmersiveWindow(windowStage: window.WindowStage): void {
    try {
      const win = windowStage.getMainWindowSync();

      // Full screen layout is what stops the system reserving a strip for the bars, which is
      // what the window-coloured band at the top and bottom was.
      win.setWindowLayoutFullScreen(true).catch(() => {});

      // Bar icons sit on our own background rather than on a system-drawn bar, so state which
      // surface they are over rather than leaving it to the default. Unavailable on 2in1, where
      // there is no such bar.
      // The icon colour, not black. It used to be hardcoded here, which quietly undid the theme
      // the launch had just restored: the stored theme is applied first and this ran after it.
      applySystemBarIcons(this.context);

      // A full-screen window means the framework no longer insets content: measured on device,
      // the tab bar sat flush against y=2848, the last row of pixels. So the insets have to be
      // read and applied by the page. Publishing the raw px here keeps the window arithmetic in
      // the ability and the layout in the page.
      this.publishAvoidArea(win, window.AvoidAreaType.TYPE_SYSTEM, STATUS_BAR_INSET_KEY);
      this.publishAvoidArea(win, window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
        NAV_INDICATOR_INSET_KEY);
      // lifts its keyboard panel by this, and needs the number as it changes, not at launch.

      // And again whenever they change. Reading them once was enough for a launch in one
      // orientation and no more: a rotation, the keyboard coming up or the system bars coming back
      // all change these heights, and the page kept laying out against the launch-time numbers --
      // a header under the status bar after rotating, or a tab bar under the gesture bar.
      win.on('avoidAreaChange', () => {
        this.publishAvoidArea(win, window.AvoidAreaType.TYPE_SYSTEM, STATUS_BAR_INSET_KEY);
        this.publishAvoidArea(win, window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
          NAV_INDICATOR_INSET_KEY);
        this.publishAvoidArea(win, window.AvoidAreaType.TYPE_KEYBOARD, KEYBOARD_INSET_KEY);
      });
      // The keyboard's own event as well: the system keyboard can collapse without the window's
      // avoid area changing, and the page needs to know either way so its own "keyboard is up" state
      // does not outlive the keyboard.
      win.on('keyboardHeightChange', (height: number) => {
        this.writeInset(KEYBOARD_INSET_KEY, height);
      });
    } catch (e) {
      AppLog.w(TAG, 'immersive window setup skipped: %{public}s', messageOf(e));
    }
  }

  /**
   * Publish one avoid area's height, in px, for the page to inset against.
   *
   * TYPE_SYSTEM is the status bar (its top rect); the navigation indicator is the gesture bar
   * at the bottom (its bottom rect). Anything not reported stays 0, so a device without one
   * simply gets no inset.
   *
   * Guarded per call rather than relying on the caller's try/catch. getWindowAvoidArea is
   * flagged as throwing, and if the first query threw, the second would never run -- leaving
   * the page with no top inset, i.e. the header under the status bar, which is the very defect
   * this was written to fix. One query failing must not cancel the other.
   */
  private publishAvoidArea(win: window.Window, type: window.AvoidAreaType, key: string): void {
    try {
      const area = win.getWindowAvoidArea(type);
      const height = type === window.AvoidAreaType.TYPE_SYSTEM
        ? area.topRect.height
        : area.bottomRect.height;
      this.writeInset(key, height);
    } catch (e) {
      AppLog.w(TAG, 'avoid area unavailable: %{public}s', key);
      // Explicit 0 rather than leaving the previous value: "no inset" is self-consistent.
      this.writeInset(key, 0);
    }
  }

  /**
   * Write one inset where the pages read it.
   *
   * One store, now that the last V1 page is migrated: the shared `WindowInsets` object is what
   * every page subscribes to, through `AppStorageV2`. The `AppStorage` key that stood beside it
   * during the migration is gone with the `@StorageProp` reads it fed.
   *
   * UI thread only, because `AppStorageV2` is UI state and is not thread-safe. Both callers are on
   * it: the window callbacks and this ability's lifecycle run on the UI thread.
   */
  private writeInset(key: string, height: number): void {
    const store = windowInsets();
    if (key === STATUS_BAR_INSET_KEY) {
      store.statusBarPx = height;
    } else if (key === NAV_INDICATOR_INSET_KEY) {
      store.navIndicatorPx = height;
    } else if (key === KEYBOARD_INSET_KEY) {
      store.keyboardPx = height;
    }
  }

  onDestroy(): void {
    if (this.screenCaptureBridge?.isRunning()) {
      this.screenCaptureBridge.stopCapture();
    }
  }
}
