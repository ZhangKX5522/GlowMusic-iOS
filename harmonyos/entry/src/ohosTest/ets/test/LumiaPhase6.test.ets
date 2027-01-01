import { util } from '@kit.ArkTS';
import { describe, expect, it } from '@ohos/hypium';
import {
  ArtworkCacheManager,
  HttpResponsePayload,
  InMemoryBinaryCacheAdapter,
  InMemoryJsonStorageAdapter,
  InMemoryLocalAudioIoAdapter,
  LocalAudioStore,
  LocalTrackSortOrder,
  LyricFormat,
  MediaCacheConfig,
  PlaylistStore,
  UserPlaylistKind,
  WiFiFinalizeResponse,
  WiFiHttpConnectionHooks,
  WiFiHttpRequestStream,
  WiFiTransferServer
} from 'lumia_core';

interface TestStatusResult {
  localCount: number;
  autoCreatePlaylists: boolean;
}

class RecordingHttpHooks implements WiFiHttpConnectionHooks {
  readonly responses: HttpResponsePayload[] = [];
  private readonly count: number;

  constructor(localCount: number) {
    this.count = localCount;
  }

  onStatusQuery(): TestStatusResult {
    return { localCount: this.count, autoCreatePlaylists: true };
  }

  onFileStaged(_relativePath: string, _byteCount: number): void {}

  async onFinalizeSession(_sessionId: string, _autoCreatePlaylists: boolean): Promise<WiFiFinalizeResponse> {
    return {
      importedCount: 0,
      skippedCount: 0,
      failedCount: 0,
      createdPlaylists: []
    };
  }

  onSendResponse(resp: HttpResponsePayload): void {
    this.responses.push(resp);
  }
}

const encoder = new util.TextEncoder();
const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });

function utf8Bytes(text: string): Uint8Array {
  return encoder.encodeInto(text);
}

function makeFakeAudioBytes(seed: number, size: number): Uint8Array {
  const out = new Uint8Array(size);
  for (let i = 0; i < size; i++) {
    out[i] = (seed * 31 + i * 17) & 0xff;
  }
  return out;
}

function makeFakePngCover(size: number): Uint8Array {
  const out = new Uint8Array(Math.max(80, size));
  out[0] = 0x89;
  out[1] = 0x50;
  out[2] = 0x4e;
  out[3] = 0x47;
  out[4] = 0x0d;
  out[5] = 0x0a;
  out[6] = 0x1a;
  out[7] = 0x0a;
  for (let i = 8; i < out.byteLength; i++) {
    out[i] = (i * 13) & 0xff;
  }
  return out;
}

export default function lumiaPhase6Tests(): void {
  describe('LumiaPhase6Tests', () => {
    it('local_audio_import_dedup_cover_sidecar_sort_edit_and_cold_restart', 0, async () => {
      const storage = new InMemoryJsonStorageAdapter();
      const io = new InMemoryLocalAudioIoAdapter();
      const artAdapter = new InMemoryBinaryCacheAdapter();
      const cacheCfg = new MediaCacheConfig('/mem/lumia');
      const artCache = new ArtworkCacheManager('/mem/lumia', cacheCfg, undefined, artAdapter);

      const flacBytes = makeFakeAudioBytes(1, 24000);
      const mp3Bytes = makeFakeAudioBytes(2, 12000);
      const coverBytes = makeFakePngCover(160);

      io.seedFile('/ext/AlbumA/周杰伦 - 晴天.flac', flacBytes, {
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
        durationSec: 269,
        coverBytes
      });
      io.seedFile('/ext/AlbumA/周杰伦 - 晴天.lrc', utf8Bytes('[00:01.00]故事的小黄花\n[00:05.00]从出生那年就飘着'));
      io.seedFile('/ext/AlbumA/夜航星.mp3', mp3Bytes, {
        title: '夜航星',
        artist: '不才',
        album: '我的三体',
        durationSec: 215
      });
      // Filename fallback ("艺人 - 歌名") with no embedded tags
      io.seedFile('/ext/AlbumA/林俊杰 - 江南.mp3', makeFakeAudioBytes(3, 10000));
      // Exact duplicate bytes of 晴天.flac -> must be deduplicated by SHA-256
      io.seedFile('/ext/AlbumA/duplicate_copy.flac', flacBytes);

      const store = new LocalAudioStore('/mem/lumia', artCache, storage, io);
      const report = await store.importSources(['/ext/AlbumA']);

      expect(report.importedTracks.length).assertEqual(3);
      expect(report.skippedDuplicates).assertEqual(1);
      expect(report.resolvedTracks.length).assertEqual(4);
      expect(store.tracks.length).assertEqual(3);
      expect(store.totalBytes).assertEqual(46000);

      const jiangnan = store.tracks.find((t) => t.title === '江南');
      expect(jiangnan !== undefined).assertTrue();
      expect(jiangnan!.artist).assertEqual('林俊杰');

      const qingtian = store.tracks.find((t) => t.title === '晴天');
      expect(qingtian !== undefined).assertTrue();
      expect(qingtian!.artworkUrl.startsWith('file://')).assertTrue();
      expect(qingtian!.inlineLyricFormat).assertEqual(LyricFormat.LRC);
      expect((qingtian!.inlineLyricContent ?? '').includes('故事的小黄花')).assertTrue();
      expect((qingtian!.traits ?? []).includes('lossless')).assertTrue();
      expect(store.filePathForTrack(qingtian!) !== undefined).assertTrue();

      // Sorting & search filter
      const bySize = store.sortedTracks(LocalTrackSortOrder.SIZE_DESCENDING);
      expect(bySize[0].title).assertEqual('晴天');
      const byDurAsc = store.sortedTracks(LocalTrackSortOrder.DURATION_ASCENDING);
      expect(byDurAsc[0].title).assertEqual('江南');
      const filtered = store.sortedTracks(LocalTrackSortOrder.MANUAL, '不才');
      expect(filtered.length).assertEqual(1);
      expect(filtered[0].title).assertEqual('夜航星');

      // Metadata edit & cold restart persistence
      const edited = store.updateMetadata(qingtian!.canonicalKey, '晴天 (无损典藏)', '周杰伦', '叶惠美 Remaster');
      expect(edited).assertTrue();
      store.flushPendingWrites();

      const reloaded = new LocalAudioStore('/mem/lumia', artCache, storage, io);
      expect(reloaded.tracks.length).assertEqual(3);
      const reloadedQt = reloaded.tracks.find((t) => t.canonicalKey === qingtian!.canonicalKey);
      expect(reloadedQt !== undefined).assertTrue();
      expect(reloadedQt!.title).assertEqual('晴天 (无损典藏)');
      expect(reloadedQt!.album).assertEqual('叶惠美 Remaster');

      // Delete track removes from both index and sandbox storage
      const delCount = reloaded.deleteTracks(new Set<string>([qingtian!.canonicalKey]));
      expect(delCount).assertEqual(1);
      expect(reloaded.tracks.length).assertEqual(2);
      expect(reloaded.filePathForTrack(qingtian!) === undefined).assertTrue();
    });

    it('wifi_server_path_sanitization_ipv4_and_chunked_http_parser', 0, async () => {
      // Path traversal sanitization
      const safeParts = WiFiTransferServer.sanitizeRelativePath('../../etc/passwd/../MyAlbum/01.flac');
      expect(safeParts.includes('..')).assertFalse();
      expect(safeParts[safeParts.length - 1]).assertEqual('01.flac');

      // Extension allow-list
      expect(WiFiTransferServer.isAcceptedTransferExtension('flac')).assertTrue();
      expect(WiFiTransferServer.isAcceptedTransferExtension('ttml')).assertTrue();
      expect(WiFiTransferServer.isAcceptedTransferExtension('lrc')).assertTrue();
      expect(WiFiTransferServer.isAcceptedTransferExtension('exe')).assertFalse();
      expect(WiFiTransferServer.isAcceptedTransferExtension('sh')).assertFalse();

      // IPv4 formatting
      const ipInt = ((192 << 24) | (168 << 16) | (1 << 8) | 42) >>> 0;
      expect(WiFiTransferServer.ipv4FromInt(ipInt)).assertEqual('192.168.1.42');

      // Chunked HTTP/1.1 GET /api/status
      const statusHooks = new RecordingHttpHooks(7);
      const statusStream = new WiFiHttpRequestStream('/mem/staging', statusHooks);
      statusStream.consumeChunk(utf8Bytes('GET /api/sta'));
      expect(statusStream.isCompleted).assertFalse();
      statusStream.consumeChunk(utf8Bytes('tus HTTP/1.1\r\nHost: 192.168.1.42:8088\r\n\r\n'));
      expect(statusStream.isCompleted).assertTrue();
      expect(statusHooks.responses.length).assertEqual(1);
      expect(statusHooks.responses[0].status).assertEqual('200 OK');
      expect(decoder.decodeToString(statusHooks.responses[0].bodyBytes).includes('"localCount":7')).assertTrue();

      // Reject unsupported file upload extension with 415
      const uploadHooks = new RecordingHttpHooks(0);
      const badUploadStream = new WiFiHttpRequestStream('/mem/staging', uploadHooks);
      badUploadStream.consumeChunk(
        utf8Bytes(
          'POST /api/upload HTTP/1.1\r\n' +
          'Content-Length: 4\r\n' +
          'X-Session-Id: s1\r\n' +
          'X-Relative-Path: bad/payload.exe\r\n\r\nTEST'
        )
      );
      expect(uploadHooks.responses.length).assertEqual(1);
      expect(uploadHooks.responses[0].status).assertEqual('415 Unsupported Media Type');
    });

    it('wifi_server_auto_creates_and_merges_folder_playlists', 0, async () => {
      const storage = new InMemoryJsonStorageAdapter();
      const io = new InMemoryLocalAudioIoAdapter();
      const localAudio = new LocalAudioStore('/mem/lumia', undefined, storage, io);
      const playlists = new PlaylistStore('/mem/lumia', storage);
      const wifi = new WiFiTransferServer('/mem/lumia', localAudio, playlists);

      io.seedFile('/stage/s1/深夜听歌/01 - 稻香.flac', makeFakeAudioBytes(10, 8000));
      io.seedFile('/stage/s1/深夜听歌/02 - 七里香.flac', makeFakeAudioBytes(11, 9000));
      io.seedFile('/stage/s1/散装单曲.mp3', makeFakeAudioBytes(12, 6000));

      const folderMap1 = new Map<string, string[]>();
      folderMap1.set('深夜听歌', ['/stage/s1/深夜听歌/01 - 稻香.flac', '/stage/s1/深夜听歌/02 - 七里香.flac']);
      const res1 = await wifi.finalizeSessionDirectory(
        '/stage/s1',
        true,
        folderMap1,
        ['/stage/s1/散装单曲.mp3']
      );

      expect(res1.importedCount).assertEqual(3);
      expect(res1.createdPlaylists.length).assertEqual(1);
      expect(res1.createdPlaylists[0]).assertEqual('深夜听歌');
      expect(wifi.createdPlaylistCount).assertEqual(1);
      expect(playlists.playlists.length).assertEqual(1);
      expect(playlists.playlists[0].kind).assertEqual(UserPlaylistKind.LOCAL);
      expect(playlists.playlists[0].tracks.length).assertEqual(2);

      // Second upload to the same folder merges into the existing playlist without duplicating tracks
      io.seedFile('/stage/s2/深夜听歌/02 - 七里香.flac', makeFakeAudioBytes(11, 9000));
      io.seedFile('/stage/s2/深夜听歌/03 - 告白气球.flac', makeFakeAudioBytes(13, 9500));
      const folderMap2 = new Map<string, string[]>();
      folderMap2.set('深夜听歌', ['/stage/s2/深夜听歌/02 - 七里香.flac', '/stage/s2/深夜听歌/03 - 告白气球.flac']);

      const res2 = await wifi.finalizeSessionDirectory('/stage/s2', true, folderMap2, []);
      expect(res2.importedCount).assertEqual(1);
      expect(res2.skippedCount).assertEqual(1);
      expect(playlists.playlists.length).assertEqual(1);
      expect(playlists.playlists[0].tracks.length).assertEqual(3);
    });
  });
}
