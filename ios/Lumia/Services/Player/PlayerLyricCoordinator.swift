import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Glow Music 全局核心状态协调器：
/// 统筹播放队列、AVPlayer/演示时钟/Apple Music 联动、Codex 歌词舞台同步、专辑封面取色、调参与手动特效、Bridge 曲库与设置

/// 逐字歌词竞速、繁简转换、舞台渲染参数与手动长音特效协调器
extension PlayerStore {
    func fetchLyricsForTrack(_ track: TrackItem, force: Bool) {
        activeLyricTask?.cancel()
        if track.isPodcastEpisode {
            lyricStatusText = "播客单集 · 可查看节目简介"
            lyricSourceLabel = "播客"
            return
        }
        let mode = lyricEngineMode
        let useNativeDirectly = (mode == .nativeFirst) || (mode == .auto && !bridgeOnline)
        lyricStatusText = useNativeDirectly ? "原生直连匹配歌词中..." : "匹配逐字歌词中..."

        let pref = lyricSourcePref(for: track)
        let sf = bridgeSettings.storefront
        let backfill = bridgeSettings.autoBackfillTranslation
        let lyricProviders = sourcePolicy.allowedLyricPlatformProviders
        let queryTrack: TrackItem = {
            guard track.backend == "bilibili" else { return track }
            var cleaned = track
            let pair = NativeBilibiliService.cleanedLyricQuery(title: track.title, artist: track.artist)
            cleaned.title = pair.title
            cleaned.artist = pair.artist
            return cleaned
        }()

        activeLyricTask = Task {
            var resolved: AutoLyricsResponse?
            var bridgeFailed = false

            if useNativeDirectly {
                resolved = await NativeLyricsService.shared.resolveAutoLyrics(
                    track: queryTrack,
                    sourcePref: pref,
                    storefront: sf,
                    autoBackfillTranslation: backfill,
                    deferTranslationBackfill: true,
                    force: force,
                    lyricProviders: lyricProviders
                )
            } else {
                do {
                    let bridgeRes = try await api.fetchAutoLyrics(
                        track: queryTrack,
                        sourcePref: pref,
                        storefront: sf,
                        autoBackfillTranslation: backfill,
                        force: force
                    )
                    resolved = bridgeRes
                } catch {
                    let isCancelled = Task.isCancelled
                        || error is CancellationError
                        || (error as? URLError)?.code == .cancelled
                    if isCancelled { return }
                    bridgeFailed = true
                    if mode == .auto {
                        bridgeOnline = false
                    }
                }

                // 智能路由：Bridge 断开、报错或未命中时，自动无感降级到手机端纯 Swift 原生多源直连引擎
                let shouldFallbackNative = (mode == .auto) && (bridgeFailed || resolved?.found != true)
                if shouldFallbackNative, !Task.isCancelled {
                    lyricStatusText = "原生直连匹配歌词中..."
                    let nativeRes = await NativeLyricsService.shared.resolveAutoLyrics(
                        track: queryTrack,
                        sourcePref: pref,
                        storefront: sf,
                        autoBackfillTranslation: backfill,
                        deferTranslationBackfill: true,
                        force: force,
                        lyricProviders: lyricProviders
                    )
                    if nativeRes.found || resolved == nil {
                        resolved = nativeRes
                    }
                }
            }

            guard !Task.isCancelled, currentTrack?.canonicalKey == track.canonicalKey else { return }
            guard let res = resolved else {
                lyricStatusText = "歌词服务未连接"
                return
            }

            if res.found, let content = res.content, !content.isEmpty {
                let fmt = res.format ?? .lrc
                currentLyricFormat = fmt
                currentLyricContent = content
                currentTranslationLrc = res.translationLrc
                lyricSourceLabel = res.source ?? fmt.rawValue.uppercased()
                lyricStatusText = res.syllableSynced == true ? "逐字同步 · \(lyricSourceLabel)" : "逐行同步 · \(lyricSourceLabel)"
                pushTrackToStage(track: track, format: fmt, content: content, translation: res.translationLrc, coverDataUrl: currentCoverDataUrl)
                // 歌词就绪瞬间用实时真实音频时钟（及真实出声状态）硬锁相，避免歌词晚到或音频尚在缓冲时错拍
                sendClockSnapshotToStage(discontinuity: true)

                // 两阶段无阻塞翻译补全：外文逐字词已先一步上屏，后台静默抓网易云中文译文并平滑挂载；
                // F28: 即使命中磁盘缓存，若上次翻译失败且已过重试冷却窗口，也自动后台重试补齐译文
                if backfill && NativeLyricsService.shouldAttemptTranslationBackfill(for: res, autoBackfill: backfill) {
                    if let updated = await NativeLyricsService.shared.backfillTranslationIfNeeded(
                        response: res,
                        track: queryTrack,
                        sourcePref: pref,
                        storefront: sf,
                        autoBackfillTranslation: backfill
                    ),
                    !Task.isCancelled,
                    currentTrack?.canonicalKey == track.canonicalKey,
                    let newContent = updated.content, !newContent.isEmpty {
                        let newFmt = updated.format ?? fmt
                        currentLyricFormat = newFmt
                        currentLyricContent = newContent
                        currentTranslationLrc = updated.translationLrc
                        lyricSourceLabel = updated.source ?? lyricSourceLabel
                        lyricStatusText = updated.syllableSynced == true ? "逐字同步 · \(lyricSourceLabel)" : "逐行同步 · \(lyricSourceLabel)"
                        pushTrackToStage(track: track, format: newFmt, content: newContent, translation: updated.translationLrc, coverDataUrl: currentCoverDataUrl)
                    }
                }
            } else if res.instrumental == true {
                lyricStatusText = "纯音乐，请欣赏"
                lyricSourceLabel = "纯音乐"
            } else {
                lyricStatusText = "暂未找到匹配歌词"
                lyricSourceLabel = ""
            }
        }
    }

    func loadArtworkAndPalette(for track: TrackItem) {
        activeArtworkTask?.cancel()
        let urlStr = track.artworkUrl
        let base = bridgeBaseURL
        let trackKey = track.canonicalKey
        let needsDataUrl = (stage.backend != .metal)

        activeArtworkTask = Task {
            let artworkTargetPx = LumiaPlatform.isPadOrDesktop ? 1024 : 800
            let result = await ArtworkCacheActor.shared.loadArtwork(
                urlString: urlStr,
                bridgeBaseURL: base,
                includeDataUrl: needsDataUrl,
                maxPixelSize: artworkTargetPx
            )
            guard !Task.isCancelled, currentTrack?.canonicalKey == trackKey else { return }
            withAnimation(.easeInOut(duration: 0.55)) {
                self.currentArtworkImage = result.image
                self.albumPalette = result.palette
            }
            if result.image == nil {
                self.stage.updateArtwork(nil)
            }
            self.currentCoverDataUrl = result.dataUrl
            self.provideWebArtworkIfNeeded()
            // Metal 后端已通过 currentArtworkImage / albumPalette 的 didSet 直接增量更新封面纹理与色盘，无需整曲重排；
            // 仅 WebGL2 兼容后端补发 coverDataUrl（且 WebGL2 侧会跳过歌词重排与滚动复位）(F18)
            if self.stage.backend != .metal, let current = self.currentTrack {
                self.pushTrackToStage(
                    track: current,
                    format: self.currentLyricFormat,
                    content: self.currentLyricContent,
                    translation: self.currentTranslationLrc,
                    coverDataUrl: result.dataUrl
                )
            }
            self.syncNowPlayingMetadata()
        }
    }


    func chineseScriptMode(for track: TrackItem?) -> ChineseScriptMode {
        guard let key = track?.canonicalKey, !key.isEmpty else { return .original }
        return trackChineseScriptModes[key] ?? .original
    }

    func setChineseScriptMode(_ mode: ChineseScriptMode, for track: TrackItem) {
        let key = track.canonicalKey
        guard !key.isEmpty else { return }
        if mode == .original {
            trackChineseScriptModes.removeValue(forKey: key)
        } else {
            trackChineseScriptModes[key] = mode
        }
        persistTrackChineseScriptModes()
        HapticsManager.shared.toggleSwitch()

        if currentTrack?.canonicalKey == key {
            pushTrackToStage(
                track: currentTrack ?? track,
                format: currentLyricFormat,
                content: currentLyricContent,
                translation: currentTranslationLrc,
                coverDataUrl: currentCoverDataUrl
            )
            syncNowPlayingMetadata()
        }
    }

    func displayTitle(for track: TrackItem) -> String {
        NativeLyricsCrypto.convertChineseScript(track.title, mode: chineseScriptMode(for: track), protectJapanese: true)
    }

    func displayArtist(for track: TrackItem) -> String {
        NativeLyricsCrypto.convertChineseScript(track.artist, mode: chineseScriptMode(for: track), protectJapanese: true)
    }

    /// 智能单按钮繁简切换：自动识别默认歌词为简体还是繁体，提供一键反向切换并在切回时无损还原原稿
    func chineseScriptToggleAction(for track: TrackItem) -> (title: String, targetMode: ChineseScriptMode)? {
        let defaultScript: DetectedChineseScript
        if currentTrack?.canonicalKey == track.canonicalKey {
            defaultScript = currentTrackDefaultChineseScript
        } else {
            defaultScript = NativeLyricsCrypto.detectDefaultChineseScript(
                lyricContent: "",
                format: .lrc,
                translationLrc: nil,
                fallbackMetadata: "\(track.title) \(track.artist)"
            )
        }

        let currentMode = chineseScriptMode(for: track)
        if defaultScript == .none && currentMode == .original {
            return nil
        }

        let effectiveDefault: DetectedChineseScript = (defaultScript == .traditional) ? .traditional : .simplified
        let currentlyShowingTraditional = (currentMode == .traditional)
            || (currentMode == .original && effectiveDefault == .traditional)

        if currentlyShowingTraditional {
            let target: ChineseScriptMode = (effectiveDefault == .simplified) ? .original : .simplified
            return (title: "切换为简体", targetMode: target)
        } else {
            let target: ChineseScriptMode = (effectiveDefault == .traditional) ? .original : .traditional
            return (title: "切换为繁体", targetMode: target)
        }
    }

    func refreshDetectedChineseScript(
        track: TrackItem,
        format: LyricFormat,
        content: String,
        translation: String?
    ) {
        let detectKey = "\(track.canonicalKey)|\(format.rawValue)|\(content.count)|\(content.prefix(48))|\(translation?.count ?? 0)|\(translation?.prefix(24) ?? "")"
        guard detectKey != lastChineseScriptDetectKey else { return }
        lastChineseScriptDetectKey = detectKey
        currentTrackDefaultChineseScript = NativeLyricsCrypto.detectDefaultChineseScript(
            lyricContent: content,
            format: format,
            translationLrc: translation,
            fallbackMetadata: "\(track.title) \(track.artist)"
        )
    }

    func setLyricEngineMode(_ mode: LyricEngineMode) {
        lyricEngineMode = mode
        defaults.set(mode.rawValue, forKey: lyricEngineModeKey)
    }

    func provideWebArtworkIfNeeded() {
        if stage.backend != .metal, currentCoverDataUrl == nil, let image = currentArtworkImage, let track = currentTrack {
            // Metal 路径不编码封面。首次切到 WebGL 时后台补齐，切歌后丢弃迟到的结果。
            let session = playbackSessionId
            Task { [weak self] in
                let url = await Task.detached(priority: .utility) {
                    image.jpegData(compressionQuality: 0.8).map { "data:image/jpeg;base64," + $0.base64EncodedString() }
                }.value
                guard let self, let url, self.playbackSessionId == session, self.currentArtworkImage === image,
                      self.stage.backend != .metal else { return }
                self.currentCoverDataUrl = url
                self.pushTrackToStage(track: track, format: self.currentLyricFormat, content: self.currentLyricContent,
                                      translation: self.currentTranslationLrc, coverDataUrl: url)
            }
        }
    }

    func setStageRendererBackend(_ backend: StageRendererBackend) {
        stageRendererBackend = backend
        defaults.set(backend.rawValue, forKey: stageRendererBackendKey)
        stage.setBackend(backend)
        provideWebArtworkIfNeeded()
        stage.setLyricsLayerVisible(showLyrics)
        if let img = currentArtworkImage {
            stage.updateArtwork(img, immediate: true)
        }
        setStageVisualVisible(shouldStageVisualBeActive)
    }

    func setStageRenderProfile(_ profile: StageRenderProfile) {
        stageRenderProfile = profile
        defaults.set(profile.rawValue, forKey: stageRenderProfileKey)
        stage.applyRenderProfile(profile)
    }

    func setKeepScreenAwakeOnLyrics(_ enabled: Bool) {
        keepScreenAwakeOnLyrics = enabled
        defaults.set(enabled, forKey: keepScreenAwakeKey)
        refreshIdleTimerState()
    }

    func finishMirrorFlush() {
        #if os(iOS)
        guard mirrorBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(mirrorBackgroundTask)
        mirrorBackgroundTask = .invalid
        #endif
    }

    func flushMirrorsInBackground() {
        #if os(iOS)
        guard mirrorBackgroundTask == .invalid else { return }
        mirrorBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save library mirrors") { [weak self] in
            self?.finishMirrorFlush()
        }
        Task { @MainActor in
            await mirrorStore.flushPersistence()
            finishMirrorFlush()
        }
        #else
        Task { @MainActor in
            await mirrorStore.flushPersistence()
        }
        #endif
    }

    func setAppForeground(_ foreground: Bool) {
        isAppForeground = foreground
        refreshIdleTimerState()
        AudioBeatAnalyzer.shared.setVisualConsumerActive(foreground && !lastStageVisualPaused)
        if foreground {
            refreshSystemVolume()
            probeExternalAppleMusicIfNeeded()
        } else {
            refreshSystemPollingProfile()
            // 退后台前立即落盘当前播放列表断点、下载索引与收藏镜像，避免被系统挂起丢失状态
            snapshotActivePlaylistState(immediate: true)
            playlists.flushPendingWrites()
            downloads.flushPendingWrites()
            flushMirrorsInBackground()
        }
    }

    /// 零开销防息屏控制（仅修改系统 isIdleTimerDisabled 标志，无定时器/无 CPU/GPU 额外开销）：
    /// 严格仅在「前台 + 展开播放页 + 正在看歌词 + 正在播放」时禁止自动变暗息屏，
    /// 一旦暂停、切回封面、收起播控页、曲目播完或退后台即刻恢复系统自动息屏。
    func refreshIdleTimerState() {
        let shouldKeepAwake = keepScreenAwakeOnLyrics
            && isAppForeground
            && isPlayerExpanded
            && showLyrics
            && isPlaying
        LumiaPlatform.setPreventDisplaySleep(shouldKeepAwake)
    }

    /// 回到前台或启动时检测用户是否在原生 Apple Music App 中主动开始了播放：
    /// 若 Glow Music 当前未在播网易云/QQ/演示曲目，则自动开启联动接管，无需任何手动开关。
    func probeExternalAppleMusicIfNeeded() {
        guard !isSwitchingTrack else { return }
        if (audio.mode == .avPlayer || audio.mode == .demoClock) && isPlaying {
            refreshSystemPollingProfile()
            return
        }
        if appleMusicSyncEnabled {
            refreshSystemPollingProfile()
            return
        }
        let activated = audio.probeExternalAppleMusicIfPlaying { [weak self] in
            self?.appleMusicSyncEnabled = true
        }
        if activated {
            refreshSystemPollingProfile()
        }
    }

    func refreshSystemPollingProfile() {
        let highFreq = isAppForeground && !lastStageVisualPaused && isPlaying
        audio.updateSystemPollingProfile(isForeground: isAppForeground, highFrequency: highFreq)
    }

    func saveLocalLyricPreferences() {
        defaults.set(bridgeSettings.storefront.rawValue, forKey: localStorefrontKey)
        defaults.set(bridgeSettings.lyricSourcePref.rawValue, forKey: localLyricSourceKey)
        defaults.set(bridgeSettings.autoBackfillTranslation, forKey: localAutoBackfillKey)
        defaults.set(bridgeSettings.neteaseQuality.rawValue, forKey: localNeQualityKey)
        defaults.set(bridgeSettings.qqQuality.rawValue, forKey: localQqQualityKey)
        defaults.set(kugouQuality.rawValue, forKey: localKugouQualityKey)
        defaults.set(bilibiliQuality.rawValue, forKey: localBilibiliQualityKey)
    }

    /// 获取指定歌曲生效的逐字词源偏好：有单曲覆盖用单曲，否则自动回归全局默认（默认 `.auto` 自动最优）
    func lyricSourcePref(for track: TrackItem?) -> LyricSourcePref {
        guard let key = track?.canonicalKey, !key.isEmpty else {
            return bridgeSettings.lyricSourcePref
        }
        return trackLyricSourcePrefs[key] ?? bridgeSettings.lyricSourcePref
    }

    /// 仅针对单首歌曲独立切换词源，不影响其他歌曲（切到下一首歌自动恢复自动最优），并立即重新匹配本曲歌词
    func setLyricSourcePref(_ pref: LyricSourcePref, for track: TrackItem?) {
        guard let track else { return }
        let key = track.canonicalKey
        guard !key.isEmpty else { return }
        if pref == bridgeSettings.lyricSourcePref {
            trackLyricSourcePrefs.removeValue(forKey: key)
        } else {
            trackLyricSourcePrefs[key] = pref
        }
        persistTrackLyricSourcePrefs()
        HapticsManager.shared.toggleSwitch()
        if currentTrack?.canonicalKey == key {
            fetchLyricsForTrack(track, force: true)
        }
    }

    // MARK: - Stage Visual Lifecycle & Options

    /// 原生 Metal 引擎在播放页展开期间统一承担封面模式与歌词模式背景，WebGL2 兼容模式仅在歌词模式运行
    var shouldStageVisualBeActive: Bool {
        guard isAppForeground, isPlayerExpanded else { return false }
        return stageRendererBackend == .metal ? true : showLyrics
    }

    func setStageVisualVisible(_ visible: Bool) {
        let shouldPause = !visible
        guard shouldPause != lastStageVisualPaused else { return }
        lastStageVisualPaused = shouldPause
        AudioBeatAnalyzer.shared.setVisualConsumerActive(visible && isAppForeground)
        refreshSystemPollingProfile()
        if !shouldPause {
            // 遵守 Codex 协议：恢复显示前先发送权威时钟，再解除暂停
            sendClockSnapshotToStage(discontinuity: true)
        }
        stage.updateOptions(["pausedVisual": shouldPause])
    }

    func updateStageInsets(
        top: CGFloat,
        bottom: CGFloat,
        left: CGFloat = 0,
        right: CGFloat = 0,
        widescreen: Bool = false
    ) {
        let roundedTop = round(top)
        let roundedBot = round(bottom)
        let roundedLeft = round(left)
        let roundedRight = round(right)
        guard abs(roundedTop - lastSentInsets.top) >= 1
            || abs(roundedBot - lastSentInsets.bottom) >= 1
            || abs(roundedLeft - lastSentInsets.left) >= 1
            || abs(roundedRight - lastSentInsets.right) >= 1
            || widescreen != lastSentInsets.widescreen else {
            return
        }
        lastSentInsets = (roundedTop, roundedBot, roundedLeft, roundedRight, widescreen)
        stage.updateOptions([
            "topInsetPx": Double(roundedTop),
            "bottomInsetPx": Double(roundedBot),
            "leftInsetPx": Double(roundedLeft),
            "rightInsetPx": Double(roundedRight),
            "widescreen": widescreen,
        ])
    }

    func applyEngineConfig() {
        persistEngineConfig()
        stage.updateEngineConfig(engineConfig)
        stage.updateOptions(["config": engineConfig.toBridgeDictionary()])
    }

    func resetEngineConfig() {
        engineConfig = .default
        lyricOffsetSec = 0.0
        persistEngineConfig()
        defaults.set(0.0, forKey: offsetKey)
        stage.updateEngineConfig(engineConfig)
        stage.updateOptions([
            "config": engineConfig.toBridgeDictionary(),
            "lyricOffsetSec": 0.0,
        ])
    }

    func applyVelvetPreset(_ preset: FluidVelvetPreset) {
        engineConfig.scrimStrength = preset.scrimStrength
        engineConfig.bgSaturation = preset.bgSaturation
        engineConfig.bgDepthContrast = preset.bgDepthContrast
        applyEngineConfig()
    }

    func setLyricOffset(_ offset: Double) {
        lyricOffsetSec = (offset * 100).rounded() / 100
        defaults.set(lyricOffsetSec, forKey: offsetKey)
        stage.updateOptions(["lyricOffsetSec": lyricOffsetSec])
    }

    func toggleTranslation() {
        showTranslation.toggle()
        defaults.set(showTranslation, forKey: translationKey)
        stage.updateOptions(["showTranslation": showTranslation])
        HapticsManager.shared.toggleSwitch()
    }

    func setBridgeBaseURL(_ newUrl: String) {
        let cleaned = newUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleaned.isEmpty else { return }
        bridgeBaseURL = cleaned
        defaults.set(cleaned, forKey: bridgeUrlKey)
        Task { await bootstrap() }
    }

    func updateBridgeSettings(_ patch: [String: Any]) async {
        saveLocalLyricPreferences()
        if let updated = try? await api.updateSettings(patch) {
            bridgeSettings = updated
            saveLocalLyricPreferences()
        }
    }


    // MARK: - Manual Glow Backup (Windows localStorage 1:1 Compatible)

    /// 1:1 对齐 src/core/lyrics/manualGlow.ts 的 normalizeManualGlowText：
    /// 折叠多余空白并去掉汉字与汉字之间的空格（如「天青色等烟雨 而我在等你」->「天青色等烟雨而我在等你」），
    /// 保留英文词间及中英混排处的单个空格。
    static func normalizeManualGlowText(_ text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        return collapsed.replacingOccurrences(
            of: #"(?<=\p{Han}) (?=\p{Han})"#,
            with: "",
            options: .regularExpression
        )
    }

    /// 规范化任意行文本或已有 text: 键，确保与 Codex getManualGlowLines 的 Map 键 100% 一致
    static func makeManualGlowLineKey(_ raw: String) -> String {
        let stripped = raw.hasPrefix("text:") ? String(raw.dropFirst(5)) : raw
        let normalized = normalizeManualGlowText(stripped)
        return normalized.isEmpty ? "" : "text:\(normalized)"
    }

    static func normalizeManualGlowMark(_ mark: ManualGlowMark) -> ManualGlowMark? {
        let key: String
        if mark.lineKey.hasPrefix("text:") {
            key = makeManualGlowLineKey(mark.lineKey)
        } else if mark.lineKey.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[") {
            // 保留旧版 JSON 数组键，交由 Codex decodeManualGlowMarks 升级
            key = mark.lineKey
        } else {
            key = makeManualGlowLineKey(mark.lineKey)
        }
        guard !key.isEmpty else { return nil }
        return ManualGlowMark(lineKey: key, phrase: normalizeManualGlowText(mark.phrase))
    }

    func importManualGlowJSON(_ data: Data) throws -> Int {
        let rawObj = try JSONSerialization.jsonObject(with: data)
        guard let dict = rawObj as? [String: Any] else {
            throw NSError(domain: "GlowMusic", code: 1, userInfo: [NSLocalizedDescriptionKey: "JSON 格式需为曲目键到标记数组的字典"])
        }
        var parsed: [String: [ManualGlowMark]] = manualGlowBackup
        var count = 0
        for (trackKey, val) in dict {
            guard let arr = val as? [[String: Any]] else { continue }
            var list = parsed[trackKey] ?? []
            for item in arr {
                let rawKey = (item["lineKey"] as? String) ?? ""
                let rawPhrase = (item["phrase"] as? String) ?? ""
                guard let mark = Self.normalizeManualGlowMark(ManualGlowMark(lineKey: rawKey, phrase: rawPhrase)) else {
                    continue
                }
                if !list.contains(mark) {
                    list.append(mark)
                    count += 1
                }
            }
            parsed[trackKey] = list
        }
        manualGlowBackup = parsed
        persistManualGlowBackup()
        pushManualGlowBackupToStage()
        return count
    }

    func addManualGlowMark(trackKey: String, lineText: String, phrase: String) {
        let lineKey = Self.makeManualGlowLineKey(lineText)
        guard !lineKey.isEmpty, !trackKey.isEmpty else { return }
        let normalizedPhrase = Self.normalizeManualGlowText(phrase)
        let mark = ManualGlowMark(lineKey: lineKey, phrase: normalizedPhrase)
        var list = manualGlowBackup[trackKey] ?? []
        if !list.contains(mark) {
            list.append(mark)
            manualGlowBackup[trackKey] = list
            persistManualGlowBackup()
            pushManualGlowBackupToStage()
        }
    }

    func removeManualGlowMark(trackKey: String, mark: ManualGlowMark) {
        var list = manualGlowBackup[trackKey] ?? []
        let targetNorm = Self.normalizeManualGlowMark(mark)
        list.removeAll { item in
            item == mark || (targetNorm != nil && Self.normalizeManualGlowMark(item) == targetNorm)
        }
        if list.isEmpty {
            manualGlowBackup.removeValue(forKey: trackKey)
        } else {
            manualGlowBackup[trackKey] = list
        }
        persistManualGlowBackup()
        pushManualGlowBackupToStage()
    }

    func exportManualGlowData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(manualGlowBackup)
    }

    var currentManualGlowKey: String {
        guard let track = currentTrack else { return "" }
        if let custom = track.manualGlowTrackKey, !custom.isEmpty { return custom }
        return track.id
    }

    struct ManualGlowLineChoice: Identifiable, Hashable {
        let lineKey: String
        let displayText: String
        let count: Int
        var id: String { lineKey }
    }

    /// 提取当前歌曲去重后的歌词行：直接复用舞台同一套 MetalLyricParser 与 MetalManualGlowResolver，
    /// 彻底消除正则解析偏差，完美支持嵌套 x-bg 和声、带命名空间前缀 TTML 与繁简切换后的行键一致 (F27)
    func currentParsedLyricLineGroups() -> [ManualGlowLineChoice] {
        Self.parseManualGlowLineChoices(
            content: currentLyricContent,
            format: currentLyricFormat,
            scriptMode: chineseScriptMode(for: currentTrack)
        )
    }

    nonisolated static func parseManualGlowLineChoices(
        content: String,
        format: LyricFormat,
        scriptMode: ChineseScriptMode = .original
    ) -> [ManualGlowLineChoice] {
        let trimmedRaw = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else { return [] }

        let parsed: [MetalLyricLine]
        let isTTML = format == .ttml || trimmedRaw.hasPrefix("<?xml") || trimmedRaw.contains("<tt") || content.contains("<p ")
        let isYRC = !isTTML && (format == .yrc || content.range(of: #"(?m)^\[\d+,\d+\]\(\d+,\d+,\d+\)"#, options: .regularExpression) != nil)
        if isTTML {
            parsed = MetalLyricParser.parseTTML(content)
        } else if isYRC {
            parsed = MetalLyricParser.parseYRC(content)
        } else {
            parsed = MetalLyricParser.parseLRC(content)
        }

        // 行键始终锚定原文（与 MetalLyricStageHost.loadTrack 在 applyChineseScript 前构建 glowChoices 严格一致）；
        // 编辑器展示文案始终统一转简体（日文假名自动保护），确保用户切繁体浏览时在手动特效里搜简体/填简体始终清晰可用
        let _ = scriptMode
        let orderedOriginal = MetalManualGlowResolver.orderedLineChoices(from: parsed)
        return orderedOriginal.map { item in
            let simplifiedDisplay = NativeLyricsCrypto.convertChineseScript(
                item.choice.text,
                mode: .simplified,
                protectJapanese: true
            )
            return ManualGlowLineChoice(
                lineKey: item.key,
                displayText: simplifiedDisplay.isEmpty ? item.choice.text : simplifiedDisplay,
                count: item.choice.occurrences.count
            )
        }
    }


    func pushTrackToStage(
        track: TrackItem,
        format: LyricFormat,
        content: String,
        translation: String?,
        coverDataUrl: String?
    ) {
        refreshDetectedChineseScript(
            track: track,
            format: format,
            content: content,
            translation: translation
        )
        let scriptMode = chineseScriptMode(for: track)
        stage.loadTrack(
            id: track.id,
            title: displayTitle(for: track),
            artist: displayArtist(for: track),
            album: NativeLyricsCrypto.convertChineseScript(track.album, mode: scriptMode, protectJapanese: true),
            durationSec: max(1, track.durationSec),
            coverDataUrl: coverDataUrl,
            lyricFormat: format,
            lyricContent: content,
            translationLrc: translation,
            manualGlowTrackKey: track.manualGlowTrackKey,
            chineseScriptMode: scriptMode
        )
    }

    func sendClockSnapshotToStage(
        discontinuity: Bool,
        explicitPos: Double? = nil,
        explicitAdvancing: Bool? = nil,
        wakeInteractiveFrameRate: Bool = false
    ) {
        guard let track = currentTrack else { return }
        let livePos = explicitPos ?? audio.livePlaybackTimeSec()
        let advancing = explicitAdvancing ?? audio.isClockAdvancing
        let dur = max(1, audio.durationSec > 0 ? audio.durationSec : durationSec)
        timelineSeq += 1
        lastCalibrationSentAt = CACurrentMediaTime()
        stage.syncClock(
            trackKey: track.id,
            positionSec: livePos,
            durationSec: dur,
            isPlaying: advancing,
            timelineSeq: timelineSeq,
            positionCalibrated: true,
            discontinuity: discontinuity,
            wakeInteractiveFrameRate: wakeInteractiveFrameRate
        )
    }


    func serializedManualGlowDictionary() -> [String: [[String: String]]] {
        var out: [String: [[String: String]]] = [:]
        for (k, marks) in manualGlowBackup {
            var deduped: [ManualGlowMark] = []
            for raw in marks {
                guard let normalized = Self.normalizeManualGlowMark(raw) else { continue }
                if !deduped.contains(normalized) {
                    deduped.append(normalized)
                }
            }
            out[k] = deduped.map { ["lineKey": $0.lineKey, "phrase": $0.phrase] }
        }
        return out
    }

    func pushManualGlowBackupToStage() {
        stage.updateManualGlowMarks(manualGlowBackup)
        stage.updateOptions(["manualGlowBackup": serializedManualGlowDictionary()])
    }

}
