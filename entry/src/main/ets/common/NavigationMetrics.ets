/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */

/**
 * Height of the HdsNavigation large title with a main title and a subtitle, in vp.
 *
 * The official dynamic-hide sample puts a Blank of this height at the top of the scrollable
 * content instead of using `enableComponentSafeArea`. That is the difference that matters here:
 * the component safe area is a fixed padding outside the scroll, so when the large title hides it
 * stays behind as an empty quarter-screen block. A blank inside the scroll is carried away with
 * the first swipe, exactly like the title.
 *
 * 138 is the value in the HdsNavigation documentation (112 without a subtitle; every page in this
 * app has the server label as a subtitle).
 */
export const TITLE_BAR_HEIGHT_FULL = 138;

/** Width of one labelled swipe action button, in vp. */
export const SWIPE_ACTION_WIDTH = 76;
