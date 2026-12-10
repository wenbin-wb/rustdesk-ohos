/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * A resource or a plain string, as text.
 *
 * Needed wherever a value has to leave the UI and be written down -- a diagnostics line, a toast
 * message that is also recorded -- because a `Resource` is an id, not a sentence.
 */
export function textOf(value: ResourceStr): string {
  if (typeof value === 'string') {
    return value;
  }
  try {
    // The resource manager is what turns the id into the string for the current locale; there is no
    // synchronous API on ResourceStr itself.
    return getContext().resourceManager.getStringSync(value.id);
  } catch (e) {
    return '';
  }
}
