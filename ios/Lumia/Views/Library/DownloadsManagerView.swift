import SwiftUI

/// 下载内容与离线存储管理中心：
/// - 分「下载队列」「已下载歌曲」「已下载播客」三栏清晰管理
/// - 支持全局暂停/继续/重试、单条暂停/恢复/删除、排序筛选、一键加入播放列表与离线空间可视化清理
struct DownloadsManagerView: View {
    var showInlineHeader: Bool = false

    @Environment(DownloadManager.self) private var downloads
    @Environment(PlayerStore.self) private var player

    @State private var tab: DownloadTab = .completedMusic
    @State private var searchText: String = ""
    @State private var sortOrder: DownloadSortOrder = .newest
    @State private var addToPlaylistTracks: [TrackItem]? = nil
    @State private var showClearConfirm: Bool = false
    @State private var clearTargetPodcastsOnly: Bool? = nil

    private enum DownloadTab: String, CaseIterable, Identifiable {
        case active, completedMusic, completedPodcast
        var id: String { rawValue }
    }

    private enum DownloadSortOrder: String, CaseIterable, Identifiable {
        case newest, title, artist, sizeDesc
        var id: String { rawValue }
        var label: String {
            switch self {
            case .newest: return "最新下载"
            case .title: return "按标题"
            case .artist: return "按艺人 / 主播"
            case .sizeDesc: return "按体积从大到小"
            }
        }
    }

    var body: some View {
        List {
            // 存储空间概览卡片
            Section {
                storageOverviewCard
            } header: {
                if showInlineHeader {
                    Text("下载管理")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                }
            }

            // 分类切换
            Section {
                Picker("分类", selection: $tab) {
                    Text("进行中 (\(downloads.activeRecords.count))").tag(DownloadTab.active)
                    Text("歌曲 (\(downloads.completedMusicRecords.count))").tag(DownloadTab.completedMusic)
                    Text("播客 (\(downloads.completedPodcastRecords.count))").tag(DownloadTab.completedPodcast)
                }
                .pickerStyle(.segmented)
                #if os(macOS)
                .labelsHidden()
                #endif
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if tab == .active {
                activeQueueSection
            } else {
                completedSection(isPodcast: tab == .completedPodcast)
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaPadding(.bottom, 110)
        #if os(macOS)
        .navigationTitle("")
        #else
        .navigationTitle(showInlineHeader ? "" : "下载管理")
        #endif
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    if tab == .active && !downloads.activeRecords.isEmpty {
                        Button("全部暂停", systemImage: "pause.fill") { downloads.pauseAll() }
                        Button("全部继续", systemImage: "play.fill") { downloads.resumeAll() }
                        Button("重试失败任务", systemImage: "arrow.clockwise") { downloads.retryAllFailed() }
                        Divider()
                    }
                    Button("清理已下载歌曲", systemImage: "trash", role: .destructive) {
                        clearTargetPodcastsOnly = false
                        showClearConfirm = true
                    }
                    Button("清理已下载播客", systemImage: "trash", role: .destructive) {
                        clearTargetPodcastsOnly = true
                        showClearConfirm = true
                    }
                    Button("清空全部离线下载", systemImage: "trash.fill", role: .destructive) {
                        clearTargetPodcastsOnly = nil
                        showClearConfirm = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            if !downloads.activeRecords.isEmpty {
                tab = .active
            } else if downloads.completedMusicRecords.isEmpty && !downloads.completedPodcastRecords.isEmpty {
                tab = .completedPodcast
            }
        }
        .sheet(isPresented: Binding(
            get: { addToPlaylistTracks != nil },
            set: { if !$0 { addToPlaylistTracks = nil } }
        )) {
            if let items = addToPlaylistTracks {
                AddToPlaylistSheet(
                    tracks: items,
                    suggestedKind: tab == .completedPodcast ? .podcast : .music
                )
            }
        }
        .alert("确认清理离线音频？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) {
                downloads.clearCompleted(onlyPodcasts: clearTargetPodcastsOnly)
            }
        } message: {
            Text("将删除对应本地音频文件并释放本机存储空间，后续仍可在线播放或重新下载。")
        }
    }

    // MARK: - 存储统计卡片

    private var storageOverviewCard: some View {
        let total = downloads.totalDownloadedBytes
        let music = downloads.musicDownloadedBytes
        let podcast = downloads.podcastDownloadedBytes
        let musicRatio = total > 0 ? Double(music) / Double(total) : 0
        let podcastRatio = total > 0 ? Double(podcast) / Double(total) : 0

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("离线音频占用空间", systemImage: "internaldrive.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(Self.formatBytes(total))
                    .font(.subheadline.monospacedDigit().weight(.bold))
                    .foregroundStyle(Color.accentColor)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(.tertiarySystemFill))
                    HStack(spacing: 1) {
                        if musicRatio > 0 {
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: max(4, geo.size.width * musicRatio))
                        }
                        if podcastRatio > 0 {
                            Rectangle()
                                .fill(Color.purple)
                                .frame(width: max(4, geo.size.width * podcastRatio))
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 8)

            HStack(spacing: 16) {
                HStack(spacing: 5) {
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                    Text("歌曲 \(downloads.completedMusicRecords.count) 首 · \(Self.formatBytes(music))")
                }
                HStack(spacing: 5) {
                    Circle().fill(Color.purple).frame(width: 8, height: 8)
                    Text("播客 \(downloads.completedPodcastRecords.count) 期 · \(Self.formatBytes(podcast))")
                }
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    // MARK: - 进行中任务队列

    @ViewBuilder
    private var activeQueueSection: some View {
        let list = downloads.activeRecords
        if list.isEmpty {
            Section {
                ContentUnavailableView(
                    "暂无进行中的下载任务",
                    systemImage: "arrow.down.circle",
                    description: Text("在歌单、播客节目或播放列表中可一键批量离线下载。")
                )
                #if os(macOS)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 56)
                .listRowSeparator(.hidden)
                #endif
                .listRowBackground(Color.clear)
            }
        } else {
            Section {
                HStack(spacing: 10) {
                    GlassCapsuleActionButton(title: "全部暂停", systemImage: "pause.fill", fullWidth: true) {
                        downloads.pauseAll()
                    }
                    GlassCapsuleActionButton(title: "全部继续", systemImage: "play.fill", tint: .accentColor, prominent: true, fullWidth: true) {
                        downloads.resumeAll()
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                ForEach(list) { rec in
                    activeRow(rec)
                }
                .onDelete { offsets in
                    for idx in offsets where list.indices.contains(idx) {
                        downloads.deleteRecord(recordId: list[idx].id)
                    }
                }
            } header: {
                Text("下载队列（\(list.count)）")
            }
        }
    }

    private func activeRow(_ rec: DownloadedRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ArtworkImageView(urlString: rec.track.artworkUrl, cornerRadius: 8, bridgeBaseURL: player.bridgeBaseURL)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(rec.track.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(rec.track.artist)
                            .lineLimit(1)
                        if let q = rec.qualityLabel, !q.isEmpty {
                            Text("· \(q)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if rec.state.isActiveOrPending {
                    ListRowCircleIconButton(systemImage: "pause.fill", size: 32, foreground: .primary) {
                        downloads.pause(recordId: rec.id)
                    }
                } else {
                    ListRowCircleIconButton(
                        systemImage: rec.state == .paused ? "play.fill" : "arrow.clockwise",
                        size: 32,
                        foreground: Color.accentColor
                    ) {
                        downloads.resume(recordId: rec.id)
                    }
                }
            }

            if rec.state == .downloading || rec.state == .paused {
                ProgressView(value: rec.progress)
                    .tint(rec.state == .paused ? .secondary : .accentColor)
            }

            HStack {
                Text(rec.errorMessage ?? rec.state.label)
                    .font(.caption2)
                    .foregroundStyle(rec.state == .failed || rec.state == .restricted ? Color.orange : Color.secondary)
                    .lineLimit(2)
                Spacer()
                if rec.totalBytes > 0 {
                    Text("\(Self.formatBytes(rec.bytesWritten)) / \(Self.formatBytes(rec.totalBytes))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 已完成离线列表

    @ViewBuilder
    private func completedSection(isPodcast: Bool) -> some View {
        let base = isPodcast ? downloads.completedPodcastRecords : downloads.completedMusicRecords
        let filtered = applyFilterAndSort(base)
        let tracks = filtered.map(\.track)

        if base.isEmpty {
            Section {
                ContentUnavailableView(
                    isPodcast ? "暂无已下载播客" : "暂无已下载歌曲",
                    systemImage: isPodcast ? "waveform.circle" : "music.note",
                    description: Text(isPodcast ? "在播客节目详情页点击批量下载，断网也能离线收听。" : "在歌单、专辑或播放列表点击下载，断网也能享受高清音频与歌词。")
                )
                #if os(macOS)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 56)
                .listRowSeparator(.hidden)
                #endif
                .listRowBackground(Color.clear)
            }
        } else {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索已下载内容", text: $searchText)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack {
                    Menu {
                        ForEach(DownloadSortOrder.allCases) { order in
                            Button {
                                sortOrder = order
                            } label: {
                                HStack {
                                    Text(order.label)
                                    if sortOrder == order { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        Label(sortOrder.label, systemImage: "arrow.up.arrow.down")
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                    Spacer()
                    if !tracks.isEmpty {
                        Button("离线播放") {
                            player.playTrack(tracks[0], inQueue: tracks, at: 0, openFullPlayer: true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                    }
                }
            }

            Section(isPodcast ? "已下载播客（\(filtered.count)）" : "已下载歌曲（\(filtered.count)）") {
                ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, rec in
                    Button {
                        player.playTrack(rec.track, inQueue: tracks, at: idx, openFullPlayer: true)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkImageView(urlString: rec.track.artworkUrl, cornerRadius: 8, bridgeBaseURL: player.bridgeBaseURL)
                                .frame(width: 46, height: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rec.track.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(rec.track.artist)
                                        .lineLimit(1)
                                    if let q = rec.qualityLabel, !q.isEmpty {
                                        Text("· \(q)")
                                    }
                                    Text("· \(Self.formatBytes(rec.totalBytes))")
                                        .monospacedDigit()
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.green)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("离线播放", systemImage: "play.fill") {
                            player.playTrack(rec.track, inQueue: tracks, at: idx, openFullPlayer: true)
                        }
                        Button("添加到播放列表", systemImage: "text.badge.plus") {
                            addToPlaylistTracks = [rec.track]
                        }
                        Button("删除本地文件", systemImage: "trash", role: .destructive) {
                            downloads.deleteRecord(recordId: rec.id)
                        }
                    }
                }
                .onDelete { offsets in
                    for idx in offsets where filtered.indices.contains(idx) {
                        downloads.deleteRecord(recordId: filtered[idx].id)
                    }
                }
            }
        }
    }

    private func applyFilterAndSort(_ input: [DownloadedRecord]) -> [DownloadedRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [DownloadedRecord]
        if q.isEmpty {
            filtered = input
        } else {
            filtered = input.filter {
                $0.track.title.localizedCaseInsensitiveContains(q)
                    || $0.track.artist.localizedCaseInsensitiveContains(q)
                    || ($0.sourceGroupTitle ?? "").localizedCaseInsensitiveContains(q)
            }
        }
        switch sortOrder {
        case .newest:
            return filtered.sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
        case .title:
            return filtered.sorted { $0.track.title.localizedStandardCompare($1.track.title) == .orderedAscending }
        case .artist:
            return filtered.sorted { $0.track.artist.localizedStandardCompare($1.track.artist) == .orderedAscending }
        case .sizeDesc:
            return filtered.sorted { $0.totalBytes > $1.totalBytes }
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useKB, .useMB, .useGB]
        fmt.countStyle = .file
        return fmt.string(fromByteCount: max(0, bytes))
    }
}

/// 轻量行内下载状态徽标按钮（供歌单、播客详情与播放列表行复用）
struct TrackDownloadStatusButton: View {
    let track: TrackItem
    var sourceGroupTitle: String? = nil

    @Environment(DownloadManager.self) private var downloads
    @Environment(PlayerStore.self) private var player

    var body: some View {
        let rec = downloads.record(for: track)
        if track.isLocalAudioFile {
            Image(systemName: "internaldrive.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        } else if let rec, rec.isCompleted {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.green)
                .frame(width: 30, height: 30)
                .accessibilityLabel("已下载离线可播")
        } else if let rec, rec.state == .downloading {
            Button {
                downloads.pause(recordId: rec.id)
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 2.2)
                    Circle()
                        .trim(from: 0, to: max(0.05, rec.progress))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "pause.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("暂停下载")
        } else if let rec, rec.state == .queued || rec.state == .resolving {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 28, height: 28)
        } else {
            ListRowCircleIconButton(
                systemImage: rec?.state == .failed || rec?.state == .restricted ? "exclamationmark.arrow.circlepath" : "arrow.down",
                size: 30,
                iconFont: .system(size: 12, weight: .semibold),
                foreground: rec?.state == .failed || rec?.state == .restricted ? .orange : .secondary
            ) {
                player.enqueueBatchDownload([track], sourceGroupTitle: sourceGroupTitle)
            }
            .accessibilityLabel("下载到本地")
        }
    }
}
