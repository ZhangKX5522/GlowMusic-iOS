import { describe, expect, it } from '@ohos/hypium';
import {
  AssetCredentialStore,
  AudioSourcePolicy,
  BuiltInDemoTracks,
  getArtworkBudgetBytes,
  getLyricBudgetBytes,
  InMemoryCredentialBackend,
  InMemoryJsonStorageAdapter,
  LibraryStore,
  MediaCacheLimitOption,
  PlaybackProgressAnchor,
  PlayerStore,
  PlaylistStore,
  RepeatMode,
  SearchSourceFilter,
  TrackItem,
  UserPlaylistKind
} from 'lumia_core';

function makeTrack(id: string, title: string, artist: string, durationSec: number = 1800): TrackItem {
  return new TrackItem({
    id,
    rawId: id,
    backend: 'local',
    title,
    artist,
    album: 'Test Album',
    durationSec,
    artworkUrl: ''
  });
}

export default function lumiaPhase1And2Tests(): void {
  describe('LumiaPhase1And2Suite', () => {
    it('multiPlaylistIndependentBreakpointsSurviveSwitchAndRestart', 0, () => {
      const adapter = new InMemoryJsonStorageAdapter();
      const store1 = new PlayerStore('/mem/lumia', undefined, adapter);

      const tA1 = makeTrack('local:a1', 'Track A1', 'Artist A', 240);
      const tA2 = makeTrack('local:a2', 'Track A2', 'Artist A', 300);
      const tB1 = makeTrack('local:b1', 'Podcast B1', 'Host B', 2400);
      const tB2 = makeTrack('local:b2', 'Podcast B2', 'Host B', 2400);

      const plA = store1.playlists.createPlaylist('列表 A', '', UserPlaylistKind.MUSIC, [tA1, tA2]);
      const plB = store1.playlists.createPlaylist('列表 B', '', UserPlaylistKind.PODCAST, [tB1, tB2]);

      // 列表 B 播放到 15:40 (940s) 并处于暂停态
      store1.playTrack(tB1, {
        queue: [tB1, tB2],
        index: 0,
        playlistId: plB.id,
        initialPositionSec: 940,
        autoPlay: false,
        playbackRate: 1.25
      });

      // 切换到列表 A 播放到 45s 播放态
      store1.playTrack(tA2, {
        queue: [tA1, tA2],
        index: 1,
        playlistId: plA.id,
        initialPositionSec: 45,
        autoPlay: true,
        playbackRate: 1.0
      });

      // 验证列表 B 的 15:40 暂停态断点毫发无损
      const savedB = store1.playlists.playlist(plB.id);
      expect(savedB !== undefined).assertTrue();
      expect(savedB!.playbackState.currentTrackKey).assertEqual(tB1.canonicalKey);
      expect(Math.round(savedB!.playbackState.positionSec)).assertEqual(940);
      expect(savedB!.playbackState.wasPlaying).assertFalse();
      expect(savedB!.playbackState.playbackRate).assertEqual(1.25);

      // 模拟冷重启并恢复列表 B（不强行开播）
      const store2 = new PlayerStore('/mem/lumia', undefined, adapter);
      store2.restorePlaylist(plB.id, undefined, false);
      expect(store2.currentTrack?.canonicalKey).assertEqual(tB1.canonicalKey);
      expect(Math.round(store2.currentTimeSec)).assertEqual(940);
      expect(store2.isPlaying).assertFalse();
      expect(store2.playbackRate).assertEqual(1.25);
    });

    it('playlistTrackMoveKeepsBreakpointAnchoredToSameTrack', 0, () => {
      const adapter = new InMemoryJsonStorageAdapter();
      const plStore = new PlaylistStore('/mem/reorder', adapter);
      const t1 = makeTrack('local:1', 'Song 1', 'A', 200);
      const t2 = makeTrack('local:2', 'Song 2', 'B', 200);
      const t3 = makeTrack('local:3', 'Song 3', 'C', 200);
      const pl = plStore.createPlaylist('重排测试', '', UserPlaylistKind.MUSIC, [t1, t2, t3]);

      plStore.savePlaybackSnapshot(pl.id, t2.canonicalKey, 1, 77, false, false, RepeatMode.OFF, 1.0, true);
      // 将索引 1（Song 2）移到索引 2
      plStore.moveTrack(1, 2, pl.id);

      const updated = plStore.playlist(pl.id)!;
      expect(updated.playbackState.currentTrackKey).assertEqual(t2.canonicalKey);
      expect(updated.playbackState.currentTrackIndex).assertEqual(2);
      expect(updated.resolvedSavedTrack()?.index).assertEqual(2);
      expect(updated.resolvedSavedTrack()?.track.canonicalKey).assertEqual(t2.canonicalKey);
    });

    it('audioSourcePolicyDefaultsToNeteaseOnlyWithLyricRacing', 0, () => {
      const policy = AudioSourcePolicy.createDefault();
      expect(policy.enableQQMusic).assertFalse();
      expect(policy.enableKugou).assertFalse();
      expect(policy.enableBilibili).assertFalse();
      expect(policy.enableAppleMusicSearch).assertFalse();
      expect(policy.enableMultiPlatformLyricRacing).assertTrue();
      expect(policy.enabledSearchFilters.length).assertEqual(1);
      expect(policy.enabledSearchFilters[0]).assertEqual(SearchSourceFilter.NETEASE);
      expect(policy.allowedLyricPlatformProviders.length).assertEqual(3);

      // 旧版 JSON 缺字段向后兼容解码
      const decoded = AudioSourcePolicy.fromJSON({ enableBilibili: true });
      expect(decoded.enableBilibili).assertTrue();
      expect(decoded.enableQQMusic).assertFalse();
      expect(decoded.enableMultiPlatformLyricRacing).assertTrue();
    });

    it('playbackProgressAnchorDeadbandHardAlignAndSyncDisplay', 0, () => {
      let anchor = PlaybackProgressAnchor.zero().reconciled(10.0, 200.0, true, 1.0, 100.0, true);
      const gen1 = anchor.generation;
      // 1 秒后预计在 11.0s，报告 11.08s（80ms 抖动 <= 140ms 死区）：锚点不动
      anchor = anchor.reconciled(11.08, 200.0, true, 1.0, 101.0, false);
      expect(anchor.generation).assertEqual(gen1);
      expect(anchor.positionSec).assertEqual(10.0);

      // 报告 15.0s（> 650ms 跳变）：立即硬对齐
      anchor = anchor.reconciled(15.0, 200.0, true, 1.0, 101.5, false);
      expect(anchor.generation).assertEqual(gen1 + 1);
      expect(anchor.positionSec).assertEqual(15.0);

      // elapsed + remaining == total 严格同步
      const comps = PlaybackProgressAnchor.displayTimeComponents(15.999, 200.0);
      expect(comps.elapsedSec + comps.remainingSec).assertEqual(200);
    });

    it('mediaCacheLimitBudgetSplitMatchesIosSpec', 0, () => {
      const art512 = getArtworkBudgetBytes(MediaCacheLimitOption.MB_512);
      const lyr512 = getLyricBudgetBytes(MediaCacheLimitOption.MB_512);
      expect(art512 > lyr512).assertTrue();
      expect(lyr512 >= 16 * 1024 * 1024).assertTrue();
      expect(getArtworkBudgetBytes(MediaCacheLimitOption.UNLIMITED)).assertEqual(Number.MAX_SAFE_INTEGER);
    });

    it('libraryBackupRoundTripAndCorruptedFileQuarantine', 0, () => {
      const adapter = new InMemoryJsonStorageAdapter();
      const lib1 = new LibraryStore('/mem/lib', adapter);
      const demos = BuiltInDemoTracks.all();
      lib1.toggleFavorite(demos[0]);
      lib1.recordRecent(demos[1]);

      const exported = lib1.exportBackupJson();

      // 导入到新资料库
      const adapter2 = new InMemoryJsonStorageAdapter();
      const lib2 = new LibraryStore('/mem/lib2', adapter2);
      const summary = lib2.importBackupJson(exported, false);
      expect(summary.ok).assertTrue();
      expect(summary.addedFavorites).assertEqual(1);
      expect(summary.addedRecent).assertEqual(1);
      expect(lib2.isFavorite(demos[0])).assertTrue();

      // 模拟主文件损坏：隔离损坏文件并从 .backup.json 自动恢复
      adapter.setRaw('/mem/lib/library-state.backup.json', exported);
      adapter.setRaw('/mem/lib/library-state.json', '{corrupted json!!!');
      const recovered = new LibraryStore('/mem/lib', adapter);
      expect(recovered.quarantinedCorruptedPath !== undefined).assertTrue();
      expect(recovered.favorites.length).assertEqual(1);
    });

    it('assetCredentialStoreInMemoryRoundTrip', 0, async () => {
      const credStore = new AssetCredentialStore(new InMemoryCredentialBackend());
      await credStore.setSecret('netease.cookie', 'MUSIC_U=test123');
      expect(await credStore.hasSecret('netease.cookie')).assertTrue();
      expect(await credStore.getSecret('netease.cookie')).assertEqual('MUSIC_U=test123');
      await credStore.removeSecret('netease.cookie');
      expect(await credStore.hasSecret('netease.cookie')).assertFalse();
    });
  });
}
