/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { messageOf } from './errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskUuid';

/**
 * A version-4 UUID, in the canonical form the core's `SessionID` parses.
 *
 * The core identifies a session by `uuid::Uuid`, and ArkTS has neither that type nor
 * `crypto.randomUUID`. The desktop client generates the id in Dart and hands it over; this is the
 * same shape, generated here.
 *
 * The random source matters more than it looks. `Math.random` was used first -- it is a PRNG with
 * a 32-bit state, so two ids collide eventually and, more to the point, two sessions created in the
 * same millisecond from a freshly-seeded generator produce correlated values. A session id is only
 * a local key and never reaches the peer, so this is not a security boundary; it is correctness,
 * and the platform's own random costs nothing here.
 */
export function newUuid(): string {
  const bytes = new Uint8Array(16);
  let filled = false;
  try {
    const random = cryptoFramework.createRandom();
    const blob = random.generateRandomSync(16);
    const data = blob.data;
    for (let i = 0; i < 16; i++) {
      bytes[i] = data[i];
    }
    filled = true;
  } catch (e) {
    // A device without the crypto framework still has to be able to start a session.
    hilog.warn(DOMAIN, TAG, 'secure random unavailable, falling back: %{public}s', messageOf(e));
  }
  if (!filled) {
    for (let i = 0; i < 16; i++) {
      bytes[i] = Math.floor(Math.random() * 256);
    }
  }
  // Version 4 and variant 1, as the UUID specification requires: the two nibbles that say what
  // kind of id this is.
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex: string[] = [];
  for (let i = 0; i < 16; i++) {
    hex.push((bytes[i] < 16 ? '0' : '') + bytes[i].toString(16));
  }
  const h = hex.join('');
  return `${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}` +
    `-${h.substring(16, 20)}-${h.substring(20)}`;
}
