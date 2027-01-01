import {
  FLUID_VELVET_PRESETS,
  FluidVelvetPreset,
  getZhTriggerModeLabel,
  HapticsManager,
  PlayerStore,
  ZhTriggerMode
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';

const ALL_ZH_MODES: ZhTriggerMode[] = [
  ZhTriggerMode.UNIT,
  ZhTriggerMode.PHRASE,
  ZhTriggerMode.CHAR
];

/**
 * 舞台物理与光学调参面板（并入设置页「歌词与显示」二级菜单，实时驱动 120Hz NDK GPU 与歌词物理引擎）。
 */
@ComponentV2
export struct TuningPanelContent {
  @Param @Require store: PlayerStore;

  @Builder
  sliderItem(
    title: string,
    valueText: string,
    value: number,
    min: number,
    max: number,
    step: number,
    onChange: (val: number) => void
  ) {
    Column({ space: 4 }) {
      Row() {
        Text(title)
          .fontSize(14)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
        Blank()
        Text(valueText)
          .fontSize(13)
          .fontColor(LumiaTokens.ACCENT)
          .fontFeature('"tnum" 1')
      }
      .width('100%')

      Slider({ value, min, max, step, style: SliderStyle.OutSet })
        .selectedColor(LumiaTokens.ACCENT)
        .trackColor(LumiaTokens.CHIP_BG)
        .onChange((val: number) => {
          onChange(val);
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }

  build() {
    Column({ space: 14 }) {
      // 流体丝绒预设
      Column({ space: 8 }) {
        Text('背景流光预设')
          .fontSize(13)
          .fontWeight(600)
          .fontColor(LumiaTokens.TEXT_SECONDARY)
          .width('100%')

        Row({ space: 8 }) {
          ForEach(
            FLUID_VELVET_PRESETS,
            (preset: FluidVelvetPreset) => {
              Button({ type: ButtonType.Capsule }) {
                Text(preset.label)
                  .fontSize(13)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                  .padding({ left: 12, right: 12, top: 7, bottom: 7 })
              }
              .backgroundColor(LumiaTokens.CARD_BG)
              .onClick(() => {
                HapticsManager.selection();
                this.store.updateEngineConfig((cfg) => {
                  cfg.scrimStrength = preset.scrimStrength;
                  cfg.bgSaturation = preset.bgSaturation;
                  cfg.bgDepthContrast = preset.bgDepthContrast;
                });
              })
            },
            (preset: FluidVelvetPreset) => preset.id
          )
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      // 流体背景光学
      Column() {
        this.sliderItem(
          '暗幕护眼遮罩',
          `${Math.round(this.store.engineConfig.scrimStrength * 100)}%`,
          this.store.engineConfig.scrimStrength,
          0.0, 0.80, 0.02,
          (v: number) => { this.store.updateEngineConfig((c) => { c.scrimStrength = v; }); }
        )
        this.sliderItem(
          '流光饱和度',
          `${this.store.engineConfig.bgSaturation.toFixed(2)}×`,
          this.store.engineConfig.bgSaturation,
          0.30, 1.60, 0.05,
          (v: number) => { this.store.updateEngineConfig((c) => { c.bgSaturation = v; }); }
        )
        this.sliderItem(
          '深度对比度',
          `${this.store.engineConfig.bgDepthContrast.toFixed(2)}×`,
          this.store.engineConfig.bgDepthContrast,
          0.60, 1.50, 0.02,
          (v: number) => { this.store.updateEngineConfig((c) => { c.bgDepthContrast = v; }); }
        )
      }
      .width('calc(100% - 32vp)')
      .margin({ left: 16, right: 16 })
      .borderRadius(LumiaTokens.RADIUS_CARD)
      .backgroundColor(LumiaTokens.CARD_BG)

      // 长音触发与发光
      Column() {
        Row({ space: 8 }) {
          Text('中文长音模式')
            .fontSize(14)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
            .layoutWeight(1)
          ForEach(
            ALL_ZH_MODES,
            (mode: ZhTriggerMode) => {
              Button({ type: ButtonType.Capsule }) {
                Text(getZhTriggerModeLabel(mode))
                  .fontSize(12)
                  .fontColor(this.store.engineConfig.zhTriggerMode === mode ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              }
              .backgroundColor(
                this.store.engineConfig.zhTriggerMode === mode ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG
              )
              .onClick(() => {
                HapticsManager.selection();
                this.store.updateEngineConfig((c) => { c.zhTriggerMode = mode; });
              })
            },
            (mode: ZhTriggerMode) => mode
          )
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 8 })

        this.sliderItem(
          '长音膨胀倍率',
          `${this.store.engineConfig.longNoteScale.toFixed(2)}×`,
          this.store.engineConfig.longNoteScale,
          1.00, 1.24, 0.01,
          (v: number) => { this.store.updateEngineConfig((c) => { c.longNoteScale = v; }); }
        )
        this.sliderItem(
          '轮廓外光强度',
          `${Math.round(this.store.engineConfig.bloomIntensity * 100)}%`,
          this.store.engineConfig.bloomIntensity,
          0.0, 1.0, 0.05,
          (v: number) => { this.store.updateEngineConfig((c) => { c.bloomIntensity = v; }); }
        )
        this.sliderItem(
          '级联波浪延迟',
          `${Math.round(this.store.engineConfig.lineCascadeDelayMs)} ms`,
          this.store.engineConfig.lineCascadeDelayMs,
          0, 120, 5,
          (v: number) => { this.store.updateEngineConfig((c) => { c.lineCascadeDelayMs = v; }); }
        )
        this.sliderItem(
          '景深散焦上限',
          `${this.store.engineConfig.maxDofBlurPx.toFixed(1)} pt`,
          this.store.engineConfig.maxDofBlurPx,
          0.0, 8.0, 0.5,
          (v: number) => { this.store.updateEngineConfig((c) => { c.maxDofBlurPx = v; }); }
        )
      }
      .width('calc(100% - 32vp)')
      .margin({ left: 16, right: 16 })
      .borderRadius(LumiaTokens.RADIUS_CARD)
      .backgroundColor(LumiaTokens.CARD_BG)

      Button({ type: ButtonType.Capsule }) {
        Text('恢复默认参数')
          .fontSize(14)
          .fontWeight(600)
          .fontColor(LumiaTokens.ACCENT)
      }
      .width('calc(100% - 32vp)')
      .height(42)
      .margin({ left: 16, right: 16, bottom: 24 })
      .backgroundColor(LumiaTokens.CHIP_BG)
      .onClick(() => {
        HapticsManager.tap();
        this.store.resetEngineConfig();
      })
    }
    .width('100%')
  }
}
