/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { setPeerAlias, setPeerOption, getPeerOption } from '../platform/RustDeskBridge';

/**
 * A device's own name and note.
 *
 * These three functions used to live beside the one-field text dialog that edited them. The dialog
 * is now CustomContentDialog itself, built from the tab that opens it (a @CustomDialog component
 * cannot host CustomContentDialog inside itself -- see Index.serverSettingsDialogController for
 * what that does on a device), so the data half is on its own here, shared by the remote tab and the
 * address book, which both edit the same record.
 */

/**
 * The per-peer option keys the core stores a note under.
 *
 * Two keys because the account and this device each keep their own: `preset-note` is this device's,
 * and `preset-address-book-note` is what the account synced. Writing both is what makes a note set
 * here survive a restart and still be there when the account's book is re-fetched -- writing only
 * the local one would be overwritten by the next sync.
 */
const OPTION_NOTE = 'preset-note';
const OPTION_AB_NOTE = 'preset-address-book-note';

/** Set the local name for a device. */
export function applyAlias(id: string, alias: string): void {
  setPeerAlias(id, alias);
}

/** Read the note stored for a device, preferring the account's copy when there is one. */
export function readNote(id: string): string {
  const abNote = getPeerOption(id, OPTION_AB_NOTE);
  if (abNote.length > 0) {
    return abNote;
  }
  return getPeerOption(id, OPTION_NOTE);
}

/** Store a note for a device, under both keys so a sync does not lose it. */
export function writeNote(id: string, note: string): void {
  setPeerOption(id, OPTION_NOTE, note);
  setPeerOption(id, OPTION_AB_NOTE, note);
}
