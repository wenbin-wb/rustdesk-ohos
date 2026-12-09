/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppStorageV2 } from '@kit.ArkUI';

/**
 * Which devices the account's server says are up.
 *
 * A shared store rather than state on one page. The answer arrives as one event on the core's queue,
 * and whichever page happens to receive it is not necessarily the page on screen -- measured: the
 * changing page applied the answer (its log said six online) while the page in front kept its grey
 * dots, because it was a different instance and its own state was never written. One object both
 * pages read has no such split: whoever hears the answer writes it here, and every page showing a
 * device row re-renders from it.
 *
 * `online` is replaced wholesale, never mutated: a `@Trace` field observes assignment, not the keys
 * of an object it points at.
 */
@ObservedV2
export class Presence {
  /** Bumped on every answer, so a row can key itself to the presence it was built with. */
  @Trace revision: number = 0;
  /** Device id to whether the server says it is online. Ids are bare, digits only. */
  @Trace online: Record<string, boolean> = {};

  /**
   * Apply one answer.
   *
   * Merged with what is already known rather than rebuilt: the answer names only the ids that were
   * asked about, and two pages ask about different sets -- rebuilding would wipe the other page's
   * dots on every turn.
   */
  public apply(onlines: string[], offlines: string[]): void {
    const next: Record<string, boolean> = {};
    for (const id of Object.keys(this.online)) {
      next[id] = this.online[id];
    }
    let changed = false;
    for (const id of onlines) {
      if (next[id] !== true) {
        next[id] = true;
        changed = true;
      }
    }
    for (const id of offlines) {
      if (next[id] !== false) {
        next[id] = false;
        changed = true;
      }
    }
    if (!changed) {
      return;
    }
    // Assignment, then the revision: the rows read the map and key off the revision.
    this.online = next;
    this.revision = this.revision + 1;
  }

  /** Whether the server says this device is up. Unknown counts as offline. */
  public isOnline(id: string): boolean {
    return this.online[id] === true;
  }
}

/** The key both sides connect through. One string, so they cannot drift apart. */
const PRESENCE_KEY: string = 'presence';

/**
 * The one shared instance.
 *
 * UI thread only, like every `AppStorageV2` store; the event queue is drained on it.
 */
export function presence(): Presence {
  const store = AppStorageV2.connect(Presence, PRESENCE_KEY, () => new Presence());
  return store!;
}
