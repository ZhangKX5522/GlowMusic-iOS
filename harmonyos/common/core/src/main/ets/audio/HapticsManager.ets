import { vibrator } from '@kit.SensorServiceKit';

export enum HapticFeedbackMode {
  OFF = 'off',
  LIGHT = 'light',
  MEDIUM = 'medium',
  CRISP = 'crisp'
}

export const ALL_HAPTIC_MODES: HapticFeedbackMode[] = [
  HapticFeedbackMode.OFF,
  HapticFeedbackMode.LIGHT,
  HapticFeedbackMode.MEDIUM,
  HapticFeedbackMode.CRISP
];

export function getHapticModeLabel(mode: HapticFeedbackMode): string {
  switch (mode) {
    case HapticFeedbackMode.OFF:
      return '关闭';
    case HapticFeedbackMode.LIGHT:
      return '轻柔';
    case HapticFeedbackMode.MEDIUM:
      return '标准';
    case HapticFeedbackMode.CRISP:
      return '清脆';
  }
}

/**
 * 基于 `@kit.SensorServiceKit` `vibrator` 的原生触感反馈管理器（对标 iOS `HapticsManager`）。
 */
export class HapticsManager {
  private static modeValue: HapticFeedbackMode = HapticFeedbackMode.MEDIUM;

  static get mode(): HapticFeedbackMode {
    return HapticsManager.modeValue;
  }

  static setMode(mode: HapticFeedbackMode): void {
    HapticsManager.modeValue = mode;
  }

  static selection(): void {
    if (HapticsManager.modeValue === HapticFeedbackMode.OFF) {
      return;
    }
    HapticsManager.triggerPreset('haptic.effect.soft', 40);
  }

  static tap(): void {
    if (HapticsManager.modeValue === HapticFeedbackMode.OFF) {
      return;
    }
    const effectId = HapticsManager.modeValue === HapticFeedbackMode.CRISP
      ? 'haptic.effect.sharp'
      : 'haptic.effect.soft';
    const intensity = HapticsManager.modeValue === HapticFeedbackMode.LIGHT ? 45 : 70;
    HapticsManager.triggerPreset(effectId, intensity);
  }

  static impact(): void {
    if (HapticsManager.modeValue === HapticFeedbackMode.OFF) {
      return;
    }
    const effectId = HapticsManager.modeValue === HapticFeedbackMode.LIGHT
      ? 'haptic.effect.soft'
      : 'haptic.effect.hard';
    HapticsManager.triggerPreset(effectId, 85);
  }

  static success(): void {
    if (HapticsManager.modeValue === HapticFeedbackMode.OFF) {
      return;
    }
    HapticsManager.triggerPreset('haptic.effect.sharp', 75);
  }

  private static triggerPreset(effectId: string, intensity: number): void {
    try {
      const effect: vibrator.VibratePreset = {
        type: 'preset',
        effectId,
        count: 1,
        intensity
      };
      const attr: vibrator.VibrateAttribute = {
        id: 0,
        usage: 'touch'
      };
      vibrator.startVibration(effect, attr, () => {
        // Ignore non-fatal vibration failure on devices without haptic actuator
      });
    } catch {
      // Ignore on unsupported devices or unit test runtime
    }
  }
}
