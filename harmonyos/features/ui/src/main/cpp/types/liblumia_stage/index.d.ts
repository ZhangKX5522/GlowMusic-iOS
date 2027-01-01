export const updateStageConfig: (
  id: string,
  scrim: number,
  saturation: number,
  contrast: number,
  lyricsMode: number
) => void;

export const updateStagePalette: (id: string, rgb12: number[]) => void;

export const updateStageArtwork: (
  id: string,
  width: number,
  height: number,
  rgba: ArrayBuffer,
  immediate: boolean
) => void;

export const setStageFrameRate: (
  id: string,
  minFps: number,
  maxFps: number,
  expectedFps: number
) => void;

export const setStageAudioLevels: (
  id: string,
  bass: number,
  mid: number,
  hi: number
) => void;

export const isNativeStageReady: (id: string) => boolean;
