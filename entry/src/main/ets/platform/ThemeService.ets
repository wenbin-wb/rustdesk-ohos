/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { resourceManager } from '@kit.LocalizationKit';
import { ConfigManager, ThemeChoice } from './ConfigStorage';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskTheme';

/**
 * Applies the chosen theme to the whole application.
 *
 * `setColorMode` is the application-level switch: it re-resolves every resource, so the app's own
 * colour tokens under the `dark` qualifier take over without any component knowing. That is why
 * the theme is a front-end concern here and never reaches the core -- nothing about it is ours to
 * compute, the resource system already has both sets.
 *
 * That was the design and it was not true: there was no `dark` set, so this switch changed the
 * colour mode and nothing else. The three theme choices in settings did nothing at all, and the
 * comment describing why they worked was the only thing saying they did. The dark set exists now.
 *
 * `COLOR_MODE_NOT_SET` is what "follow the system" means; there is no separate "auto" mode.
 */
export function applyTheme(context: common.Context, choice: number): void {
  try {
    const application = context.getApplicationContext();
    if (application === undefined) {
      hilog.warn(DOMAIN, TAG, 'no application context; the theme is unchanged');
      return;
    }
    let mode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    if (choice === ThemeChoice.Light) {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    } else if (choice === ThemeChoice.Dark) {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    application.setColorMode(mode);
    // The system bar icons are a raw colour given to the window, not a resource, so the theme
    // switch does not reach them on its own. Left alone they stay black, which is invisible on the
    // dark background this call just selected.
    applySystemBarIcons(context);
  } catch (e) {
    // Presentation only. A launch must not fail because the theme could not be set, and the app
    // still draws correctly in whatever the system chose.
    hilog.error(DOMAIN, TAG, 'could not set the colour mode: %{public}s', messageOf(e));
  }
}

/**
 * Point the system bar icons at the theme that is now in force.
 *
 * Read back from the resource manager rather than derived from the choice: "follow the system" has
 * no colour of its own, and the configuration the framework resolves is the only thing that knows
 * which way the system went. The window API takes a colour string, so this is also the one place
 * the theme has to be turned into a literal.
 */
export function applySystemBarIcons(context: common.Context): void {
  try {
    const manager: resourceManager.ResourceManager = context.resourceManager;
    const configuration: resourceManager.Configuration = manager.getConfigurationSync();
    const dark = configuration.colorMode === resourceManager.ColorMode.DARK;
    const icons = dark ? '#FFFFFF' : '#000000';
    window.getLastWindow(context).then((win: window.Window) => {
      win.setWindowSystemBarProperties({
        statusBarContentColor: icons,
        navigationBarContentColor: icons
      });
    }).catch((e: Object) => {
      hilog.warn(DOMAIN, TAG, 'could not set the bar icons: %{public}s', messageOf(e));
    });
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'could not read the colour mode: %{public}s', messageOf(e));
  }
}

/**
 * Read the stored choice and apply it.
 *
 * Called once at launch, before the first frame, so the app does not draw in one theme and then
 * switch to another.
 */
export async function applyStoredTheme(context: common.Context): Promise<void> {
  const stored = await ConfigManager.getInstance().getThemeChoice();
  applyTheme(context, stored);
}
