import { describe, expect, it } from '@ohos/hypium';
import {
  AudioSourcePolicy,
  InMemoryJsonStorageAdapter,
  LibraryStore,
  PlayerStore,
  SearchSourceFilter,
  SyncPlatform,
  UserPlaylistKind
} from 'lumia_core';
import { WindowLayoutState } from '../../../main/ets/state/AppShellState';

export default function lumiaPhase7Tests(): void {
  describe('LumiaPhase7Tests', () => {
    it('ios_harmonyos_library_backup_json_roundtrip_interoperability', 0, () => {
      const storageA = new InMemoryJsonStorageAdapter();
      const libA = new LibraryStore('/mem/lumia-a', storageA);

      // Authentic Lumia iOS v4.5.0 backup JSON payload
      const iosBackupJson: string =
        '{"version":1,"source":"lumia-ios","exportedAt":"2027-01-01T00:00:00Z",' +
        '"favorites":[' +
        '{"id":"ne:186016","rawId":"186016","backend":"netease","title":"晴天","artist":"周杰伦","album":"叶惠美",' +
        '"durationSec":269,"artworkUrl":"https://p1.music.126.net/qingtian.jpg","mediaKind":"song",' +
        '"origin":{"provider":"netease","namespace":"netease","songID":"186016"}},' +
        '{"id":"ne-ep:252001","rawId":"252001","backend":"netease","title":"Vol.108 深入理解声学","artist":"声波电台","album":"声波电台",' +
        '"durationSec":2460,"artworkUrl":"https://p1.music.126.net/podcast.jpg","mediaKind":"podcastEpisode",' +
        '"podcastRadioId":"99881","podcastShowName":"声波电台","episodeNumber":108}' +
        '],' +
        '"recent":[' +
        '{"id":"ne:186016","rawId":"186016","backend":"netease","title":"晴天","artist":"周杰伦","album":"叶惠美",' +
        '"durationSec":269,"artworkUrl":"https://p1.music.126.net/qingtian.jpg","mediaKind":"song"}' +
        '],' +
        '"starredKeys":["netease::186016"]}';

      const imported = libA.importBackupJson(iosBackupJson, true);
      expect(imported.ok).assertTrue();
      expect(imported.addedFavorites).assertEqual(2);
      expect(imported.addedRecent).assertEqual(1);
      expect(libA.favorites.length).assertEqual(2);
      expect(libA.favorites[1].isPodcastEpisode).assertTrue();
      expect(libA.favorites[1].podcastRadioId).assertEqual('99881');

      // Export from HarmonyOS and round-trip into clean LibraryStore B
      const exportedFromHarmony = libA.exportBackupJson();
      const libB = new LibraryStore('/mem/lumia-b', new InMemoryJsonStorageAdapter());
      const merged = libB.importBackupJson(exportedFromHarmony, false);
      expect(merged.ok).assertTrue();
      expect(libB.favorites.length).assertEqual(2);
      expect(libB.recent.length).assertEqual(1);
      expect(libB.isFavorite(libB.favorites[0])).assertTrue();
    });

    it('source_policy_enforces_strict_zero_leak_when_toggling_secondary_sources', 0, () => {
      const policy = AudioSourcePolicy.createDefault();
      // Default: NetEase only
      expect(policy.enabledCatalogBackends.length).assertEqual(1);
      expect(policy.enabledCatalogBackends[0]).assertEqual('netease');
      expect(policy.enabledSearchFilters.includes(SearchSourceFilter.BILIBILI)).assertFalse();
      expect(policy.enabledSearchFilters.includes(SearchSourceFilter.QQ)).assertFalse();
      expect(policy.enabledSearchFilters.includes(SearchSourceFilter.KUGOU)).assertFalse();
      expect(policy.enabledSyncPlatforms.length).assertEqual(1);

      // Enable Bilibili -> appears cleanly
      policy.enableBilibili = true;
      expect(policy.enabledCatalogBackends.includes('bilibili')).assertTrue();
      expect(policy.enabledSearchFilters.includes(SearchSourceFilter.BILIBILI)).assertTrue();
      expect(policy.enabledSyncPlatforms.includes(SyncPlatform.BILIBILI)).assertTrue();

      // Disable Bilibili again -> zero residual leakage
      policy.enableBilibili = false;
      expect(policy.enabledCatalogBackends.includes('bilibili')).assertFalse();
      expect(policy.enabledSearchFilters.includes(SearchSourceFilter.BILIBILI)).assertFalse();
      expect(policy.enabledSyncPlatforms.includes(SyncPlatform.BILIBILI)).assertFalse();
    });

    it('player_store_multi_playlist_independent_breakpoints_and_keep_screen_on', 0, () => {
      const storage = new InMemoryJsonStorageAdapter();
      const store = new PlayerStore('/mem/lumia-e2e', undefined, storage);
      const keepStates: boolean[] = [];
      store.setKeepScreenOnHandler((keepOn: boolean) => {
        keepStates.push(keepOn);
      });

      const demos = store.builtInDemoTracks;
      expect(demos.length >= 2).assertTrue();

      const plA = store.playlists.createPlaylist('列表 A', '', UserPlaylistKind.MUSIC, demos);
      const plB = store.playlists.createPlaylist('列表 B', '', UserPlaylistKind.MUSIC, demos);

      // Play list A, seek to 12.5s, pause
      store.playTrackInPlaylist(plA.id, 0, false, false);
      store.seek(12.5);
      store.togglePlayPause(false);
      expect(store.isPlaying).assertFalse();

      // Switch to list B, play track 1, seek to 21.0s
      store.playTrackInPlaylist(plB.id, 1, false, false);
      store.seek(21.0);

      // Restore list A preserving saved paused state -> stays at 12.5s paused, list B still keeps 21.0s!
      store.restorePlaylist(plA.id, undefined, false);
      expect(store.playlists.activePlaylistId).assertEqual(plA.id);
      expect(store.isPlaying).assertFalse();
      expect(Math.abs(store.currentTimeSec - 12.5) < 0.5).assertTrue();

      const savedB = store.playlists.playlist(plB.id);
      expect(savedB !== undefined).assertTrue();
      expect(Math.abs(savedB!.playbackState.positionSec - 21.0) < 0.5).assertTrue();

      // Wi-Fi transfer open activates keepScreenOn; closing releases it
      store.setWiFiTransferOpen(true);
      expect(keepStates[keepStates.length - 1]).assertTrue();
      store.setWiFiTransferOpen(false);
      expect(keepStates[keepStates.length - 1]).assertFalse();
    });

    it('window_layout_state_adapts_phone_foldable_and_tablet_breakpoints', 0, () => {
      const layout = new WindowLayoutState();
      // Phone portrait
      layout.windowWidthVp = 390;
      layout.windowHeightVp = 844;
      expect(layout.useSideBarLayout).assertFalse();

      // Unfolded foldable (square-ish wide >= 760vp)
      layout.windowWidthVp = 790;
      layout.windowHeightVp = 820;
      expect(layout.useSideBarLayout).assertTrue();

      // Tablet landscape
      layout.windowWidthVp = 1280;
      layout.windowHeightVp = 800;
      expect(layout.useSideBarLayout).assertTrue();

      // Narrow tall window (>= 760 width but tall portrait aspect <= 0.92)
      layout.windowWidthVp = 760;
      layout.windowHeightVp = 1000;
      expect(layout.useSideBarLayout).assertFalse();
    });
  });
}
