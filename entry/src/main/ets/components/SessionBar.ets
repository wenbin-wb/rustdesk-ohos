/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import {
  ColorMetrics, DividerModifier, LengthMetrics, SymbolGlyphModifier,
  ToolBarV2, ToolBarV2Item, ToolBarV2ItemState, ToolBarV2ItemText, ToolBarV2Modifier,
  ToolBarV2SymbolGlyph
} from '@kit.ArkUI';

/**
 * The session's own tool bar: five labelled entries along the bottom.
 *
 * This is the platform's ToolBar (`ToolBarV2`), not an action bar. The difference is the label: an
 * action bar is a row of unlabelled circles, and a remote session has more actions than five
 * recognisable glyphs can carry -- "操作" and "互动" have no pictogram, and the previous
 * arrangement made the user open a list called "更多" to find out what anything was. A toolbar names
 * each entry, which is how the reference client lays its session chrome out and why this is the
 * shape the user asked for.
 *
 * Five is the component's own limit before it folds the rest into a "more" item, and these are the
 * five: 操作 (one-shot commands), 键鼠 (input mode), 互动 (files, clipboard, control direction),
 * 屏幕 (fit, resolution, quality) and 键盘 (toggles the on-screen keyboard directly -- it is the
 * most used control in a remote session and does not belong behind a panel).
 *
 * `activatedIndex` lights the entry whose panel is open, and the keyboard entry while the keyboard
 * is up, so the bar always says where you are.
 */
@ComponentV2
export struct SessionBar {
  /** Index of the lit entry, or -1. */
  @Param activatedIndex: number = -1;
  /** Which entry was pressed: 'ops' | 'input' | 'interact' | 'screen' | 'keyboard'. */
  @Event onItem: (key: string) => void = () => {};

  private items: ToolBarV2Item[] = [];
  // Transparent: the page paints one rounded surface behind the whole bar, so the toolbar's own
  // background would be a second surface under it. 56vp is the component's default height.
  private toolBarModifier: ToolBarV2Modifier =
    new ToolBarV2Modifier()
      .height(LengthMetrics.vp(56))
      .backgroundColor(ColorMetrics.resourceColor(Color.Transparent))
      .stateEffect(true);
  private dividerModifier: DividerModifier = new DividerModifier().height(0);

  aboutToAppear(): void {
    this.addItem('ops', $r('app.string.session_actions'), $r('sys.symbol.square_grid_2x2'));
    this.addItem('input', $r('app.string.session_bar_input'), $r('sys.symbol.mouse'));
    this.addItem('interact', $r('app.string.session_bar_interact'), $r('sys.symbol.link'));
    this.addItem('screen', $r('app.string.session_bar_screen'), $r('sys.symbol.display'));
    this.addItem('keyboard', $r('app.string.session_keyboard_show'), $r('sys.symbol.keyboard'));
    this.applyActivation();
  }

  /**
   * Light the entry whose panel is open.
   *
   * `activatedIndex` alone does not do it: the component draws an item in its activated colours only
   * when that item's own `state` is `ACTIVATE`. Measured on device: passing `activatedIndex: 4`
   * changed nothing on screen until the item's state was set as well -- which is this method.
   *
   * The items are `@ObservedV2` with `@Trace` fields, so assigning `state` re-renders the bar. A
   * disabled item keeps its state: these five are never disabled today, but overwriting one would
   * quietly make it tappable again if one ever is.
   */
  private applyActivation(): void {
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].state === ToolBarV2ItemState.DISABLE) {
        continue;
      }
      this.items[i].state = i === this.activatedIndex
        ? ToolBarV2ItemState.ACTIVATE
        : ToolBarV2ItemState.ENABLE;
    }
  }

  @Monitor('activatedIndex')
  onActivatedChanged(monitor: IMonitor): void {
    this.applyActivation();
  }

  private addItem(key: string, label: ResourceStr, icon: Resource): void {
    this.items.push(new ToolBarV2Item({
      content: new ToolBarV2ItemText({
        text: label,
        color: ColorMetrics.resourceColor($r('app.color.text_body')),
        activatedColor: ColorMetrics.resourceColor($r('app.color.brand'))
      }),
      icon: new ToolBarV2SymbolGlyph({
        normal: new SymbolGlyphModifier(icon).fontColor([$r('app.color.text_title')]),
        activated: new SymbolGlyphModifier(icon).fontColor([$r('app.color.brand')])
      }),
      action: () => {
        this.onItem(key);
      },
      state: ToolBarV2ItemState.ENABLE
    }));
  }

  build() {
    ToolBarV2({
      toolBarList: this.items,
      activatedIndex: this.activatedIndex,
      toolBarModifier: this.toolBarModifier,
      dividerModifier: this.dividerModifier
    })
  }
}
