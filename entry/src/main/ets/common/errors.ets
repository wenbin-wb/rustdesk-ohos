/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */

/**
 * A thrown value as something worth reading in a log.
 *
 * `JSON.stringify(error)` looks right and yields `"{}"`: an Error's `message` and `stack` are
 * non-enumerable properties, so the serialiser finds nothing to copy. That is how real failures
 * were logged as an empty object and then mistaken for "no error" -- thirty-odd call sites did it.
 *
 * A caught value is `unknown` in the language and an `Object` at runtime, and can be anything a
 * library chose to throw: an Error, a plain object, a string, or a number. Each is handled, and an
 * empty description falls back to the type name rather than to an empty line.
 */
export function messageOf(e: Object | null | undefined): string {
  if (e === null || e === undefined) {
    return 'no error given';
  }
  if (e instanceof Error) {
    // `name` first: it distinguishes a TypeError from a network failure even when the message is
    // the generic one the runtime makes up.
    const text = e.message.trim();
    return text.length > 0 ? `${e.name}: ${text}` : e.name;
  }
  const text = String(e).trim();
  // A plain object stringifies to "[object Object]", which says less than the JSON it replaced.
  // The bridge and a few libraries throw objects rather than Errors, and their fields are the whole
  // description, so try the structured form before giving up on it.
  if (text === '[object Object]') {
    try {
      const json = JSON.stringify(e);
      if (json && json !== '{}' && json.length > 0) {
        return json;
      }
    } catch (ignored) {
      // Cyclic or otherwise unserialisable: the plain form is all there is.
    }
    // No enumerable fields either, so at least say what kind of value it was. `typeof` rather than
    // `Object.prototype.toString.call`, which ArkTS does not allow.
    return `unreadable ${typeof e} value`;
  }
  return text.length > 0 ? text : 'unknown error';
}

/**
 * The full description, including where it was thrown, for an error boundary or a crash log.
 *
 * Separate from {@link messageOf} because the stack is noise in an ordinary warning and the only
 * useful thing when something failed unexpectedly.
 *
 * Has no caller in this tree yet: every catch site reports through {@link messageOf}, which is the
 * right level for a warning. It is kept -- and exported -- as the thing an error boundary should
 * call when one is added, rather than being rewritten from memory at that point.
 */
export function describeOf(e: Object | null | undefined): string {
  if (e instanceof Error && e.stack && e.stack.length > 0) {
    return `${messageOf(e)}\n${e.stack}`;
  }
  return messageOf(e);
}
