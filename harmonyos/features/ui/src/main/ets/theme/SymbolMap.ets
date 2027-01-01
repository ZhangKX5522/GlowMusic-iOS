import { AppTab, RepeatMode, UserPlaylistKind } from 'lumia_core';

/**
 * 100% 经过 HarmonyOS API 26 SDK `sysResource.js` 核验的系统符号映射表。
 */
export class LumiaSymbols {
  static readonly TAB_LIBRARY: Resource = $r('sys.symbol.music_house_fill');
  static readonly TAB_PLAYLISTS: Resource = $r('sys.symbol.music_note_list');
  static readonly TAB_DISCOVER: Resource = $r('sys.symbol.discover_fill');
  static readonly TAB_SEARCH: Resource = $r('sys.symbol.magnifyingglass');

  static readonly SETTINGS: Resource = $r('sys.symbol.gearshape');
  static readonly PLAY_FILL: Resource = $r('sys.symbol.play_fill');
  static readonly PAUSE_FILL: Resource = $r('sys.symbol.pause_fill');
  static readonly FORWARD_END: Resource = $r('sys.symbol.forward_end_fill');
  static readonly BACKWARD_END: Resource = $r('sys.symbol.backward_end_fill');
  static readonly GOBACKWARD_15: Resource = $r('sys.symbol.gobackward_15');
  static readonly GOFORWARD_30: Resource = $r('sys.symbol.goforward_30');
  static readonly SHUFFLE: Resource = $r('sys.symbol.shuffle');
  static readonly REPEAT: Resource = $r('sys.symbol.repeat');
  static readonly REPEAT_ONE: Resource = $r('sys.symbol.repeat_1');

  static readonly STAR: Resource = $r('sys.symbol.star');
  static readonly STAR_FILL: Resource = $r('sys.symbol.star_fill');
  static readonly HEART: Resource = $r('sys.symbol.heart');
  static readonly HEART_FILL: Resource = $r('sys.symbol.heart_fill');
  static readonly PLUS: Resource = $r('sys.symbol.plus');
  static readonly PLUS_CIRCLE: Resource = $r('sys.symbol.plus_circle');
  static readonly TRASH: Resource = $r('sys.symbol.trash');
  static readonly MORE: Resource = $r('sys.symbol.more');
  static readonly XMARK: Resource = $r('sys.symbol.xmark');
  static readonly XMARK_CIRCLE: Resource = $r('sys.symbol.xmark_circle_fill');
  static readonly CHECKMARK: Resource = $r('sys.symbol.checkmark');
  static readonly CHEVRON_RIGHT: Resource = $r('sys.symbol.chevron_right');
  static readonly CHEVRON_LEFT: Resource = $r('sys.symbol.chevron_left');
  static readonly CHEVRON_DOWN: Resource = $r('sys.symbol.chevron_down');

  static readonly FOLDER_FILL: Resource = $r('sys.symbol.folder_fill');
  static readonly DOWNLOAD_CIRCLE: Resource = $r('sys.symbol.arrow_down_circle');
  static readonly CLOCK_FILL: Resource = $r('sys.symbol.clock_fill');
  static readonly MUSIC_FILL: Resource = $r('sys.symbol.music_fill');
  static readonly WAVEFORM: Resource = $r('sys.symbol.waveform');
  static readonly QUOTE: Resource = $r('sys.symbol.quote');
  static readonly SORT: Resource = $r('sys.symbol.arrow_down_and_line_horizontal_and_arrow_up');
  static readonly SLIDER: Resource = $r('sys.symbol.slider_horizontal_2');
  static readonly SPEAKER_LOW: Resource = $r('sys.symbol.speaker_fill');
  static readonly SPEAKER_HIGH: Resource = $r('sys.symbol.speaker_wave_3_fill');
  static readonly WIFI: Resource = $r('sys.symbol.wifi');
  static readonly EXTERNAL_DRIVE: Resource = $r('sys.symbol.externaldrive_fill');
  static readonly DESKTOP: Resource = $r('sys.symbol.desktop');
  static readonly FLAME_FILL: Resource = $r('sys.symbol.flame_fill');
  static readonly LIST_PLAY: Resource = $r('sys.symbol.list_badge_play');
  static readonly ADD_SONGLIST: Resource = $r('sys.symbol.add_songlist');
  static readonly PENCIL: Resource = $r('sys.symbol.pencil_line');

  static forTab(tab: AppTab): Resource {
    switch (tab) {
      case AppTab.LIBRARY:
        return LumiaSymbols.TAB_LIBRARY;
      case AppTab.PLAYLISTS:
        return LumiaSymbols.TAB_PLAYLISTS;
      case AppTab.HOME:
        return LumiaSymbols.TAB_DISCOVER;
      case AppTab.SEARCH:
        return LumiaSymbols.TAB_SEARCH;
    }
  }

  static forRepeat(mode: RepeatMode): Resource {
    return mode === RepeatMode.ONE ? LumiaSymbols.REPEAT_ONE : LumiaSymbols.REPEAT;
  }

  static forPlaylistKind(kind: UserPlaylistKind): Resource {
    switch (kind) {
      case UserPlaylistKind.PODCAST:
        return LumiaSymbols.WAVEFORM;
      case UserPlaylistKind.LOCAL:
        return LumiaSymbols.FOLDER_FILL;
      case UserPlaylistKind.MIXED:
        return LumiaSymbols.LIST_PLAY;
      default:
        return LumiaSymbols.TAB_PLAYLISTS;
    }
  }
}
