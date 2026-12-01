/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * What an address book is called on screen.
 *
 * The account's own book is named by the server, and the core identifies it by that exact string --
 * "My address book" is a key, not a label. Renaming it in the data would stop the app recognising
 * the book, so the translation happens here, at the point of display, and every place that shows a
 * book name goes through this function.
 *
 * It has to be shared for exactly that reason: the rule was applied to the title bar and forgotten
 * in the device list, which then showed the raw English key under a title that read correctly.
 */

/**
 * The name the server gives the account's own address book.
 *
 * A contract with the core rather than a label: a book named anything else is treated as a shared
 * one. Defined here and nowhere else -- it is imported by the book-name mapping below and by
 * platform/AccountService.ets.
 */
export const PERSONAL_BOOK = 'My address book';

/**
 * The name to show for a book.
 *
 * The account's own book becomes a translated string; every other book keeps the name its owner
 * gave it.
 */
export function bookDisplayName(name: string): ResourceStr {
  return name === PERSONAL_BOOK ? $r('app.string.ab_personal_book') : name;
}
