import SwiftUI

/// 网易云播客节目详情页：
/// - 展示播客封面、主播、订阅数、简介展开、订阅开关（已登录网易云时同步）
/// - 支持剧集分页加载、正序/倒序切换（`asc`）、一键存为独立播客播放列表、单集添加到播放列表
/// - 预留并集成批量勾选操作栏（Phase 4 直接接入批量下载）
struct PodcastDetailView: View {
    let radioId: String
    var initialShow: PodcastShow? = nil

    @Environment(PlayerStore.self) private var player
    @Environment(PlaylistStore.self) private var playlists
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var show: PodcastShow?
    @State private var episodes: [TrackItem] = []
    @State private var totalCount: Int = 0
    @State private var hasMore: Bool = false
    @State private var ascending: Bool = false
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String? = nil
    @State private var isDescExpanded: Bool = false
    @State private var isSubscribing: Bool = false
    @State private var isBatchSelecting: Bool = false
    @State private var selectedEpisodeKeys: Set<String> = []

    @State private var addToPlaylistTracks: [TrackItem]? = nil
    @State private var addToPlaylistSuggestedName: String = ""
    @State private var inspectingEpisode: TrackItem? = nil

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var activeShow: PodcastShow? {
        show ?? initialShow
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                headerSection

                if isLoading && episodes.isEmpty {
                    ProgressView("正在加载播客剧集...")
                        .padding(.top, 32)
                } else if let errorMessage, episodes.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        GlassCapsuleActionButton(title: "重新加载", systemImage: "arrow.clockwise") {
                            Task { await loadInitial(force: true) }
                        }
                    }
                    .padding(.top, 28)
                } else if !episodes.isEmpty {
                    episodesControlBar
                    LazyVStack(spacing: 0) {
                        ForEach(Array(episodes.enumerated()), id: \.element.id) { idx, episode in
                            episodeRow(episode: episode, index: idx)
                            if idx < episodes.count - 1 {
                                Divider().padding(.leading, isRegularWidth ? 28 : 16)
                            }
                        }

                        if hasMore {
                            HStack {
                                Spacer()
                                if isLoadingMore {
                                    ProgressView("正在加载更多期...")
                                } else {
                                    GlassCapsuleActionButton(title: "加载更多（\(episodes.count)/\(max(totalCount, episodes.count))）", systemImage: "chevron.down") {
                                        Task { await loadMore() }
                                    }
                                }
                                Spacer()
                            }
                            .padding(.vertical, 16)
                        }
                    }
                } else {
                    Text("该播客暂无公开声音节目")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 28)
                }
            }
            .frame(maxWidth: isRegularWidth ? 1040 : .infinity)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 120)
        }
        .navigationTitle(activeShow?.name ?? "播客")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !episodes.isEmpty {
                    Menu {
                        Button("批量下载最新 5 期", systemImage: "arrow.down.circle") {
                            player.enqueueBatchDownload(Array(episodes.prefix(5)), sourceGroupTitle: activeShow?.name)
                        }
                        Button("批量下载最新 10 期", systemImage: "arrow.down.circle") {
                            player.enqueueBatchDownload(Array(episodes.prefix(10)), sourceGroupTitle: activeShow?.name)
                        }
                        Button("下载已加载全部 (\(episodes.count) 期)", systemImage: "arrow.down.to.line") {
                            player.enqueueBatchDownload(episodes, sourceGroupTitle: activeShow?.name)
                        }
                        Divider()
                        Button(isBatchSelecting ? "退出勾选模式" : "自由勾选批量下载", systemImage: "checklist") {
                            withAnimation {
                                isBatchSelecting.toggle()
                                if !isBatchSelecting { selectedEpisodeKeys.removeAll() }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                    }
                    .accessibilityLabel("批量下载播客")

                    Button {
                        addToPlaylistSuggestedName = activeShow?.name ?? "播客播放列表"
                        addToPlaylistTracks = episodes
                    } label: {
                        Image(systemName: "text.badge.plus")
                    }
                    .accessibilityLabel("整档存为播放列表")
                }
            }
        }
        .refreshable {
            await loadInitial(force: true)
        }
        .task(id: radioId) {
            await loadInitial(force: false)
        }
        .sheet(isPresented: Binding(
            get: { addToPlaylistTracks != nil },
            set: { if !$0 { addToPlaylistTracks = nil } }
        )) {
            if let items = addToPlaylistTracks {
                AddToPlaylistSheet(
                    tracks: items,
                    suggestedPlaylistName: addToPlaylistSuggestedName,
                    suggestedKind: .podcast
                )
            }
        }
        .sheet(item: $inspectingEpisode) { ep in
            PodcastEpisodeNotesSheet(episode: ep)
        }
    }

    @ViewBuilder
    private var headerSection: some View {
        let s = activeShow
        let cover = s?.coverUrl ?? episodes.first?.artworkUrl ?? ""
        let title = s?.name ?? "网易云播客"
        let host = s?.hostName ?? episodes.first?.artist ?? ""
        let desc = s?.description ?? ""

        VStack(spacing: 14) {
            ArtworkImageView(
                urlString: cover,
                cornerRadius: 18,
                bridgeBaseURL: player.bridgeBaseURL,
                maxPixelSize: 640
            )
            .frame(width: isRegularWidth ? 210 : 186, height: isRegularWidth ? 210 : 186)
            .shadow(color: .black.opacity(0.20), radius: 18, y: 8)

            VStack(spacing: 5) {
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    if !host.isEmpty {
                        Text(host)
                    }
                    if let cat = s?.category, !cat.isEmpty {
                        Text("·")
                        Text(cat)
                    }
                    if let subText = s?.formattedSubCount, !subText.isEmpty {
                        Text("·")
                        Text(subText)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20)

            if !desc.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(desc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(isDescExpanded ? nil : 3)
                        .multilineTextAlignment(.leading)
                    if desc.count > 75 {
                        Button(isDescExpanded ? "收起简介" : "展开全部简介") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isDescExpanded.toggle()
                            }
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, isRegularWidth ? 28 : 20)
            }

            if !episodes.isEmpty {
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        GlassCapsuleActionButton(
                            title: ascending ? "从第 1 期播" : "播放最新期",
                            systemImage: "play.fill",
                            tint: .accentColor,
                            prominent: true,
                            fullWidth: true
                        ) {
                            player.playTrack(episodes[0], inQueue: episodes, at: 0, openFullPlayer: true)
                        }

                        if let s {
                            GlassCapsuleActionButton(
                                title: s.isSubscribed ? "已订阅" : "订阅播客",
                                systemImage: s.isSubscribed ? "checkmark" : "plus",
                                foreground: s.isSubscribed ? .secondary : .accentColor,
                                fullWidth: true
                            ) {
                                guard !isSubscribing else { return }
                                isSubscribing = true
                                Task {
                                    let updated = await player.togglePodcastSubscription(s)
                                    var copy = s
                                    copy.isSubscribed = updated
                                    self.show = copy
                                    isSubscribing = false
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, isRegularWidth ? 28 : 20)
            }
        }
        .padding(.top, 12)
    }

    private var episodesControlBar: some View {
        VStack(spacing: 10) {
            HStack {
                Text("全部声音（\(max(totalCount, episodes.count))）")
                    .font(.headline)
                Spacer()
                Button(isBatchSelecting ? "完成" : "批量下载") {
                    withAnimation {
                        isBatchSelecting.toggle()
                        if !isBatchSelecting { selectedEpisodeKeys.removeAll() }
                    }
                }
                .font(.subheadline.weight(.medium))

                Button {
                    ascending.toggle()
                    Task { await reloadEpisodesOnly() }
                } label: {
                    Label(ascending ? "正序" : "最新", systemImage: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.medium))
                }
            }

            if isBatchSelecting {
                HStack(spacing: 10) {
                    Button(selectedEpisodeKeys.count == episodes.count ? "全不选" : "全选") {
                        if selectedEpisodeKeys.count == episodes.count {
                            selectedEpisodeKeys.removeAll()
                        } else {
                            selectedEpisodeKeys = Set(episodes.map(\.canonicalKey))
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .fixedSize()

                    Button("未下载") {
                        selectedEpisodeKeys = Set(episodes.filter { !downloads.isDownloaded($0) }.map(\.canonicalKey))
                    }
                    .font(.caption.weight(.semibold))
                    .fixedSize()

                    Spacer(minLength: 4)

                    GlassCapsuleActionButton(
                        title: "下载 (\(selectedEpisodeKeys.count))",
                        systemImage: "arrow.down.circle.fill",
                        tint: .accentColor,
                        prominent: true
                    ) {
                        let chosen = episodes.filter { selectedEpisodeKeys.contains($0.canonicalKey) }
                        player.enqueueBatchDownload(chosen, sourceGroupTitle: activeShow?.name)
                        withAnimation {
                            isBatchSelecting = false
                            selectedEpisodeKeys.removeAll()
                        }
                    }
                    .disabled(selectedEpisodeKeys.isEmpty)
                }
            }
        }
        .padding(.horizontal, isRegularWidth ? 28 : 16)
        .padding(.top, 4)
    }

    private func episodeRow(episode: TrackItem, index: Int) -> some View {
        let isCurrent = player.currentTrack?.canonicalKey == episode.canonicalKey
        return HStack(alignment: .top, spacing: 12) {
            if isBatchSelecting {
                let checked = selectedEpisodeKeys.contains(episode.canonicalKey)
                Button {
                    if checked { selectedEpisodeKeys.remove(episode.canonicalKey) }
                    else { selectedEpisodeKeys.insert(episode.canonicalKey) }
                } label: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(checked ? Color.accentColor : .secondary)
                        .padding(.top, 14)
                }
                .buttonStyle(.plain)
            }

            Button {
                if isBatchSelecting {
                    if selectedEpisodeKeys.contains(episode.canonicalKey) {
                        selectedEpisodeKeys.remove(episode.canonicalKey)
                    } else {
                        selectedEpisodeKeys.insert(episode.canonicalKey)
                    }
                } else {
                    player.playTrack(episode, inQueue: episodes, at: index, openFullPlayer: true)
                }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    ArtworkImageView(
                        urlString: episode.artworkUrl,
                        cornerRadius: 10,
                        bridgeBaseURL: player.bridgeBaseURL,
                        maxPixelSize: 220
                    )
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(episode.title)
                            .font(.body.weight(isCurrent ? .semibold : .medium))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if let desc = episode.episodeDescription, !desc.isEmpty {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        HStack(spacing: 8) {
                            if let pub = episode.publishTimeMs, pub > 0 {
                                Text(Self.formatDate(ms: pub))
                            }
                            if episode.durationSec > 0 {
                                Text(formatTimeCode(episode.durationSec))
                                    .monospacedDigit()
                            }
                            if episode.isLikelyPaidRestrictedPodcast {
                                Text("付费")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("立即播放", systemImage: "play.fill") {
                    player.playTrack(episode, inQueue: episodes, at: index, openFullPlayer: true)
                }
                Button("添加到播放列表", systemImage: "text.badge.plus") {
                    addToPlaylistSuggestedName = activeShow?.name ?? episode.artist
                    addToPlaylistTracks = [episode]
                }
                if !downloads.isDownloaded(episode) {
                    Button("下载单集离线收听", systemImage: "arrow.down.circle") {
                        player.enqueueBatchDownload([episode], sourceGroupTitle: activeShow?.name)
                    }
                } else {
                    Button("删除已下载文件", systemImage: "trash", role: .destructive) {
                        downloads.deleteRecord(recordId: episode.canonicalKey)
                    }
                }
                if let desc = episode.episodeDescription, !desc.isEmpty {
                    Button("查看单集简介", systemImage: "doc.text") {
                        inspectingEpisode = episode
                    }
                }
                LocalLibraryAction(track: episode)
            }

            if !isBatchSelecting {
                VStack(spacing: 6) {
                    TrackDownloadStatusButton(track: episode, sourceGroupTitle: activeShow?.name)
                    ListRowCircleIconButton(
                        systemImage: "text.badge.plus",
                        size: 30,
                        iconFont: .system(size: 12, weight: .semibold),
                        foreground: .secondary
                    ) {
                        addToPlaylistSuggestedName = activeShow?.name ?? episode.artist
                        addToPlaylistTracks = [episode]
                    }
                    .accessibilityLabel("添加到播放列表")
                }
            }
        }
        .padding(.horizontal, isRegularWidth ? 28 : 16)
        .padding(.vertical, 10)
    }

    private func loadInitial(force: Bool) async {
        if !force && !episodes.isEmpty && show != nil { return }
        isLoading = true
        errorMessage = nil
        do {
            async let detailTask = NativeNeteaseService.shared.fetchPodcastShowDetail(radioId: radioId)
            async let pageTask = NativeNeteaseService.shared.fetchPodcastEpisodes(
                radioId: radioId,
                limit: 50,
                offset: 0,
                ascending: ascending
            )
            let fetchedShow = try? await detailTask
            let page = try await pageTask
            guard !Task.isCancelled else { return }
            if let fetchedShow {
                self.show = fetchedShow
            }
            self.episodes = page.episodes
            self.totalCount = page.totalCount
            self.hasMore = page.hasMore
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func reloadEpisodesOnly() async {
        isLoading = true
        errorMessage = nil
        do {
            let page = try await NativeNeteaseService.shared.fetchPodcastEpisodes(
                radioId: radioId,
                limit: 50,
                offset: 0,
                ascending: ascending
            )
            guard !Task.isCancelled else { return }
            episodes = page.episodes
            totalCount = page.totalCount
            hasMore = page.hasMore
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await NativeNeteaseService.shared.fetchPodcastEpisodes(
                radioId: radioId,
                limit: 50,
                offset: episodes.count,
                ascending: ascending
            )
            guard !Task.isCancelled else { return }
            var seen = Set(episodes.map(\.id))
            let newItems = page.episodes.filter { seen.insert($0.id).inserted }
            episodes.append(contentsOf: newItems)
            totalCount = max(totalCount, page.totalCount)
            hasMore = page.hasMore && !newItems.isEmpty
        } catch {
            player.showTransientBanner("加载更多期失败：\(error.localizedDescription)")
        }
    }

    private static func formatDate(ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000.0)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

/// 播客单集简介（Show Notes）弹窗：供播客详情页与全屏播放页共用
struct PodcastEpisodeNotesSheet: View {
    let episode: TrackItem
    @Environment(PlayerStore.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        ArtworkImageView(
                            urlString: episode.artworkUrl,
                            cornerRadius: 12,
                            bridgeBaseURL: player.bridgeBaseURL,
                            maxPixelSize: 320
                        )
                        .frame(width: 72, height: 72)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(episode.title)
                                .font(.headline)
                            Text(episode.podcastShowName ?? episode.artist)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if episode.durationSec > 0 {
                                Text("时长 \(formatTimeCode(episode.durationSec))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    Divider()

                    let notes = (episode.episodeDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(notes.isEmpty ? "该期播客暂无文字简介。" : notes)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .lineSpacing(5)
                }
                .padding(20)
            }
            .navigationTitle("节目简介")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
                #else
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                    }
                }
                #endif
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 500, minHeight: 400, idealHeight: 520)
        #endif
    }
}
