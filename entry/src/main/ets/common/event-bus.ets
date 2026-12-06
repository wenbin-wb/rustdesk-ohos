/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */

import { pollUiEvents, pushEventOwner, popEventOwner } from '../platform/RustDeskBridge';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { messageOf } from './errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskEventBus';

/** How often the core's queue is drained. */
const POLL_MS = 100;

/**
 * A consumer of core events.
 *
 * `id` names the consumer in logs and in the queue hand-off; `onEvent` is called once per event and
 * returns true when it took the event, which stops the fan-out. Returning false passes it on.
 */
export interface EventSubscriber {
  id: string;
  onEvent: (event: string) => boolean;
  /** Whether this subscriber drives the queue itself; see subscribe. */
  pollOwn: boolean;
}

/**
 * One reader of the core's event queue.
 *
 * Every screen used to drain the queue itself -- the address book, the recent list, the file page
 * and the session page, each with its own interval and its own JSON parsing -- and they took turns
 * with a stack of owners so that only the one in front read.
 * That works until two of them are alive at once, at which point they take events from each other:
 * the session lost status updates, the address book lost presence answers, and which one happened
 * depended on timing.
 *
 * This is the one reader. The queue is drained once per tick, on behalf of whoever is in front, and
 * each event is offered to the subscribers in the order they registered. A subscriber that has no
 * interest returns false and the event moves on, so a page no longer has to know what the others
 * care about.
 *
 * The owner is not the subscriber list: it is whichever subscriber a tick is being run for, which
 * is the name the core is told through `pushEventOwner`. A subscriber with its own cadence -- the
 * session reads pointer positions every 20ms -- says so at registration and calls `drainAs` itself.
 */
export class EventBus {
  private static instance: EventBus | null = null;

  /** The subscribers, in the order they registered. */
  private subscribers: EventSubscriber[] = [];
  /** The running poll, or -1 when nothing is subscribed. */
  private timerId: number = -1;
  /** The owner this bus pushed, so a tick does not push one per subscriber. */
  private pushedOwner: string = '';

  private constructor() {}

  public static getInstance(): EventBus {
    if (!EventBus.instance) {
      EventBus.instance = new EventBus();
    }
    return EventBus.instance;
  }

  /**
   * Start receiving events as `id`.
   *
   * Registering is what starts the poll, and unregistering the last subscriber stops it: a timer
   * with nothing to deliver to is the background work this exists to avoid.
   *
   * `id` is also the name the queue is owned under, so a page that registers with its own name is
   * the one the queue is drained for. Two pages registering the same name is a mistake the log
   * will show.
   */
  /**
   * Start receiving events as `id`.
   *
   * `pollOwn` is for a subscriber with its own cadence. The session page drains every 20ms -- a
   * pointer that moves five times a second reads as stuck -- so it drives the queue itself with
   * {@link drainAs} and must not also have the 100ms timer doing it: two readers of one queue is
   * what this bus exists to end.
   *
   * `id` is what the queue is claimed under, and what a fault is reported against.
   */
  public subscribe(id: string, onEvent: (event: string) => boolean, pollOwn: boolean = false): void {
    for (const s of this.subscribers) {
      if (s.id === id) {
        // Replacing rather than adding a second one: a rebuild re-subscribes with the same name,
        // and two copies would deliver every event twice.
        s.onEvent = onEvent;
        s.pollOwn = pollOwn;
        this.reschedule();
        return;
      }
    }
    this.subscribers.push({ id: id, onEvent: onEvent, pollOwn: pollOwn });
    this.reschedule();
  }

  /** Stop receiving events as `id`. */
  public unsubscribe(id: string): void {
    this.subscribers = this.subscribers.filter((s: EventSubscriber): boolean => s.id !== id);
    this.reschedule();
    if (this.subscribers.length === 0) {
      this.stop();
    }
  }

  /**
   * Drain the queue once, as the given owner.
   *
   * Public so a page that has its own cadence (the session polls every 20ms for pointer data) can
   * drive a tick without waiting for the timer. The timer calls this on its own either way.
   *
   * `owner` only feeds the claim the bus records (see claimQueue), which already returns early when
   * the owner has not changed -- so this costs nothing per tick in the steady state.
   */
  public drainAs(owner: string): void {
    if (this.subscribers.length === 0) {
      return;
    }
    this.claimQueue(owner);
    let events: string[] = [];
    try {
      events = pollUiEvents();
    } catch (e) {
      // The queue is a bridge call; a failure here is a core that is not up yet, not a fault in
      // any subscriber. Skipping the tick loses nothing -- the events stay queued.
      hilog.debug(DOMAIN, TAG, 'queue unavailable: %{public}s', messageOf(e));
      return;
    }
    for (const event of events) {
      this.deliver(event);
    }
  }

  /**
   * Offer one event to the subscribers, most recently registered first.
   *
   * The order is front-to-back, not registration order: the page that registered last is the one
   * that was opened last, which is the one on screen. A file page opened over a session has to see
   * `file_dir` before the session does -- the session takes every event on this queue, so a
   * first-registered-first pass would hand it the file page's listings and drop them.
   *
   * A subscriber that throws is skipped rather than allowed to abandon the rest of the batch: one
   * page's parsing bug used to cost every other page its events for that tick.
   */
  private deliver(event: string): void {
    for (let i = this.subscribers.length - 1; i >= 0; i--) {
      const s = this.subscribers[i];
      try {
        if (s.onEvent(event)) {
          return;
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'subscriber %{public}s threw on an event: %{public}s',
          s.id, messageOf(e));
      }
    }
  }

  /** Make `owner` the page the queue is drained for, if it is not already. */
  private claimQueue(owner: string): void {
    if (this.pushedOwner === owner) {
      return;
    }
    if (this.pushedOwner.length > 0) {
      try {
        popEventOwner(this.pushedOwner);
      } catch (e) {
        hilog.debug(DOMAIN, TAG, 'could not release %{public}s: %{public}s',
          this.pushedOwner, messageOf(e));
      }
    }
    try {
      pushEventOwner(owner);
      this.pushedOwner = owner;
    } catch (e) {
      this.pushedOwner = '';
      hilog.debug(DOMAIN, TAG, 'could not claim the queue for %{public}s: %{public}s',
        owner, messageOf(e));
    }
  }

  /**
   * Run the timer only when at least one subscriber wants it.
   *
   * A page that drives the queue itself (the session) must not also have this timer reading it:
   * the two would interleave, and whichever ran first would take the other's events.
   */
  private reschedule(): void {
    const wanted = this.subscribers.some((s: EventSubscriber): boolean => !s.pollOwn);
    if (wanted && this.timerId === -1) {
      this.start();
    } else if (!wanted && this.timerId !== -1) {
      this.stop();
    }
  }

  private start(): void {
    if (this.timerId !== -1) {
      return;
    }
    this.timerId = setInterval(() => {
      // The page in front: the most recently registered one that does not drive its own cadence.
      // A self-polling subscriber (the session) is skipped here -- it drains on its own timer, and
      // naming it as the owner of this one would make the core attribute both ticks to it.
      for (let i = this.subscribers.length - 1; i >= 0; i--) {
        const s = this.subscribers[i];
        if (!s.pollOwn) {
          this.drainAs(s.id);
          return;
        }
      }
    }, POLL_MS);
  }

  private stop(): void {
    if (this.timerId !== -1) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    if (this.pushedOwner.length > 0) {
      try {
        popEventOwner(this.pushedOwner);
      } catch (e) {
        hilog.debug(DOMAIN, TAG, 'could not release the queue: %{public}s', messageOf(e));
      }
      this.pushedOwner = '';
    }
  }
}

/** Whether an event is one of the named ones, without parsing it twice. */
export function eventNameOf(event: string): string {
  if (event.length === 0 || event.charAt(0) !== '{') {
    return '';
  }
  try {
    const parsed = JSON.parse(event) as Record<string, Object>;
    const name = parsed['name'];
    return typeof name === 'string' ? name : '';
  } catch (e) {
    // Not one of the structured events: the status ones are plain strings.
    return '';
  }
}
