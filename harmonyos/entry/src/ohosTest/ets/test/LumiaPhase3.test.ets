import { describe, expect, it } from '@ohos/hypium';
import {
  AccountLibraryProvider,
  AccountScope,
  BilibiliService,
  calcQqGtk,
  FavoriteCoordinator,
  FavoriteSyncProvider,
  FavoriteWriteReceipt,
  FULL_LIBRARY_CAPABILITIES,
  InMemoryJsonStorageAdapter,
  KugouService,
  LibraryCapabilities,
  LibraryMirrorStore,
  LibraryStore,
  md5Hex,
  NeteaseService,
  PlatformLibrarySnapshot,
  QqService,
  RemoteFavoriteState,
  SyncCoverage,
  SyncPlatform,
  TrackItem,
  TrackOrigin
} from 'lumia_core';

function makeNeteaseTrack(songId: string, title: string): TrackItem {
  return new TrackItem({
    id: `ne:${songId}`,
    rawId: songId,
    backend: 'netease',
    title,
    artist: 'Test Artist',
    album: 'Test Album',
    durationSec: 210,
    artworkUrl: '',
    origin: new TrackOrigin('netease', 'song_id', songId).toJSON()
  });
}

class DelayedAccountLibraryProvider implements AccountLibraryProvider {
  delayMs: number;
  snapshotToReturn: PlatformLibrarySnapshot;

  constructor(delayMs: number, snapshot: PlatformLibrarySnapshot) {
    this.delayMs = delayMs;
    this.snapshotToReturn = snapshot;
  }

  async fetchSnapshot(_scope: AccountScope): Promise<PlatformLibrarySnapshot> {
    if (this.delayMs > 0) {
      await new Promise<void>((resolve) => {
        setTimeout(() => { resolve(); }, this.delayMs);
      });
    }
    return this.snapshotToReturn.clone();
  }
}

class RecordingFavoriteSyncProvider implements FavoriteSyncProvider {
  caps: LibraryCapabilities = FULL_LIBRARY_CAPABILITIES;
  calls: boolean[] = [];
  maxConcurrent: number = 0;
  currentConcurrent: number = 0;
  failOnce: boolean = false;
  readbackState: RemoteFavoriteState = RemoteFavoriteState.UNKNOWN;
  delayMs: number = 15;

  async capabilities(_scope: AccountScope): Promise<LibraryCapabilities> {
    return this.caps;
  }

  async status(_origin: TrackOrigin, _scope: AccountScope): Promise<RemoteFavoriteState> {
    return this.readbackState;
  }

  async setFavorite(
    desired: boolean,
    _track: TrackItem,
    _origin: TrackOrigin,
    _scope: AccountScope
  ): Promise<FavoriteWriteReceipt> {
    this.currentConcurrent += 1;
    if (this.currentConcurrent > this.maxConcurrent) {
      this.maxConcurrent = this.currentConcurrent;
    }
    this.calls.push(desired);
    try {
      if (this.delayMs > 0) {
        await new Promise<void>((resolve) => {
          setTimeout(() => { resolve(); }, this.delayMs);
        });
      }
      if (this.failOnce) {
        this.failOnce = false;
        throw new Error('simulated transient timeout');
      }
      return FavoriteWriteReceipt.CONFIRMED;
    } finally {
      this.currentConcurrent -= 1;
    }
  }
}

export default function lumiaPhase3Tests(): void {
  describe('LumiaPhase3ProtocolAndSyncSuite', () => {
    it('md5HexMatchesRfc1321AndBilibiliWbiSigningIsDeterministic', 0, () => {
      // RFC 1321 test vectors
      expect(md5Hex('')).assertEqual('d41d8cd98f00b204e9800998ecf8427e');
      expect(md5Hex('abc')).assertEqual('900150983cd24fb0d6963f7d28e17f72');

      // Bilibili WBI signing official reference vector
      const imgKey = '7cd084941338484aae1ad9425b84077c';
      const subKey = '4932caff0ff746eab6f01bf08b70ac45';
      const pairs = BilibiliService.signWbiParams(
        { 'foo': '114', 'bar': '514', 'baz': '1919810!' },
        imgKey,
        subKey,
        1702204169
      );
      let bazVal = '';
      let wRidVal = '';
      for (let i = 0; i < pairs.length; i++) {
        if (pairs[i].key === 'baz') { bazVal = pairs[i].value; }
        if (pairs[i].key === 'w_rid') { wRidVal = pairs[i].value; }
      }
      // Forbidden character '!' must be stripped from value before signing
      expect(bazVal).assertEqual('1919810');
      expect(wRidVal.length).assertEqual(32);
    });

    it('bilibiliCleanedLyricQueryStripsBracketsAndSplitsArtistTitle', 0, () => {
      const r1 = BilibiliService.cleanedLyricQuery('【Hi-Res】周杰伦 - 晴天 (官方MV)', '某UP主');
      expect(r1.title).assertEqual('晴天');
      expect(r1.artist).assertEqual('周杰伦');

      const r2 = BilibiliService.cleanedLyricQuery('[4K纯享] 《夜曲》 (Live现场)', '周杰伦');
      expect(r2.title).assertEqual('夜曲');
      expect(r2.artist).assertEqual('周杰伦');
    });

    it('neteaseCookieNormalizationAndTinyPaidPodcastTrapDetection', 0, () => {
      const norm1 = NeteaseService.normalizeCookie('Set-Cookie: MUSIC_U=abc123def456; Path=/\n__csrf=tok99');
      expect(norm1).assertEqual('MUSIC_U=abc123def456; __csrf=tok99');
      expect(NeteaseService.hasMusicU(norm1)).assertTrue();
      expect(NeteaseService.extractCsrfToken(norm1)).assertEqual('tok99');

      // 26KB paid-podcast fake-success audio trap for a 10-minute episode must be flagged
      expect(NeteaseService.isSuspiciouslyTinyPaidNotice(26000, 600, true, 1)).assertTrue();
      // Normal 128k 10-minute podcast (~9.6 MB) must NOT be flagged
      expect(NeteaseService.isSuspiciouslyTinyPaidNotice(9_600_000, 600, true, 0)).assertFalse();
    });

    it('qqCookieParsingAndKugouSignaturesAreDeterministic', 0, () => {
      const fields = QqService.parseCookieFields('uin=o012345678; qm_keyst=Q_H_L_testkey; tme_login_type=2');
      expect(fields.uin).assertEqual('12345678');
      expect(fields.keyst).assertEqual('Q_H_L_testkey');
      expect(calcQqGtk('Q_H_L_testkey') > 0).assertTrue();

      const sigA = KugouService.signatureAndroid({ 'appid': '3116', 'mid': '12345' });
      const sigB = KugouService.signatureWeb({ 'appid': '1001', 'mid': '12345' });
      const key = KugouService.signKey('deadbeef01234567', '12345', '0');
      expect(sigA.length).assertEqual(32);
      expect(sigB.length).assertEqual(32);
      expect(key.length).assertEqual(32);
      expect(sigA !== sigB).assertTrue();
    });

    it('accountMirrorIsolatesAccountSwitchAndPreservesCompleteSnapshot', 0, async () => {
      const adapter = new InMemoryJsonStorageAdapter();
      const mirror = new LibraryMirrorStore('/mem/sync', undefined, adapter);
      const t1 = makeNeteaseTrack('1001', 'Old Account Song');
      const scopeA = mirror.setSignedInAccount(SyncPlatform.NETEASE, 'uidA');

      const slowSnapA = new PlatformLibrarySnapshot(
        SyncPlatform.NETEASE,
        'uidA',
        scopeA.generation,
        1,
        [t1],
        [],
        [],
        new Set<string>([t1.resolvedOrigin.strictKey]),
        SyncCoverage.COMPLETE,
        Date.now() / 1000
      );
      mirror.setProvider(SyncPlatform.NETEASE, new DelayedAccountLibraryProvider(40, slowSnapA));

      // Start slow refresh for uidA, then immediately switch to uidB before uidA finishes
      const refreshA = mirror.refresh(SyncPlatform.NETEASE, true);
      mirror.setSignedInAccount(SyncPlatform.NETEASE, 'uidB');
      await refreshA;

      // uidA's stale response MUST NOT pollute uidB!
      expect(mirror.activeScope(SyncPlatform.NETEASE)?.accountKey).assertEqual('uidB');
      expect(mirror.snapshot(SyncPlatform.NETEASE)).assertUndefined();

      // Now load complete snapshot for uidB, then reject partial downgrade
      const t2 = makeNeteaseTrack('2002', 'New Account Song');
      const scopeB = mirror.activeScope(SyncPlatform.NETEASE)!;
      const completeB = new PlatformLibrarySnapshot(
        SyncPlatform.NETEASE,
        'uidB',
        scopeB.generation,
        1,
        [t2],
        [],
        [],
        new Set<string>([t2.resolvedOrigin.strictKey]),
        SyncCoverage.COMPLETE,
        Date.now() / 1000
      );
      mirror.setProvider(SyncPlatform.NETEASE, new DelayedAccountLibraryProvider(0, completeB));
      await mirror.refresh(SyncPlatform.NETEASE, true);
      expect(mirror.snapshot(SyncPlatform.NETEASE)?.likedTracks.length).assertEqual(1);

      const partialB = new PlatformLibrarySnapshot(
        SyncPlatform.NETEASE,
        'uidB',
        scopeB.generation,
        2,
        [],
        [],
        [],
        new Set<string>(),
        SyncCoverage.PARTIAL,
        Date.now() / 1000
      );
      mirror.setProvider(SyncPlatform.NETEASE, new DelayedAccountLibraryProvider(0, partialB));
      await mirror.refresh(SyncPlatform.NETEASE, true);
      // Must preserve previous complete snapshot
      expect(mirror.snapshot(SyncPlatform.NETEASE)?.likedTracks.length).assertEqual(1);
    });

    it('favoriteCoordinatorCoalescesRapidClicksAndVerifiesReadback', 0, async () => {
      const adapter = new InMemoryJsonStorageAdapter();
      const lib = new LibraryStore('/mem/fav', adapter);
      const mirror = new LibraryMirrorStore('/mem/fav', undefined, adapter);
      mirror.setSignedInAccount(SyncPlatform.NETEASE, '9988');

      const fakeProvider = new RecordingFavoriteSyncProvider();
      const providers = new Map<SyncPlatform, FavoriteSyncProvider>([
        [SyncPlatform.NETEASE, fakeProvider]
      ]);
      const coord = new FavoriteCoordinator(lib, mirror, providers, 2, 10);
      const track = makeNeteaseTrack('556677', 'Coalesce Track');

      // Rapid clicks: like -> unlike -> like
      coord.setFavorite(true, track);
      coord.setFavorite(false, track);
      coord.setFavorite(true, track);
      await coord.waitUntilIdle();

      expect(fakeProvider.maxConcurrent).assertEqual(1);
      expect(coord.isTrackLiked(track)).assertTrue();
      expect(mirror.remoteFavoriteState(track.resolvedOrigin)).assertEqual(RemoteFavoriteState.LIKED);

      // Transient write error but server actually persisted -> readback confirms cleanly
      fakeProvider.failOnce = true;
      fakeProvider.readbackState = RemoteFavoriteState.UNLIKED;
      coord.setFavorite(false, track);
      await coord.waitUntilIdle();
      expect(coord.isTrackLiked(track)).assertFalse();
      expect(mirror.remoteFavoriteState(track.resolvedOrigin)).assertEqual(RemoteFavoriteState.UNLIKED);
    });
  });
}
