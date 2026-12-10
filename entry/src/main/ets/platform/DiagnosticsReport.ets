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
  getApiServer, getBridgeVersion, getCoreBuildDate, getCoreVersion, getMyId, getOption
} from './RustDeskBridge';
import { recordedLines } from '../common/Diagnostics';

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
