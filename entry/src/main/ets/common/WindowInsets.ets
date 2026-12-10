/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppStorageV2 } from '@kit.ArkUI';

/**
 * The window's system insets, in px, shared between the ability and the pages.
 *
 * The window is laid out full screen (see EntryAbility.applyImmersiveWindow), so the framework
 * insets nothing and the pages have to keep their own controls clear of the status bar and the
 * gesture bar. The ability reads both from the window and publishes them here.
 *
 * This used to be two `AppStorage` keys read through `@StorageProp`, which is V1 state management.
 * The V2 answer to the same problem is a single shared object registered with `AppStorageV2`: the
 * class fields are `@Trace`d, so a page that reads them re-renders when the ability writes, and the
 * ability and the pages share the one instance rather than replicating a value per page.
 */
@ObservedV2
export class WindowInsets {
  /** The status bar's height, px. */
  @Trace statusBarPx: number = 0;
  /** The navigation (gesture) bar's height, px. */
  @Trace navIndicatorPx: number = 0;
  /**
   * The soft keyboard's height, px, or zero when it is down.
   *
   * The page keeps its own "keyboard is up" state, and the system can hide the keyboard without
   * asking anyone -- the keyboard's own collapse control, or the back gesture. Without this number
   * that state stayed true, so the capsule kept its keyboard button lit and the session went on
   * laying itself out for a keyboard that was no longer there.
   */
  @Trace keyboardPx: number = 0;
}

/** The key both sides connect through. One string, so they cannot drift apart. */
const WINDOW_INSETS_KEY: string = 'windowInsets';

/**
 * The store keys, named once so the ability and this file cannot drift apart.
 *
 * They were the V1 `AppStorage` keys too, during the migration; nothing reads them as storage any
 * more, but the names stay because they say what the two numbers are.
 */
export const STATUS_BAR_INSET_KEY: string = 'statusBarInsetPx';
export const NAV_INDICATOR_INSET_KEY: string = 'navIndicatorInsetPx';
export const KEYBOARD_INSET_KEY: string = 'keyboardInsetPx';

/**
 * The one shared instance.
 *
 * `connect` creates it on first use and hands back the same object afterwards. It must be called on
 * the UI thread -- `AppStorageV2` is UI state and is not thread-safe (the official page says so:
 * "需要配合UI使用（UI线程）"). Everything that calls it here already is: the ability's
 * `onWindowStageCreate`/window callbacks run on the UI thread, as do the pages.
 */
export function windowInsets(): WindowInsets {
  const store = AppStorageV2.connect(WindowInsets, WINDOW_INSETS_KEY, () => new WindowInsets());
  // `connect` types its result as `WindowInsets | undefined`, undefined only when another type is
  // already registered at the key. The key is private to this file and the type never changes, so
  // the assertion cannot be wrong at runtime; failing here loudly would be better than a silently
  // missing inset, which is a layout bug nobody sees until it is on a real screen.
  return store!;
}
