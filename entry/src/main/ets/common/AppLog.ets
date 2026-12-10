/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { textOf } from './ResourceText';

/**
 * The app's own log, on disk, so a user can send it.
 *
 * hilog is where a developer looks, but it is not something a user can hand over: reading it needs
 * `hdc` on a developer-mode device, and a release install has neither. Every line this app logs
 * therefore also goes to a file inside its own sandbox, which the diagnostics export can read and
 * the user can attach to a bug report.
 *
 * Written to be dull on purpose: one file, one rotate, append-and-flush once a second. A logger that
 * can itself fail interestingly is worse than no logger.
 */
const DOMAIN = 0x0000;
const TAG = 'RustDeskLog';

/** Rotate at this size: half a megabyte is a session's worth of lines and small enough to attach. */
const MAX_FILE_BYTES = 512 * 1024;

/** How many lines the export takes from the end of the file. */
const TAIL_LINES = 800;

/** Flush interval. A second of lines lost in a crash is worth not writing on every log call. */
const FLUSH_MS = 1000;

let logFile = '';
let fileBytes = 0;
let pending: string[] = [];
let timerId: number = -1;

function two(value: number): string {
  return value < 10 ? '0' + value.toString() : value.toString();
}

function three(value: number): string {
  if (value < 10) {
    return '00' + value.toString();
  }
  return value < 100 ? '0' + value.toString() : value.toString();
}

/** `2026-12-10 16:40:01.123 I/tag message` */
function line(level: string, tag: string, message: string): string {
  const now = new Date();
  const stamp = `${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())} `
    + `${two(now.getHours())}:${two(now.getMinutes())}:${two(now.getSeconds())}.`
    + `${three(now.getMilliseconds())}`;
  return `${stamp} ${level}/${tag} ${message}\n`;
}

/**
 * Fill in a hilog-style format string for the file.
 *
 * The call sites keep hilog's own `%{public}s` / `%{public}d` because they are also sent to hilog;
 * this is the copy that goes to disk, and it must read as a sentence there too.
 */
function asLoggable(value: string | number | Resource): string | number {
  if (typeof value === 'string' || typeof value === 'number') {
    return value;
  }
  // A Resource argument is a message that happens to live in the resource files; logged as its text,
  // because a report full of resource ids explains nothing.
  return textOf(value);
}

function format(template: string, args: (string | number | Resource)[]): string {
  let out = template;
  let next = 0;
  for (;;) {
    const match = out.indexOf('%{public}', next) >= 0
      ? out.indexOf('%{public}', next)
      : out.indexOf('%{public', next);
    if (match < 0) {
      break;
    }
    const close = out.indexOf('}', match);
    if (close < 0) {
      break;
    }
    const value = next < args.length ? asLoggable(args[next]) : '';
    // The type letter after the brace ("s", "d", ...) belongs to the placeholder, not to the text.
    let after = close + 1;
    const typeChar = out.charAt(after);
    if (typeChar >= 'a' && typeChar <= 'z') {
      after = after + 1;
    }
    out = out.substring(0, match) + value.toString() + out.substring(after);
    next = next + 1;
  }
  return out;
}

/** Start the file sink. Called once, from the ability, before anything else logs. */
export function installLog(context: common.UIAbilityContext): void {
  if (logFile.length > 0) {
    return;
  }
  try {
    const dir = context.filesDir + '/logs';
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir);
    }
    logFile = dir + '/app.log';
    try {
      fileBytes = fileIo.statSync(logFile).size;
    } catch (e) {
      fileBytes = 0;
    }
    timerId = setInterval(() => {
      flush();
    }, FLUSH_MS);
    hilog.info(DOMAIN, TAG, 'app log at %{public}s', logFile);
  } catch (e) {
    // No file sink: the app still runs, it just logs to hilog only. Said out loud once.
    hilog.error(DOMAIN, TAG, 'could not open the app log: %{public}s', e instanceof Error
      ? e.message : 'unknown');
  }
}

/** Write what is buffered. Safe to call at any time, including when the sink is not installed. */
export function flush(): void {
  if (logFile.length === 0 || pending.length === 0) {
    return;
  }
  const text = pending.join('');
  pending = [];
  try {
    if (fileBytes + text.length > MAX_FILE_BYTES) {
      const old = logFile + '.1';
      try {
        if (fileIo.accessSync(old)) {
          fileIo.unlinkSync(old);
        }
      } catch (e) {
        // A rotation that cannot delete the previous file is not worth losing this one over.
      }
      fileIo.renameSync(logFile, old);
      fileBytes = 0;
    }
    const file = fileIo.openSync(logFile,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.APPEND);
    try {
      fileIo.writeSync(file.fd, text);
    } finally {
      fileIo.closeSync(file);
    }
    fileBytes = fileBytes + text.length;
  } catch (e) {
    hilog.error(DOMAIN, TAG, 'could not write the app log: %{public}s', e instanceof Error
      ? e.message : 'unknown');
  }
}

/**
 * The last lines of the log, oldest first.
 *
 * Flushed first: a report that omits the minute the user is reporting is worse than no report.
 */
export function logTail(): string {
  flush();
  if (logFile.length === 0) {
    return '';
  }
  try {
    if (!fileIo.accessSync(logFile)) {
      return '';
    }
    const size = fileIo.statSync(logFile).size;
    const file = fileIo.openSync(logFile, fileIo.OpenMode.READ_ONLY);
    try {
      const buffer = new ArrayBuffer(size);
      fileIo.readSync(file.fd, buffer);
      const lines = new Uint8Array(buffer);
      // Decoded by hand rather than with a TextDecoder: the log is ASCII plus UTF-8 text, and
      // util.TextDecoder would pull another module in for one call.
      let text = '';
      for (let i = 0; i < lines.length; i++) {
        text = text + String.fromCharCode(lines[i]);
      }
      const all = text.split('\n');
      const start = all.length > TAIL_LINES ? all.length - TAIL_LINES : 0;
      return all.slice(start).join('\n');
    } finally {
      fileIo.closeSync(file);
    }
  } catch (e) {
    hilog.error(DOMAIN, TAG, 'could not read the app log: %{public}s', e instanceof Error
      ? e.message : 'unknown');
    return '';
  }
}

/** Where the file is, for the report header. */
export function logPath(): string {
  return logFile;
}

function emit(level: string, tag: string, template: string, args: (string | number | Resource)[]): void {
  // Resolved once, then used by both sinks: hilog cannot format a Resource, and the file wants the
  // text either way.
  const resolved: (string | number)[] = args.map((value: string | number | Resource) => asLoggable(value));
  if (level === 'E') {
    hilog.error(DOMAIN, tag, template, ...resolved);
  } else if (level === 'W') {
    hilog.warn(DOMAIN, tag, template, ...resolved);
  } else if (level === 'D') {
    hilog.debug(DOMAIN, tag, template, ...resolved);
  } else {
    hilog.info(DOMAIN, tag, template, ...resolved);
  }
  if (logFile.length > 0) {
    pending.push(line(level, tag, format(template, args)));
    // Bounded, so a log storm cannot exhaust memory before the timer drains it.
    if (pending.length > 2000) {
      flush();
    }
  }
}

/** Debug, info, warn, error -- the same four levels hilog has. */
export class AppLog {
  public static d(tag: string, template: string, ...args: (string | number | Resource)[]): void {
    emit('D', tag, template, args);
  }

  public static i(tag: string, template: string, ...args: (string | number | Resource)[]): void {
    emit('I', tag, template, args);
  }

  public static w(tag: string, template: string, ...args: (string | number | Resource)[]): void {
    emit('W', tag, template, args);
  }

  public static e(tag: string, template: string, ...args: (string | number | Resource)[]): void {
    emit('E', tag, template, args);
  }
}
