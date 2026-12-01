/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { hdsEffect } from '@kit.UIDesignKit';

/**
 * The platform's point-light material, for the controls that sit over the picture.
 *
 * The session's toolbar floats above a desktop that is changing constantly, so it needs to read as
 * something laid on top of it rather than as part of it. That is what the immersive material is
 * for, and it is a system effect rather than anything drawn here: the app opts into it in
 * module.json5 (`ohos.arkui.UIMaterial.state`), and every effect below is inert without that
 * switch.
 *
 * The shapes are the ones a sibling HarmonyOS client arrived at, which is why the numbers look
 * arbitrary: they were tuned against the same system on the same kind of screen.
 */
export class SessionEffects {
  /**
   * The feathered edge of a floating surface.
   *
   * Worn by the panel itself. Without it the material has a hard edge and reads as a rectangle
   * painted on the picture rather than a surface above it.
   */
  public static panelEdge(): VisualEffect {
    return new hdsEffect.HdsEffectBuilder()
      .pointLight({
        illuminatedType: hdsEffect.PointLightIlluminatedType.DEFAULT_FEATHERING_BORDER,
      })
      .buildEffect();
  }

  /**
   * The light under a control, brighter while it is being pressed.
   *
   * The system's own press feedback on a material surface. A control drawn with this lights up
   * under the finger, which is the platform's answer to a ripple and the one a user of this system
   * expects.
   */
  public static control(active: boolean, color: ResourceColor, peak: number = 0.62): VisualEffect {
    return new hdsEffect.HdsEffectBuilder()
      .pointLight({
        illuminatedType: hdsEffect.PointLightIlluminatedType.CONTENT,
        options: {
          color: color,
          intensity: active ? peak : 0,
          height: active ? 84 : 40,
          bloom: active ? Math.min(0.32, peak * 0.46) : 0,
        },
      })
      .buildEffect();
  }
}
