/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * Layout breakpoints, following the HarmonyOS one-many (一多) adaptive conventions.
 *
 * Layout is driven by the window width rather than by device category, so the same page
 * serves phone, an unfolded foldable, a tablet and a 2in1 without per-device branches.
 * ArkUI's own `GridRow`/`GridCol` use these same thresholds, so a manual breakpoint read
 * here stays consistent with any Grid-based layout in the same page.
 *
 *   sm  width < 600vp    phone portrait        single column, bottom tab bar
 *   md  600 <= w < 840   phone landscape,      two columns: side rail + content
 *                        unfolded foldable
 *   lg  840 <= w < 1440  tablet                side rail + content, roomier spacing
 *   xl  width >= 1440    2in1 / desktop        as lg, with a wider content column
 *
 * `mediaquery` reports the current width and emits on every change, which is what makes a
 * fold/unfold reflow instead of requiring a rebuild. It is reached through
 * `UIContext.getMediaQuery()`: the module-level `mediaquery.matchMediaSync` was deprecated
 * in API 18 in favour of that path.
 */

import mediaquery from '@ohos.mediaquery';
import { UIContext } from '@kit.ArkUI';

export enum Breakpoint {
  Sm = 'sm',
  Md = 'md',
  Lg = 'lg',
  Xl = 'xl'
}

/** Ordered low to high, so comparisons read as "at least this wide". */
const ORDER: Breakpoint[] = [Breakpoint.Sm, Breakpoint.Md, Breakpoint.Lg, Breakpoint.Xl];

/** True when `current` is `target` or wider. */
export function atLeast(current: Breakpoint, target: Breakpoint): boolean {
  return ORDER.indexOf(current) >= ORDER.indexOf(target);
}

/**
 * True when the tab bar should sit at the side rather than the bottom.
 *
 * md is the threshold because that is where a two-column layout first fits comfortably;
 * below it a side rail would eat too much of a narrow window.
 */
export function usesSideNavigation(current: Breakpoint): boolean {
  return atLeast(current, Breakpoint.Md);
}

/**
 * Horizontal page padding, in vp, for the current breakpoint.
 *
 * Never below 16. A page's white space is what separates its content from the edge of the device,
 * and at 12 a phone's content ran closer to the glass than the system's own pages do. The wider
 * bands add room rather than taking it away, so the floor is set by the narrowest one.
 */
export function pagePadding(current: Breakpoint): number {
  switch (current) {
    case Breakpoint.Sm:
      return 16;
    case Breakpoint.Md:
      return 16;
    case Breakpoint.Lg:
      return 24;
    default:
      return 32;
  }
}

/**
 * Width of the side rail, in vp.
 *
 * The rail carries an icon and a label, so its width is set by the label rather than by the icon:
 * the tab titles are two Chinese characters, and a rail sized for a 24vp glyph alone leaves them
 * touching the edges (measured on a tablet: the three labels sat inside a strip narrower than the
 * text they were waiting for). md is the narrowest window that gets a rail, so it gets the tightest
 * value and the wider bands grow with the window.
 */
export function sideRailWidth(current: Breakpoint): number {
  switch (current) {
    case Breakpoint.Sm:
      return 96;
    case Breakpoint.Md:
      return 96;
    case Breakpoint.Lg:
      return 112;
    default:
      return 128;
  }
}

/**
 * Maximum content width, in vp, or 0 for "no cap".
 *
 * The cap exists so a single column of text does not stretch across a 2in1 display. On a phone and
 * on a tablet's two-column layout the column is already narrower than the cap, and applying it there
 * only left a wide empty band beside the content -- which reads as a card that failed to fill its
 * row rather than as a deliberate measure.
 */
export function maxContentWidth(current: Breakpoint): number {
  switch (current) {
    case Breakpoint.Sm:
    case Breakpoint.Md:
    case Breakpoint.Lg:
      return 0;
    default:
      return 1200;
  }
}


/**
 * Track the current breakpoint and re-emit on every window size change.
 *
 * `onChange` is called immediately with the current value, so a subscriber does not have
 * to seed its own state. Returns a disposer; call it from `aboutToDisappear`, otherwise
 * the listeners outlive the page and keep it referenced after it is gone.
 */
export function observeBreakpoint(uiContext: UIContext,
                                  onChange: (bp: Breakpoint) => void): () => void {
  const listeners: Array<() => void> = [];
  const mediaQuery = uiContext.getMediaQuery();

  // One listener per breakpoint rather than a single width listener: mediaquery matches
  // against a predicate, and taking the widest match avoids re-deriving the band from a
  // raw width at each call site.
  const register = (bp: Breakpoint, condition: string): void => {
    const listener = mediaQuery.matchMediaSync(condition);
    const cb = (result: mediaquery.MediaQueryResult): void => {
      if (result.matches) {
        onChange(bp);
      }
    };
    listener.on('change', cb);
    listeners.push(() => listener.off('change', cb));
    if (listener.matches) {
      onChange(bp);
    }
  };

  register(Breakpoint.Sm, '(width<600vp)');
  register(Breakpoint.Md, '(600vp<=width<840vp)');
  register(Breakpoint.Lg, '(840vp<=width<1440vp)');
  register(Breakpoint.Xl, '(width>=1440vp)');

  return () => {
    listeners.forEach((off) => off());
  };
}
