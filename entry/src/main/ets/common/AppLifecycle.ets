/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppLog } from './AppLog';

/**
 * Whether the ability is in the foreground, plus the pages and services that poll for it.
 *
 * A remote session holds a continuous task so the connection survives a trip to another app.
 * That is not a reason for every page's timer to keep running at full speed: the address book's
 * presence poll, the session's 20ms event poll and the clipboard bridge have nothing useful to
 * do while the window is hidden. Stopping them on `onBackground` and restoring them on
 * `onForeground` keeps the session alive without keeping the UI's polling alive with it.
 *
 * A tiny listener list is enough here. ArkTS UI state (@ObservedV2) would rebuild views for a
 * value they do not draw, while the only consumers are timers owned by the pages themselves.
 */
type AppLifecycleListener = (active: boolean) => void;

let active: boolean = true;
const listeners: Set<AppLifecycleListener> = new Set();

/** Whether the ability is currently in the foreground. */
export function appIsActive(): boolean {
  return active;
}

/**
 * Register a listener for foreground/background changes.
 *
 * The listener is called once immediately with the current state, so a page that is created while
 * the app is in the background does not wait for the next switch to learn that its timers should
 * not start. The returned function removes the listener; pages call it in aboutToDisappear.
 */
export function onAppLifecycleChange(listener: AppLifecycleListener): () => void {
  listeners.add(listener);
  listener(active);
  return () => {
    listeners.delete(listener);
  };
}

/**
 * Called by the ability from onForeground/onBackground.
 *
 * Copies the list before notifying: a listener is allowed to unregister itself, and a mutation
 * during forEach would skip the next listener. A failing listener is logged and does not keep
 * the other pages from learning about the switch.
 */
export function setAppActive(value: boolean): void {
  if (active === value) {
    return;
  }
  active = value;
  const snapshot: AppLifecycleListener[] = [];
  listeners.forEach((listener: AppLifecycleListener) => {
    snapshot.push(listener);
  });
  for (const listener of snapshot) {
    try {
      listener(value);
    } catch (e) {
      AppLog.w('AppLifecycle', 'lifecycle listener failed: %{public}s', e instanceof Error
        ? e.message : 'unknown');
    }
  }
}
