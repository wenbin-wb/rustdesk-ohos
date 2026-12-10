/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { ServerConfig } from '../platform/ConfigStorage';

/** Which server field an input edits. */
export enum ServerField {
  Id,
  Relay,
  Api,
  Key
}

/**
 * The rules a server configuration has to satisfy before it is written.
 *
 * They live in a plain module rather than inside the dialog because `CustomContentDialog` is itself
 * a `@CustomDialog`: it has to be the dialog controller's builder (see the comment on
 * Index.serverSettingsDialogController), so the dialog, and everything it validates, belongs to the
 * page. What is left here is pure, which is also what lets check_pure_helpers.ps1 restate it.
 *
 * The fields end up as hosts and URLs. A value with a space, a scheme written twice, or a path where
 * a host belongs is accepted by the store and then fails silently when the core tries to use it --
 * the app simply never connects, with nothing pointing at the field that caused it. An empty field
 * means "built-in", which is why empty is allowed.
 */

/**
 * What is wrong with a configuration, or `undefined` when nothing is.
 *
 * `undefined` rather than a resource-plus-sentinel: a Resource has no empty value, and the caller
 * only wants "the message to show, or nothing to show".
 */
export function invalidServerField(cfg: ServerConfig): Resource | undefined {
  const hosts: string[] = [cfg.idServer, cfg.relayServer];
  for (const host of hosts) {
    if (host.length > 0 && !isHost(host)) {
      return $r('app.string.dialog_server_bad_host');
    }
  }
  if (cfg.apiServer.length > 0 && !isApiAddress(cfg.apiServer)) {
    return $r('app.string.dialog_server_bad_api');
  }
  if (cfg.key.length > 0 && /\s/.test(cfg.key)) {
    return $r('app.string.dialog_server_bad_key');
  }
  return undefined;
}

/**
 * Whether the API server is addressed over plain HTTP.
 *
 * Signing in sends a password and the reply carries a bearer token, so this is the one field where
 * a scheme is a security decision rather than a preference. Loopback is exempt: a server on the
 * same machine never leaves the device, and refusing it would break local development.
 */
export function apiServerIsCleartext(api: string): boolean {
  const value = api.trim().toLowerCase();
  if (!value.startsWith('http://')) {
    return false;
  }
  const rest = value.substring('http://'.length);
  const host = rest.split('/')[0].split(':')[0];
  return !(host === 'localhost' || host === '127.0.0.1' || host === '[::1]' || host === '::1');
}

/** `host`, `host:port` or `[v6]:port` -- the forms a rendezvous or relay address takes. */
function isHost(value: string): boolean {
  if (/\s/.test(value)) {
    return false;
  }
  let rest = value;
  if (rest.startsWith('[')) {
    // A bracketed IPv6 literal, optionally with a port.
    const close = rest.indexOf(']');
    if (close < 0) {
      return false;
    }
    rest = rest.substring(close + 1);
    return rest.length === 0 || /^:\d+$/.test(rest);
  }
  const colon = rest.lastIndexOf(':');
  if (colon >= 0) {
    const port = rest.substring(colon + 1);
    if (!/^\d+$/.test(port)) {
      return false;
    }
    rest = rest.substring(0, colon);
  }
  // No scheme and no path: a host is a name, not a URL.
  return rest.length > 0 && !/[/\\]/.test(rest);
}

/** A host or an http(s) URL, with nothing in it that a URL cannot contain. */
function isApiAddress(value: string): boolean {
  if (/\s/.test(value)) {
    return false;
  }
  let rest = value;
  if (rest.startsWith('https://')) {
    rest = rest.substring('https://'.length);
  } else if (rest.startsWith('http://')) {
    rest = rest.substring('http://'.length);
  }
  // Anything left that names a scheme again means the field was written twice.
  if (rest.indexOf('://') >= 0) {
    return false;
  }
  return isHost(rest.split('/')[0]) && rest.length > 0;
}
