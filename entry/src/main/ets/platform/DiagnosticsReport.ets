/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { display } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { FilePickerBridge } from './FilePickerBridge';
import {
  getApiServer, getBridgeVersion, getCoreBuildDate, getCoreVersion, getHomeDir, getMyId, getOption
} from './RustDeskBridge';
import { recordedLines } from '../common/Diagnostics';
import { AppLog } from '../common/AppLog';
import { logPath, logTail } from '../common/AppLog';

/**
 * The bug report a user can actually send.
 *
 * A fault in a remote-desktop client is almost always "it did not connect" or "the picture broke",
 * and both are answered by the same handful of facts: which build, which core, which server, which
 * device, and what the app said it was doing at the time. All of that is already in memory; the job
 * here is to write it as one plain-text file a user can attach to a message.
 */
export interface DiagnosticReport {
  /** The report itself, ready to paste. */
  text: string;
  /** A file name that says whose report it is without opening it. */
  fileName: string;
}

/** How much of the core log the report carries, from its end. */
const CORE_LOG_TAIL_BYTES = 256 * 1024;

/** Mask a relay key: its first and last four characters are enough to tell two keys apart. */
function maskKey(key: string): string {
  if (key.length === 0) {
    return '(none)';
  }
  if (key.length <= 8) {
    return '****';
  }
  return key.substring(0, 4) + '...' + key.substring(key.length - 4);
}

/**
 * One value, or a placeholder.
 *
 * Several of these reads throw before the core is up, and a report is worth writing anyway.
 */
function orPlaceholder(value: string, fallback: string): string {
  return value.length > 0 ? value : fallback;
}

function two(value: number): string {
  return value < 10 ? '0' + value.toString() : value.toString();
}

/** Build the report. Synchronous: every value it reads is already in memory. */
export function buildDiagnosticReport(): DiagnosticReport {
  const now = new Date();
  const stamp = `${now.getFullYear()}${two(now.getMonth() + 1)}${two(now.getDate())}`
    + `-${two(now.getHours())}${two(now.getMinutes())}`;
  const lines: string[] = [];
  lines.push('RD远控 诊断报告 / diagnostics');
  lines.push(`生成时间 ${now.toISOString()}`);
  lines.push('');

  lines.push('[应用]');
  try {
    lines.push(`核心版本 ${orPlaceholder(getCoreVersion(), '?')}`);
    lines.push(`核心构建 ${orPlaceholder(getCoreBuildDate(), '?')}`);
    lines.push(`桥接版本 ${orPlaceholder(getBridgeVersion(), '?')}`);
  } catch (e) {
    lines.push('核心信息不可读 (core not up)');
  }
  lines.push('');

  lines.push('[设备]');
  lines.push(`型号 ${deviceInfo.productModel}`);
  lines.push(`系统 ${deviceInfo.osFullName}`);
  lines.push(`ABI ${deviceInfo.abiList}`);
  try {
    const screen = display.getDefaultDisplaySync();
    lines.push(`屏幕 ${screen.width}x${screen.height}px @ ${screen.densityDPI}dpi`);
  } catch (e) {
    lines.push('屏幕 (unknown)');
  }
  lines.push('');

  lines.push('[服务器]');
  try {
    // Read through the core's own options: they are what it connects with. The key is masked -- a
    // report is shared, and a relay key is a server credential.
    lines.push(`API ${orPlaceholder(getApiServer(), '(none)')}`);
    lines.push(`ID 服务器 ${orPlaceholder(getOption('custom-rendezvous-server').trim(), '(default)')}`);
    lines.push(`中继服务器 ${orPlaceholder(getOption('relay-server').trim(), '(default)')}`);
    lines.push(`公钥 ${maskKey(getOption('key').trim())}`);
    lines.push(`本机 ID ${orPlaceholder(getMyId(), '?')}`);
  } catch (e) {
    lines.push('服务器信息不可读 (core not up)');
  }
  lines.push('');

  lines.push('[应用日志]');
  // The whole point of the log file: everything the app logged, not a curated list. The path is in
  // the header too, because a developer with the device can pull the untruncated file.
  const file = logPath();
  lines.push(`文件 ${file.length > 0 ? file : '(未写入)'}`);
  const tail = logTail();
  if (tail.length === 0) {
    lines.push('(空)');
  } else {
    lines.push(tail);
  }
  lines.push('');

  lines.push('[核心日志]');
  // The core logs to files of its own (see hbb_common::init_log_with_filter); they live next to the
  // app's log so one export covers both. Newest file, tail only.
  const core = coreLogTail();
  if (core.length === 0) {
    lines.push('(空)');
  } else {
    lines.push(core);
  }
  lines.push('');

  lines.push('[最近事件]');
  const recorded = recordedLines();
  if (recorded.length === 0) {
    lines.push('(空)');
  } else {
    for (const line of recorded) {
      lines.push(line);
    }
  }
  lines.push('');
  return { text: lines.join('\n'), fileName: `rdremote-diagnostics-${stamp}.txt` };
}

/**
 * The newest core log, tail only.
 *
 * The core writes one file per day (and rotates by size) under `logs/core`; the newest is the one
 * that covers the session being reported.
 */
function coreLogTail(): string {
  const home = getHomeDir();
  if (home.length === 0) {
    return '';
  }
  // Where the core puts its logs depends on the platform branch it takes; ask each candidate rather
  // than assume one. Newest file wins, because that is the one covering the session being reported.
  const roots: string[] = [
    home + '/.local/share/logs',
    home + '/logs/core'
  ];
  let newestPath = '';
  let newestAt = 0;
  for (const root of roots) {
    try {
      if (!fileIo.accessSync(root)) {
        continue;
      }
      const files = fileIo.listFileSync(root, { recursion: true, listNum: 200 });
      for (const relative of files) {
        if (!relative.endsWith('.log')) {
          continue;
        }
        // The app's own log sits under one of these trees and is not a core log; the report already
        // carries it in its own section.
        if (relative.indexOf('app.log') >= 0) {
          continue;
        }
        const full = root.replace(/\/$/, '') + '/' + relative;
        try {
          const stat = fileIo.statSync(full);
          if (stat.mtime * 1000 > newestAt && stat.size > 0) {
            newestAt = stat.mtime * 1000;
            newestPath = full;
          }
        } catch (e) {
          // Gone between listing and stat: nothing to report.
        }
      }
    } catch (e) {
      // A root that cannot be listed is simply not where the logs are.
    }
  }
  if (newestPath.length === 0) {
    AppLog.w('RustDeskDiag', 'no core log found under %{public}s', home);
    return '';
  }
  try {
    const size = fileIo.statSync(newestPath).size;
    // The last 256 KB: enough for the end of a session, small enough to keep the report pastable.
    const take = size > CORE_LOG_TAIL_BYTES ? CORE_LOG_TAIL_BYTES : size;
    const file = fileIo.openSync(newestPath, fileIo.OpenMode.READ_ONLY);
    let raw = '';
    try {
      const buffer = new ArrayBuffer(take);
      fileIo.readSync(file.fd, buffer, { offset: size - take, length: take });
      raw = utf8(buffer);
    } finally {
      fileIo.closeSync(file);
    }
    // One line saying which file and how much: it lands in the app log, and it is what makes a
    // report that is missing core lines explain itself.
    AppLog.i('RustDeskDiag', 'core log %{public}s, last %{public}d of %{public}d bytes',
      newestPath, take, size);
    return `文件 ${newestPath}（最后 ${take} 字节）\n` + raw;
  } catch (e) {
    AppLog.w('RustDeskDiag', 'could not read the core log: %{public}s',
      e instanceof Error ? e.message : 'unknown');
    return '';
  }
}

/**
 * The buffer as text.
 *
 * A hand-rolled UTF-8 decode rather than util.TextDecoder: one call site does not justify the extra
 * module, and the logs are mostly ASCII with occasional Chinese in error messages.
 */
function utf8(buffer: ArrayBuffer): string {
  const bytes = new Uint8Array(buffer);
  let out = '';
  let i = 0;
  while (i < bytes.length) {
    const first = bytes[i];
    if (first < 0x80) {
      out = out + String.fromCharCode(first);
      i = i + 1;
    } else if (first >= 0xC0 && first < 0xE0 && i + 1 < bytes.length) {
      out = out + String.fromCharCode(((first & 0x1F) << 6) | (bytes[i + 1] & 0x3F));
      i = i + 2;
    } else if (first >= 0xE0 && first < 0xF0 && i + 2 < bytes.length) {
      out = out + String.fromCharCode(((first & 0x0F) << 12)
        | ((bytes[i + 1] & 0x3F) << 6) | (bytes[i + 2] & 0x3F));
      i = i + 3;
    } else if (first >= 0xF0 && i + 3 < bytes.length) {
      const code = ((first & 0x07) << 18) | ((bytes[i + 1] & 0x3F) << 12)
        | ((bytes[i + 2] & 0x3F) << 6) | (bytes[i + 3] & 0x3F);
      const adjusted = code - 0x10000;
      out = out + String.fromCharCode(0xD800 + (adjusted >> 10))
        + String.fromCharCode(0xDC00 + (adjusted & 0x3FF));
      i = i + 4;
    } else {
      i = i + 1;
    }
  }
  return out;
}

/**
 * Write the report next to the logs, without asking anyone.
 *
 * Called at startup (after the core has had a moment to come up) and again whenever the export runs:
 * a support case can be answered from one file pulled off the device, and a user whose app misbehaves
 * before they reach the settings page still produces one.
 */
export function writeReportSnapshot(): void {
  const home = getHomeDir();
  if (home.length === 0) {
    return;
  }
  try {
    const dir = home + '/logs';
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir);
    }
    const report = buildDiagnosticReport();
    const path = dir + '/last-report.txt';
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, report.text);
    } finally {
      fileIo.closeSync(file);
    }
  } catch (e) {
    AppLog.w('RustDeskDiag', 'could not write the report snapshot: %{public}s',
      e instanceof Error ? e.message : 'unknown');
  }
}

/**
 * Ask the user where to put the report, then write it there.
 *
 * The system save dialog, not a private directory: a file the app writes for itself is one the user
 * cannot attach to anything, which defeats the purpose of exporting it.
 *
 * Returns the chosen file name, or empty when the user cancelled.
 */
export async function saveDiagnosticReport(context: common.UIAbilityContext,
                                           report: DiagnosticReport): Promise<string> {
  const picker = new FilePickerBridge(context);
  const uri = await picker.saveFile(report.fileName);
  if (uri.length === 0) {
    return '';
  }
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
  try {
    fileIo.writeSync(file.fd, report.text);
  } finally {
    fileIo.closeSync(file);
  }
  return report.fileName;
}
