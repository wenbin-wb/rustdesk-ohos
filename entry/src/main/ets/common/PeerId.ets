/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */

/**
 * Device ids, in the one shape the app compares them by.
 *
 * The same device reaches this app spelled three ways: the account sends it grouped for reading
 * ("174 361 862 1"), the core's own stores key it bare ("1743618621"), and whatever the user types
 * is either. Comparing the raw strings therefore splits one machine into two rows and makes a
 * presence answer miss the row it belongs to -- which is exactly what happened between the Recent
 * list and the address book.
 *
 * Normalising is only ever for comparison and for storage keys. What is *shown* is the grouped
 * form, because that is how every RustDesk client writes an id and an ungrouped run of digits is
 * hard to read back.
 */

/**
 * The canonical key: the id with the grouping whitespace removed.
 *
 * Only whitespace, and only because that is the grouping the account inserts. A colon or a dash
 * can be part of an id in some of the core's own keys, so stripping anything else would merge ids
 * that are not the same device.
 */
export function idKey(id: string): string {
  return id.replace(/\s+/g, '');
}

/** Whether two spellings are the same device. */
export function sameId(a: string, b: string): boolean {
  return idKey(a) === idKey(b);
}

/**
 * Group the digits in threes, the way the desktop clients write an id.
 *
 * Idempotent: grouping an already-grouped id gives the same string back, so a value can be
 * formatted on the way into a title and again on the way into a subtitle without doubling up.
 */
export function formatId(id: string): string {
  const raw = idKey(id);
  const chunks: string[] = [];
  for (let i = 0; i < raw.length; i += 3) {
    chunks.push(raw.substring(i, Math.min(i + 3, raw.length)));
  }
  return chunks.join(' ');
}

/**
 * Whether an id is one this app can try to connect to.
 *
 * Digits only, which is what the rendezvous server issues. An empty field or a pasted id with
 * letters is refused before a session is opened, so the user gets a message instead of a session
 * that hangs.
 */
export function isConnectableId(id: string): boolean {
  const raw = idKey(id);
  return raw.length > 0 && /^[0-9]+$/.test(raw);
}
