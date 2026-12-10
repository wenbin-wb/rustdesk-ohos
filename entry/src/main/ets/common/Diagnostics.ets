/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * A small ring of what the app did, for a bug report.
 *
 * The app logs through hilog, which a user cannot read: hilog needs a debug connection, and a
 * release build's log is not something anyone can be asked to attach. So the dozen events that would
 * actually explain a fault -- when a session started, why it failed, which presence query was
 * refused -- are also kept here, in memory, and handed to the diagnostics export.
 *
 * Deliberately not a full log sink: every line this keeps is a line that ends up in a file a user
 * shares, so it holds events, not render-loop noise, and never a password, a token or an id the peer
 * did not already show on screen.
 */
const DOMAIN = 0x0000;

/** How many entries are kept. Enough for a session's worth of events, small enough to paste. */
const CAPACITY = 200;

/** One recorded line, already formatted. */
const entries: string[] = [];

function stamp(): string {
  const now = new Date();
  const pad = (value: number, width: number): string => {
    let text = value.toString();
    while (text.length < width) {
      text = '0' + text;
    }
    return text;
  };
  return `${pad(now.getHours(), 2)}:${pad(now.getMinutes(), 2)}:${pad(now.getSeconds(), 2)}`
    + `.${pad(now.getMilliseconds(), 3)}`;
}

/**
 * Record one event.
 *
 * `scope` names the area ("session", "config", "presence"); the message is written as given, so the
 * caller decides how much detail is safe to keep.
 */
export function record(scope: string, message: string): void {
  entries.push(`${stamp()} ${scope}: ${message}`);
  if (entries.length > CAPACITY) {
    entries.splice(0, entries.length - CAPACITY);
  }
}

/** Everything recorded so far, oldest first. */
export function recordedLines(): string[] {
  return entries.slice();
}

/** Forget everything, for the report that follows a "clear" in the UI. */
export function clearRecorded(): void {
  entries.length = 0;
}
