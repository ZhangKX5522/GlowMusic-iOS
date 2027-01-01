import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 播放器设置页：按使用频率分层排列（账号与音源 → 音质与下载 → 缓存 → 歌词与显示 → 备份与连接）
struct SettingsSheetView: View {
    var showsDismissButton: Bool = true

    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.dismiss) private var dismiss

    @State private var bridgeInput: String = ""
    @State private var neteaseCookieInput: String = ""
    @State private var qqCookieInput: String = ""
    @State private var kugouCredInput: String = ""
    @State private var bilibiliCookieInput: String = ""
    @State private var qrImage: UIImage?
    @State private var qrTitle: String = ""
    @State private var qrStatusText: String = ""
    @State private var qrRawUrl: String?
    @State private var showQRSheet: Bool = false
    @State private var qrSavedHint: String?
    @State private var qrPollTask: Task<Void, Never>?
    /// F30: 扫码登录单飞会话令牌，任何切平台/重开/离场立即递增，屏蔽迟到网络回调改写新页面状态
    @State private var qrSessionToken: UInt64 = 0

    @State private var showLibraryImport = false
    @State private var showLibraryExport = false
    @State private var libraryExportDoc: LibraryJSONDocument?
    @State private var showManualGlowImport = false
    @State private var alertMessage: String?

    @State private var artworkCacheCount: Int = 0
    @State private var artworkCacheBytes: Int64 = 0
    @State private var lyricCacheCount: Int = 0
    @State private var lyricCacheBytes: Int64 = 0
    @State private var isLoadingCacheStats: Bool = true

    var body: some View {
        NavigationStack {
            SettingsGroupedListContainer {
                // 1. 账号与音源（最高频置顶）
                Section("账号与音源") {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.accounts.netease.loggedIn ? player.accounts.netease.nickname : "网易云音乐 · 未登录")
                                .font(.headline)
                                .lineLimit(1)
                            Text(player.accounts.netease.loggedIn ? player.accounts.netease.vipLabel : "登录以同步歌单与无损音质")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                GlassCapsuleActionButton(
                                    title: player.accounts.netease.loggedIn ? "扫码" : "扫码登录",
                                    systemImage: "qrcode"
                                ) {
                                    startNeteaseQRLogin()
                                }
                                if player.accounts.netease.loggedIn {
                                    GlassCapsuleActionButton(title: "退出", foreground: .red) {
                                        Task {
                                            await player.logoutNetease()
                                            alertMessage = "已退出网易云音乐账号"
                                        }
                                    }
                                }
                            }
                        }
                        .fixedSize()
                    }

                    HStack(spacing: 8) {
                        #if os(macOS)
                        TextField("", text: $neteaseCookieInput, prompt: Text("粘贴 MUSIC_U Cookie"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        #else
                        TextField("粘贴 MUSIC_U Cookie", text: $neteaseCookieInput)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                        #endif
                        GlassCapsuleActionButton(title: "绑定") {
                            let c = neteaseCookieInput
                            Task {
                                let info = await player.saveNeteaseCookie(c)
                                neteaseCookieInput = ""
                                alertMessage = info.loggedIn ? "网易云登录成功：\(info.nickname)（\(info.vipLabel)）" : info.message
                            }
                        }
                    }

                    if player.accounts.netease.loggedIn {
                        Toggle("点喜欢自动同步到网易云", isOn: Binding(
                            get: { player.favoriteCoordinator.isSyncEnabled(for: .netease) },
                            set: { player.favoriteCoordinator.setSyncEnabled($0, for: .netease) }
                        ))
                    }

                    NavigationLink {
                        SecondaryAudioSourcesSettingsView(
                            qqCookieInput: $qqCookieInput,
                            kugouCredInput: $kugouCredInput,
                            bilibiliCookieInput: $bilibiliCookieInput,
                            alertMessage: $alertMessage,
                            onStartQqQR: { mode in startQqQRLogin(mode: mode) },
                            onStartKugouQR: { startKugouQRLogin() },
                            onStartBilibiliQR: { startBilibiliQRLogin() }
                        )
                    } label: {
                        HStack {
                            Label("其他音源与账号", systemImage: "antenna.radiowaves.left.and.right")
                            Spacer()
                            Text(secondarySourcesStatusSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                // 2. 音质与下载
                Section("音质与下载") {
                    Picker("网易云在线音质", selection: Binding(
                        get: { player.bridgeSettings.neteaseQuality },
                        set: { newVal in
                            player.bridgeSettings.neteaseQuality = newVal
                            player.saveLocalLyricPreferences()
                            Task { await player.updateBridgeSettings(["neteaseQuality": newVal.rawValue]) }
                        }
                    )) {
                        ForEach(NetEaseQuality.allCases) { q in
                            Text(q.label).tag(q)
                        }
                    }

                    Picker("音乐下载音质", selection: Binding(
                        get: { downloads.settings.musicQuality },
                        set: { q in
                            var s = downloads.settings
                            s.musicQuality = q
                            downloads.updateSettings(s)
                        }
                    )) {
                        ForEach(NetEaseQuality.allCases) { q in
                            Text(q.label).tag(q)
                        }
                    }

                    Picker("播客下载音质", selection: Binding(
                        get: { downloads.settings.podcastQuality },
                        set: { q in
                            var s = downloads.settings
                            s.podcastQuality = q
                            downloads.updateSettings(s)
                        }
                    )) {
                        Text(NetEaseQuality.standard.label).tag(NetEaseQuality.standard)
                        Text(NetEaseQuality.exhigh.label).tag(NetEaseQuality.exhigh)
                    }

                    #if os(iOS)
                    Toggle("仅在 Wi-Fi 下下载", isOn: Binding(
                        get: { downloads.settings.wifiOnly },
                        set: { v in
                            var s = downloads.settings
                            s.wifiOnly = v
                            downloads.updateSettings(s)
                        }
                    ))
                    #endif

                    Stepper(
                        "同时下载任务数：\(downloads.settings.maxConcurrentDownloads)",
                        value: Binding(
                            get: { downloads.settings.maxConcurrentDownloads },
                            set: { v in
                                var s = downloads.settings
                                s.maxConcurrentDownloads = v
                                downloads.updateSettings(s)
                            }
                        ),
                        in: 1...3
                    )

                    Toggle("下载时缓存歌词", isOn: Binding(
                        get: { downloads.settings.cacheLyricsWithAudio },
                        set: { v in
                            var s = downloads.settings
                            s.cacheLyricsWithAudio = v
                            downloads.updateSettings(s)
                        }
                    ))
                }

                // 3. 封面与歌词缓存
                Section("封面与歌词缓存") {
                    Picker("缓存上限", selection: Binding(
                        get: { player.mediaCacheLimit },
                        set: { newLimit in
                            player.setMediaCacheLimit(newLimit)
                            Task {
                                try? await Task.sleep(for: .milliseconds(250))
                                await refreshMediaCacheStats()
                            }
                        }
                    )) {
                        ForEach(MediaCacheLimitOption.allCases) { opt in
                            Text(opt.label).tag(opt)
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("封面缓存")
                                .font(.subheadline)
                            Text(isLoadingCacheStats ? "统计中..." : "\(artworkCacheCount) 张 · \(formatCacheBytes(artworkCacheBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        GlassCapsuleActionButton(title: "清理", systemImage: "trash", foreground: .red) {
                            Task {
                                await ArtworkCacheActor.shared.clearRemoteDiskCache()
                                await refreshMediaCacheStats()
                                alertMessage = "已清空本地封面缓存"
                            }
                        }
                        .disabled(artworkCacheBytes == 0)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("歌词缓存")
                                .font(.subheadline)
                            Text(isLoadingCacheStats ? "统计中..." : "\(lyricCacheCount) 首 · \(formatCacheBytes(lyricCacheBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        GlassCapsuleActionButton(title: "清理", systemImage: "trash", foreground: .red) {
                            Task {
                                await NativeLyricsService.shared.clearDiskCache(includeIndexes: false)
                                await refreshMediaCacheStats()
                                alertMessage = "已清空本地歌词缓存"
                            }
                        }
                        .disabled(lyricCacheBytes == 0)
                    }
                }

                // 4. 歌词与显示（低频渲染与搜词配置收进二级页）
                Section("歌词与显示") {
                    #if os(macOS)
                    Picker("逐字歌词字号", selection: Binding(
                        get: { player.macLyricFontSize },
                        set: { player.setMacLyricFontSize($0) }
                    )) {
                        ForEach(MacLyricFontSize.allCases) { size in
                            Text(size.label).tag(size)
                        }
                    }

                    Toggle("显示菜单栏迷你播控", isOn: Binding(
                        get: { player.showMacMenuBarPlayer },
                        set: { player.setShowMacMenuBarPlayer($0) }
                    ))
                    #endif

                    NavigationLink {
                        LyricsAndDisplaySettingsView()
                    } label: {
                        HStack {
                            Label("歌词与渲染设置", systemImage: "text.quote")
                            Spacer()
                            Text(player.stageRendererBackend.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    NavigationLink {
                        TuningView(embeddedInSettings: true) {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(240))
                                player.showLyrics = true
                                withAnimation(.spring(response: 0.48, dampingFraction: 0.86)) {
                                    player.isPlayerExpanded = true
                                }
                            }
                        }
                    } label: {
                        Label("歌词动效与渲染调试", systemImage: "slider.horizontal.3")
                    }
                }

                // 5. 备份与连接
                Section("备份与连接") {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            GlassCapsuleActionButton(title: "导入收藏备份", systemImage: "square.and.arrow.down", fullWidth: true) {
                                showLibraryImport = true
                            }
                            GlassCapsuleActionButton(title: "导出收藏备份", systemImage: "square.and.arrow.up", fullWidth: true) {
                                if let data = try? library.exportBackupData() {
                                    libraryExportDoc = LibraryJSONDocument(data: data)
                                    showLibraryExport = true
                                }
                            }
                        }
                    }

                    GlassCapsuleActionButton(
                        title: "导入手动歌词特效 (.json)",
                        systemImage: "sparkles",
                        fullWidth: true
                    ) {
                        showManualGlowImport = true
                    }

                    NavigationLink {
                        BridgeConnectionSettingsView(
                            bridgeInput: $bridgeInput,
                            alertMessage: $alertMessage
                        )
                    } label: {
                        HStack {
                            Label("电脑桥接服务", systemImage: "desktopcomputer")
                            Spacer()
                            Text(player.bridgeOnline ? "已连接" : "未连接")
                                .font(.caption)
                                .foregroundStyle(player.bridgeOnline ? .green : .secondary)
                                .lineLimit(1)
                        }
                    }
                }

                if let alertMessage {
                    Section {
                        Label(alertMessage, systemImage: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    #if os(macOS)
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            cancelQR()
                            dismiss()
                        }
                    }
                    #else
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            cancelQR()
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                        }
                        .accessibilityLabel("关闭")
                    }
                    #endif
                }
            }
            .onAppear {
                bridgeInput = player.bridgeBaseURL
                Task { await refreshMediaCacheStats() }
            }
            .onDisappear {
                cancelQR()
            }
            .fileImporter(isPresented: $showLibraryImport, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       let stats = try? library.importBackupData(data, replace: false) {
                        alertMessage = "导入成功：新增 \(stats.addedFavorites) 首收藏，\(stats.addedRecent) 条历史"
                    } else {
                        alertMessage = "导入失败：JSON 格式不匹配"
                    }
                }
            }
            .fileExporter(
                isPresented: $showLibraryExport,
                document: libraryExportDoc,
                contentType: .json,
                defaultFilename: "lumia-library-backup"
            ) { result in
                if case .success = result {
                    alertMessage = "资料库备份导出成功"
                }
            }
            .fileImporter(isPresented: $showManualGlowImport, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       let added = try? player.importManualGlowJSON(data) {
                        alertMessage = "已导入 \(added) 条手动长音光效标记"
                    } else {
                        alertMessage = "手动特效备份 JSON 解析失败"
                    }
                }
            }
            .sheet(isPresented: $showQRSheet, onDismiss: {
                cancelQR()
            }) {
                qrLoginSheetContent
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    #if os(macOS)
                    .frame(minWidth: 380, idealWidth: 420, minHeight: 420, idealHeight: 460)
                    #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 540, idealHeight: 680)
        #endif
    }

    private var qrLoginSheetContent: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let img = qrImage {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 210, height: 210)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.white)
                                .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
                        )
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("正在获取二维码...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 210, height: 210)
                }

                Text(qrStatusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)

                if let qrSavedHint {
                    Text(qrSavedHint)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                if let img = qrImage {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            GlassCapsuleActionButton(title: "保存二维码", systemImage: "square.and.arrow.down", tint: .accentColor, prominent: true) {
                                if LumiaPlatform.saveImage(img, suggestedName: "Lumia-QR.png") {
                                    #if os(iOS)
                                    qrSavedHint = "已保存到相册"
                                    #else
                                    qrSavedHint = "二维码已保存"
                                    #endif
                                }
                            }
                            if let rawUrl = qrRawUrl, !rawUrl.isEmpty {
                                GlassCapsuleActionButton(title: "复制链接", systemImage: "doc.on.doc") {
                                    LumiaPlatform.copyToPasteboard(rawUrl)
                                    qrSavedHint = "登录链接已复制"
                                }
                            }
                        }
                    }
                }

                Spacer()
            }
            .padding(.top, 20)
            .navigationTitle(qrTitle.isEmpty ? "扫码登录" : qrTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        showQRSheet = false
                    }
                }
                #else
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showQRSheet = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                    }
                    .accessibilityLabel("关闭")
                }
                #endif
            }
        }
    }

    private func refreshMediaCacheStats() async {
        async let artStats = ArtworkCacheActor.shared.diskCacheStatistics()
        async let lyrStats = NativeLyricsService.shared.cacheStatistics()
        let (art, lyr) = await (artStats, lyrStats)
        artworkCacheCount = art.imageCount
        artworkCacheBytes = art.totalBytes
        lyricCacheCount = lyr.lyricCount
        lyricCacheBytes = lyr.totalBytes
        isLoadingCacheStats = false
    }

    private func formatCacheBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func startNeteaseQRLogin() {
        cancelQR()
        let token = qrSessionToken
        qrTitle = "网易云音乐扫码"
        qrStatusText = "正在生成二维码..."
        qrSavedHint = nil
        qrRawUrl = nil
        showQRSheet = true
        qrPollTask = Task {
            do {
                let start = try await player.startNeteaseQR()
                guard !Task.isCancelled, qrSessionToken == token else { return }
                guard start.ok, let key = start.unikey, let dataUrl = start.qrDataUrl,
                      let img = decodeBase64Image(dataUrl) else {
                    qrStatusText = start.error ?? "生成二维码失败"
                    return
                }
                qrImage = img
                qrRawUrl = start.qrUrl
                qrStatusText = start.message ?? "请使用网易云音乐 App 扫码登录"
                for _ in 0..<120 {
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    guard let poll = try? await player.pollNeteaseQR(key: key) else { continue }
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    qrStatusText = poll.message ?? "等待扫码..."
                    if poll.code == 800 { return }
                    if poll.loggedIn == true {
                        showQRSheet = false
                        alertMessage = "网易云账号扫码登录成功"
                        return
                    }
                }
                if !Task.isCancelled && qrSessionToken == token {
                    qrStatusText = "二维码已超时，请重新生成"
                }
            } catch {
                guard !Task.isCancelled, qrSessionToken == token else { return }
                qrStatusText = "获取二维码失败：\(error.localizedDescription)"
            }
        }
    }

    private func startQqQRLogin(mode: String) {
        cancelQR()
        let token = qrSessionToken
        qrTitle = mode == "wx" ? "微信扫码登录 QQ 音乐" : "手机 QQ 扫码登录 QQ 音乐"
        qrStatusText = "正在生成二维码..."
        qrSavedHint = nil
        qrRawUrl = nil
        showQRSheet = true
        qrPollTask = Task {
            do {
                let start = try await player.startQqQR(mode: mode)
                guard !Task.isCancelled, qrSessionToken == token else { return }
                guard start.ok, let key = start.key, let dataUrl = start.qrDataUrl,
                      let img = decodeBase64Image(dataUrl) else {
                    qrStatusText = start.error ?? "生成二维码失败"
                    return
                }
                qrImage = img
                qrStatusText = start.message ?? (mode == "wx" ? "请用微信扫码" : "请用手机 QQ 扫码")
                for _ in 0..<120 {
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    guard let poll = try? await player.pollQqQR(key: key) else { continue }
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    qrStatusText = poll.message ?? "等待确认..."
                    if poll.code == 800 { return }
                    if poll.loggedIn == true {
                        showQRSheet = false
                        alertMessage = "QQ 音乐账号扫码登录成功"
                        return
                    }
                }
                if !Task.isCancelled && qrSessionToken == token {
                    qrStatusText = "二维码已超时，请重新生成"
                }
            } catch {
                guard !Task.isCancelled, qrSessionToken == token else { return }
                qrStatusText = "获取二维码失败：\(error.localizedDescription)"
            }
        }
    }

    private func startKugouQRLogin() {
        cancelQR()
        let token = qrSessionToken
        qrTitle = "酷狗概念版扫码"
        qrStatusText = "正在生成二维码..."
        qrSavedHint = nil
        qrRawUrl = nil
        showQRSheet = true
        qrPollTask = Task {
            do {
                let start = try await player.startKugouQR()
                guard !Task.isCancelled, qrSessionToken == token else { return }
                guard start.ok, let key = start.key, let dataUrl = start.qrDataUrl,
                      let img = decodeBase64Image(dataUrl) else {
                    qrStatusText = start.error ?? "生成二维码失败"
                    return
                }
                qrImage = img
                qrRawUrl = start.qrUrl
                qrStatusText = start.message ?? "请使用酷狗概念版 App 扫码登录"
                for _ in 0..<120 {
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    guard let poll = try? await player.pollKugouQR(key: key) else { continue }
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    qrStatusText = poll.message ?? "等待扫码..."
                    if poll.code == 800 { return }
                    if poll.loggedIn == true {
                        showQRSheet = false
                        alertMessage = "酷狗概念版扫码登录成功"
                        return
                    }
                }
                if !Task.isCancelled && qrSessionToken == token {
                    qrStatusText = "二维码已超时，请重新生成"
                }
            } catch {
                guard !Task.isCancelled, qrSessionToken == token else { return }
                qrStatusText = "获取二维码失败：\(error.localizedDescription)"
            }
        }
    }

    private func startBilibiliQRLogin() {
        cancelQR()
        let token = qrSessionToken
        qrTitle = "哔哩哔哩 App 扫码"
        qrStatusText = "正在生成二维码..."
        qrSavedHint = nil
        qrRawUrl = nil
        showQRSheet = true
        qrPollTask = Task {
            do {
                let start = try await player.startBilibiliQR()
                guard !Task.isCancelled, qrSessionToken == token else { return }
                guard start.ok, let key = start.key, let dataUrl = start.qrDataUrl,
                      let img = decodeBase64Image(dataUrl) else {
                    qrStatusText = start.error ?? "生成二维码失败"
                    return
                }
                qrImage = img
                qrRawUrl = start.qrUrl
                qrStatusText = start.message ?? "请使用哔哩哔哩 App 扫码登录"
                for _ in 0..<120 {
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    guard let poll = try? await player.pollBilibiliQR(key: key) else { continue }
                    guard !Task.isCancelled, qrSessionToken == token else { return }
                    qrStatusText = poll.message ?? "等待扫码..."
                    if poll.code == 800 { return }
                    if poll.loggedIn == true {
                        showQRSheet = false
                        alertMessage = "哔哩哔哩账号扫码登录成功"
                        return
                    }
                }
                if !Task.isCancelled && qrSessionToken == token {
                    qrStatusText = "二维码已超时，请重新生成"
                }
            } catch {
                guard !Task.isCancelled, qrSessionToken == token else { return }
                qrStatusText = "获取二维码失败：\(error.localizedDescription)"
            }
        }
    }

    private func cancelQR() {
        qrSessionToken &+= 1
        qrPollTask?.cancel()
        qrPollTask = nil
        qrImage = nil
        qrRawUrl = nil
        qrSavedHint = nil
        qrStatusText = ""
    }

    private var secondarySourcesStatusSummary: String {
        var enabled: [String] = []
        if player.sourcePolicy.enableBilibili { enabled.append("B站") }
        if player.sourcePolicy.enableQQMusic { enabled.append("QQ") }
        if player.sourcePolicy.enableKugou { enabled.append("酷狗") }
        if player.sourcePolicy.enableAppleMusicSearch { enabled.append("Apple") }
        return enabled.isEmpty ? "已关闭" : enabled.joined(separator: " / ")
    }

    private func decodeBase64Image(_ dataUrl: String) -> UIImage? {
        guard let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let b64 = String(dataUrl[dataUrl.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }
}

/// 跨平台分组设置容器：macOS 原生使用 Grouped Form 卡片，iOS 保持原生 InsetGrouped List
private struct SettingsGroupedListContainer<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        Form {
            content()
        }
        .formStyle(.grouped)
        #else
        List {
            content()
        }
        .listStyle(.insetGrouped)
        #endif
    }
}

/// 歌词与渲染设置二级页（收敛低频高级渲染、搜词与交互配置）
private struct LyricsAndDisplaySettingsView: View {
    @Environment(PlayerStore.self) private var player

    var body: some View {
        SettingsGroupedListContainer {
            Section("歌词匹配") {
                Picker("默认逐字词源", selection: Binding(
                    get: { player.bridgeSettings.lyricSourcePref },
                    set: { newVal in
                        player.bridgeSettings.lyricSourcePref = newVal
                        player.saveLocalLyricPreferences()
                        Task { await player.updateBridgeSettings(["lyricSourcePref": newVal.rawValue]) }
                    }
                )) {
                    ForEach(LyricSourcePref.allCases) { pref in
                        Text(pref.label).tag(pref)
                    }
                }

                Toggle("全平台歌词竞速", isOn: Binding(
                    get: { player.sourcePolicy.enableMultiPlatformLyricRacing },
                    set: { newVal in
                        var updated = player.sourcePolicy
                        updated.enableMultiPlatformLyricRacing = newVal
                        player.updateSourcePolicy(updated)
                    }
                ))

                Toggle("自动补全中文翻译", isOn: Binding(
                    get: { player.bridgeSettings.autoBackfillTranslation },
                    set: { newVal in
                        player.bridgeSettings.autoBackfillTranslation = newVal
                        player.saveLocalLyricPreferences()
                        Task { await player.updateBridgeSettings(["autoBackfillTranslation": newVal]) }
                    }
                ))

                Picker("搜词引擎", selection: Binding(
                    get: { player.lyricEngineMode },
                    set: { player.setLyricEngineMode($0) }
                )) {
                    ForEach(LyricEngineMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Picker("Apple Music 地区", selection: Binding(
                    get: { player.bridgeSettings.storefront },
                    set: { newVal in
                        player.bridgeSettings.storefront = newVal
                        player.saveLocalLyricPreferences()
                        Task { await player.updateBridgeSettings(["storefront": newVal.rawValue]) }
                    }
                )) {
                    ForEach(StorefrontCode.allCases) { sf in
                        Text(sf.label).tag(sf)
                    }
                }
            }

            Section("舞台与交互") {
                #if os(macOS)
                Picker("逐字歌词字号", selection: Binding(
                    get: { player.macLyricFontSize },
                    set: { player.setMacLyricFontSize($0) }
                )) {
                    ForEach(MacLyricFontSize.allCases) { size in
                        Text(size.label).tag(size)
                    }
                }
                #endif

                Picker("渲染引擎", selection: Binding(
                    get: { player.stageRendererBackend },
                    set: { player.setStageRendererBackend($0) }
                )) {
                    ForEach(StageRendererBackend.allCases) { backend in
                        Text(backend.label).tag(backend)
                    }
                }

                Picker("渲染模式", selection: Binding(
                    get: { player.stageRenderProfile },
                    set: { player.setStageRenderProfile($0) }
                )) {
                    ForEach(StageRenderProfile.allCases) { profile in
                        Text(profile.label).tag(profile)
                    }
                }

                #if os(macOS)
                Toggle("看歌词时防止显示器休眠", isOn: Binding(
                    get: { player.keepScreenAwakeOnLyrics },
                    set: { player.setKeepScreenAwakeOnLyrics($0) }
                ))
                #else
                Toggle("看歌词时屏幕常亮", isOn: Binding(
                    get: { player.keepScreenAwakeOnLyrics },
                    set: { player.setKeepScreenAwakeOnLyrics($0) }
                ))

                Picker("触感反馈", selection: Binding(
                    get: { HapticsManager.shared.mode },
                    set: { newMode in
                        HapticsManager.shared.mode = newMode
                        if newMode != .off {
                            HapticsManager.shared.toggleSwitch()
                        }
                    }
                )) {
                    ForEach(HapticFeedbackMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                #endif
            }
        }
        .navigationTitle("歌词与渲染设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 电脑桥接服务二级配置页
private struct BridgeConnectionSettingsView: View {
    @Environment(PlayerStore.self) private var player

    @Binding var bridgeInput: String
    @Binding var alertMessage: String?

    var body: some View {
        SettingsGroupedListContainer {
            Section("连接状态") {
                HStack {
                    Label(
                        player.bridgeOnline ? "已连接 Bridge" : "未连接",
                        systemImage: player.bridgeOnline ? "checkmark.circle.fill" : "desktopcomputer"
                    )
                    .foregroundStyle(player.bridgeOnline ? .green : .secondary)
                    Spacer()
                    GlassCapsuleActionButton(title: "检测", systemImage: "arrow.clockwise") {
                        Task { await player.bootstrap() }
                    }
                }

                TextField("http://192.168.x.x:5174", text: $bridgeInput)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                GlassCapsuleActionButton(
                    title: "保存并重新连接",
                    systemImage: "network",
                    tint: .accentColor,
                    prominent: true,
                    fullWidth: true
                ) {
                    player.setBridgeBaseURL(bridgeInput)
                    alertMessage = "已更新 Bridge 地址并重新检测连接"
                }
            }

            if player.bridgeOnline {
                Section("桌面端模式") {
                    Picker("默认播放模式", selection: Binding(
                        get: { player.bridgeSettings.activeBackend },
                        set: { newVal in
                            player.bridgeSettings.activeBackend = newVal
                            Task { await player.updateBridgeSettings(["activeBackend": newVal.rawValue]) }
                        }
                    )) {
                        ForEach(MusicBackend.allCases) { b in
                            Text(b.displayName).tag(b)
                        }
                    }
                }
            }
        }
        .navigationTitle("电脑桥接服务")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 扩展音源二级管理页：默认关闭 哔哩哔哩 / QQ / 酷狗 / Apple Music，按需开启
private struct SecondaryAudioSourcesSettingsView: View {
    @Environment(PlayerStore.self) private var player

    @Binding var qqCookieInput: String
    @Binding var kugouCredInput: String
    @Binding var bilibiliCookieInput: String
    @Binding var alertMessage: String?

    let onStartQqQR: (String) -> Void
    let onStartKugouQR: () -> Void
    let onStartBilibiliQR: () -> Void

    var body: some View {
        SettingsGroupedListContainer {
            Section("音源开关") {
                Toggle("哔哩哔哩", isOn: Binding(
                    get: { player.sourcePolicy.enableBilibili },
                    set: { newVal in
                        var updated = player.sourcePolicy
                        updated.enableBilibili = newVal
                        player.updateSourcePolicy(updated)
                    }
                ))

                Toggle("QQ 音乐", isOn: Binding(
                    get: { player.sourcePolicy.enableQQMusic },
                    set: { newVal in
                        var updated = player.sourcePolicy
                        updated.enableQQMusic = newVal
                        player.updateSourcePolicy(updated)
                    }
                ))

                Toggle("酷狗概念版", isOn: Binding(
                    get: { player.sourcePolicy.enableKugou },
                    set: { newVal in
                        var updated = player.sourcePolicy
                        updated.enableKugou = newVal
                        player.updateSourcePolicy(updated)
                    }
                ))

                Toggle("Apple Music 搜索", isOn: Binding(
                    get: { player.sourcePolicy.enableAppleMusicSearch },
                    set: { newVal in
                        var updated = player.sourcePolicy
                        updated.enableAppleMusicSearch = newVal
                        player.updateSourcePolicy(updated)
                    }
                ))
            }

            if player.sourcePolicy.enableBilibili {
                Section("哔哩哔哩") {
                    Picker("首选音质", selection: Binding(
                        get: { player.bilibiliQuality },
                        set: { newVal in
                            player.bilibiliQuality = newVal
                            player.saveLocalLyricPreferences()
                        }
                    )) {
                        ForEach(BilibiliQuality.allCases) { q in
                            Text(q.label).tag(q)
                        }
                    }

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.accounts.bilibili.loggedIn ? player.accounts.bilibili.nickname : "未登录")
                                .font(.headline)
                                .lineLimit(1)
                            Text(player.accounts.bilibili.loggedIn ? player.accounts.bilibili.vipLabel : player.accounts.bilibili.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                GlassCapsuleActionButton(
                                    title: player.accounts.bilibili.loggedIn ? "扫码" : "扫码登录",
                                    systemImage: "qrcode"
                                ) {
                                    onStartBilibiliQR()
                                }
                                if player.accounts.bilibili.loggedIn {
                                    GlassCapsuleActionButton(title: "退出", foreground: .red) {
                                        Task {
                                            await player.logoutBilibili()
                                            alertMessage = "已退出哔哩哔哩账号"
                                        }
                                    }
                                }
                            }
                        }
                        .fixedSize()
                    }

                    HStack(spacing: 8) {
                        #if os(macOS)
                        TextField("", text: $bilibiliCookieInput, prompt: Text("粘贴 SESSDATA Cookie"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        #else
                        TextField("粘贴 SESSDATA Cookie", text: $bilibiliCookieInput)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                        #endif
                        GlassCapsuleActionButton(title: "绑定") {
                            let c = bilibiliCookieInput
                            Task {
                                let info = await player.saveBilibiliCookie(c)
                                bilibiliCookieInput = ""
                                alertMessage = info.loggedIn ? "哔哩哔哩登录成功：\(info.nickname)" : info.message
                            }
                        }
                    }
                }
            }

            if player.sourcePolicy.enableQQMusic {
                Section("QQ 音乐") {
                    Picker("首选音质", selection: Binding(
                        get: { player.bridgeSettings.qqQuality },
                        set: { newVal in
                            player.bridgeSettings.qqQuality = newVal
                            player.saveLocalLyricPreferences()
                            Task { await player.updateBridgeSettings(["qqQuality": newVal.rawValue]) }
                        }
                    )) {
                        ForEach(QQQuality.allCases) { q in
                            Text(q.label).tag(q)
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.accounts.qq.loggedIn ? player.accounts.qq.nickname : "未登录")
                                .font(.headline)
                            Text(player.accounts.qq.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if player.accounts.qq.loggedIn {
                            GlassCapsuleActionButton(title: "退出", foreground: .red) {
                                Task {
                                    await player.logoutQq()
                                    alertMessage = "已退出 QQ 音乐账号"
                                }
                            }
                        }
                    }

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            GlassCapsuleActionButton(title: "手机 QQ 扫码", systemImage: "qrcode", fullWidth: true) {
                                onStartQqQR("qq")
                            }
                            GlassCapsuleActionButton(title: "微信扫码", systemImage: "qrcode.viewfinder", fullWidth: true) {
                                onStartQqQR("wx")
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        #if os(macOS)
                        TextField("", text: $qqCookieInput, prompt: Text("粘贴 QQ 音乐 Cookie"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        #else
                        TextField("粘贴 QQ 音乐 Cookie", text: $qqCookieInput)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                        #endif
                        GlassCapsuleActionButton(title: "绑定") {
                            let c = qqCookieInput
                            Task {
                                let info = await player.saveQqCookie(c)
                                qqCookieInput = ""
                                alertMessage = info.loggedIn ? "QQ 音乐登录成功：\(info.nickname)" : info.message
                            }
                        }
                    }

                    if player.accounts.qq.loggedIn {
                        Toggle("点喜欢自动同步到 QQ 音乐", isOn: Binding(
                            get: { player.favoriteCoordinator.isSyncEnabled(for: .qq) },
                            set: { player.favoriteCoordinator.setSyncEnabled($0, for: .qq) }
                        ))
                    }
                }
            }

            if player.sourcePolicy.enableKugou {
                Section("酷狗概念版") {
                    Picker("首选音质", selection: Binding(
                        get: { player.kugouQuality },
                        set: { newVal in
                            player.kugouQuality = newVal
                            player.saveLocalLyricPreferences()
                        }
                    )) {
                        ForEach(KugouQuality.allCases) { q in
                            Text(q.label).tag(q)
                        }
                    }

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.accounts.kugou.loggedIn ? player.accounts.kugou.nickname : "未登录")
                                .font(.headline)
                                .lineLimit(1)
                            Text(player.accounts.kugou.loggedIn ? player.accounts.kugou.vipLabel : player.accounts.kugou.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                GlassCapsuleActionButton(
                                    title: player.accounts.kugou.loggedIn ? "扫码" : "扫码登录",
                                    systemImage: "qrcode"
                                ) {
                                    onStartKugouQR()
                                }
                                if player.accounts.kugou.loggedIn {
                                    GlassCapsuleActionButton(title: "退出", foreground: .red) {
                                        Task {
                                            await player.logoutKugou()
                                            alertMessage = "已退出酷狗概念版账号"
                                        }
                                    }
                                }
                            }
                        }
                        .fixedSize()
                    }

                    HStack(spacing: 8) {
                        #if os(macOS)
                        TextField("", text: $kugouCredInput, prompt: Text("粘贴 token=...; userid=..."))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        #else
                        TextField("粘贴 token=...; userid=...", text: $kugouCredInput)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                        #endif
                        GlassCapsuleActionButton(title: "绑定") {
                            let c = kugouCredInput
                            Task {
                                let info = await player.saveKugouCredentials(c)
                                kugouCredInput = ""
                                alertMessage = info.loggedIn ? "酷狗概念版登录成功：\(info.nickname)" : info.message
                            }
                        }
                    }

                    if player.accounts.kugou.loggedIn {
                        Toggle("点喜欢自动同步到酷狗", isOn: Binding(
                            get: { player.favoriteCoordinator.isSyncEnabled(for: .kugou) },
                            set: { player.favoriteCoordinator.setSyncEnabled($0, for: .kugou) }
                        ))
                    }
                }
            }
        }
        .navigationTitle("其他音源与账号")
        .navigationBarTitleDisplayMode(.inline)
    }
}
