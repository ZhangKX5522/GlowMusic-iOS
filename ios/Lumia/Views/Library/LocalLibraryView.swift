import SwiftUI
import UniformTypeIdentifiers

/// 本地音乐核心管理页：
/// - 支持从「文件」App 或文件夹批量导入 MP3/M4A/FLAC/WAV/AIFF/AAC，自动提取封面、标签与同名外挂歌词
/// - 支持多维度排序（手动拖拽 / 最近导入 / 标题 / 艺人 / 专辑 / 时长 / 体积）、检索、元数据编辑与批量加入播放列表
struct LocalLibraryView: View {
    var showInlineHeader: Bool = false

    @Environment(LocalAudioStore.self) private var localAudio
    @Environment(PlayerStore.self) private var player

    @State private var searchText: String = ""
    @State private var sortOrder: LocalTrackSortOrder = .importedNewest
    @State private var editMode: EditMode = .inactive
    @State private var isMultiSelecting: Bool = false
    @State private var selectedKeys: Set<String> = []

    @State private var showAudioImporter: Bool = false
    @State private var showWiFiTransferSheet: Bool = false
    @State private var editingTrack: TrackItem? = nil
    @State private var addToPlaylistTracks: [TrackItem]? = nil
    @State private var importBanner: String? = nil

    private var displayedTracks: [TrackItem] {
        localAudio.sortedTracks(order: sortOrder, query: searchText)
    }

    var body: some View {
        let items = displayedTracks
        List {
            // 导入与存储概览区
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("本机曲库：\(localAudio.tracks.count) 首")
                            .font(.headline)
                        Text("占用空间 \(DownloadsManagerView.formatBytes(localAudio.totalBytes)) · 离线零流量直播")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            GlassCapsuleActionButton(
                                title: localAudio.isImporting ? "导入中..." : "导入文件",
                                systemImage: "folder.badge.plus",
                                tint: .accentColor,
                                prominent: true,
                                fullWidth: true
                            ) {
                                showAudioImporter = true
                            }
                            .disabled(localAudio.isImporting)

                            GlassCapsuleActionButton(
                                title: "Wi-Fi 传歌",
                                systemImage: "wifi",
                                foreground: .accentColor,
                                fullWidth: true
                            ) {
                                showWiFiTransferSheet = true
                            }
                        }
                    }

                    if localAudio.isImporting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(localAudio.importProgressText.isEmpty ? "正在解析音频与封面..." : localAudio.importProgressText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let importBanner {
                        Label(importBanner, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }

                    if !items.isEmpty {
                        GlassEffectContainer(spacing: 10) {
                            HStack(spacing: 10) {
                                GlassCapsuleActionButton(
                                    title: "播放全部",
                                    systemImage: "play.fill",
                                    tint: .accentColor,
                                    prominent: true,
                                    fullWidth: true
                                ) {
                                    player.playTrack(items[0], inQueue: items, at: 0, openFullPlayer: true)
                                }
                                GlassCapsuleActionButton(
                                    title: "随机播放",
                                    systemImage: "shuffle",
                                    foreground: .accentColor,
                                    fullWidth: true
                                ) {
                                    let shuffled = items.shuffled()
                                    player.isShuffled = true
                                    player.playTrack(shuffled[0], inQueue: shuffled, at: 0, openFullPlayer: true)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                if showInlineHeader {
                    Text("本地音乐")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                }
            }

            if localAudio.tracks.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("尚未导入本地音乐", systemImage: "music.note.house")
                    } description: {
                        #if os(macOS)
                        Text("点击上方「导入文件」、直接将音频或文件夹拖入窗口，或使用「Wi-Fi 传歌」批量导入本地音乐。")
                        #else
                        Text("点击上方「导入文件」或「Wi-Fi 传歌」批量导入本地无损与高品音频。")
                        #endif
                    }
                    #if os(macOS)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 56)
                    .listRowSeparator(.hidden)
                    #endif
                    .listRowBackground(Color.clear)
                }
            } else {
                // 搜索、排序与批量操作条
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索本地歌名、艺人或专辑", text: $searchText)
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
                            ForEach(LocalTrackSortOrder.allCases) { order in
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

                        Spacer(minLength: 8)

                        Button(isMultiSelecting ? "完成" : "批量管理") {
                            withAnimation {
                                isMultiSelecting.toggle()
                                if !isMultiSelecting { selectedKeys.removeAll() }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .fixedSize()

                        if sortOrder == .manual && searchText.isEmpty {
                            Button(editMode == .active ? "完成" : "拖拽") {
                                withAnimation {
                                    editMode = (editMode == .active) ? .inactive : .active
                                }
                            }
                            .font(.subheadline.weight(.medium))
                        }
                    }

                    if isMultiSelecting {
                        HStack(spacing: 10) {
                            Button(selectedKeys.count == items.count ? "全不选" : "全选") {
                                if selectedKeys.count == items.count {
                                    selectedKeys.removeAll()
                                } else {
                                    selectedKeys = Set(items.map(\.canonicalKey))
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .fixedSize()

                            Spacer(minLength: 4)

                            GlassCapsuleActionButton(
                                title: "加歌单 (\(selectedKeys.count))",
                                systemImage: "text.badge.plus",
                                tint: .accentColor,
                                prominent: true
                            ) {
                                let chosen = items.filter { selectedKeys.contains($0.canonicalKey) }
                                addToPlaylistTracks = chosen
                                isMultiSelecting = false
                                selectedKeys.removeAll()
                            }
                            .disabled(selectedKeys.isEmpty)

                            GlassCapsuleActionButton(
                                title: "删除",
                                systemImage: "trash",
                                foreground: .red
                            ) {
                                localAudio.deleteTracks(keys: selectedKeys)
                                selectedKeys.removeAll()
                                isMultiSelecting = false
                            }
                            .disabled(selectedKeys.isEmpty)
                        }
                    }
                }

                // 本地曲目列表
                Section("曲目（\(items.count)）") {
                    ForEach(Array(items.enumerated()), id: \.element.canonicalKey) { idx, track in
                        localTrackRow(track: track, index: idx, queue: items)
                    }
                    .onMove(perform: (sortOrder == .manual && searchText.isEmpty) ? { source, dest in
                        localAudio.moveTracks(fromOffsets: source, toOffset: dest)
                    } : nil)
                    .onDelete { offsets in
                        let keys = Set(offsets.compactMap { items.indices.contains($0) ? items[$0].canonicalKey : nil })
                        localAudio.deleteTracks(keys: keys)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        .safeAreaPadding(.bottom, 110)
        #if os(macOS)
        .navigationTitle("")
        #else
        .navigationTitle(showInlineHeader ? "" : "本地音乐")
        #endif
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showAudioImporter,
            allowedContentTypes: [.audio, .folder],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    let report = await localAudio.importURLs(urls)
                    importBanner = report.summaryText
                }
            case .failure(let err):
                importBanner = "导入取消：\(err.localizedDescription)"
            }
        }
        .sheet(isPresented: $showWiFiTransferSheet) {
            WiFiTransferSheetView()
        }
        .sheet(item: $editingTrack) { track in
            EditLocalTrackMetadataSheet(track: track)
        }
        .sheet(isPresented: Binding(
            get: { addToPlaylistTracks != nil },
            set: { if !$0 { addToPlaylistTracks = nil } }
        )) {
            if let chosen = addToPlaylistTracks {
                AddToPlaylistSheet(tracks: chosen, suggestedKind: .local)
            }
        }
    }

    private func localTrackRow(track: TrackItem, index: Int, queue: [TrackItem]) -> some View {
        let isCurrent = player.currentTrack?.canonicalKey == track.canonicalKey
        return HStack(spacing: 12) {
            if isMultiSelecting {
                let checked = selectedKeys.contains(track.canonicalKey)
                Button {
                    if checked { selectedKeys.remove(track.canonicalKey) }
                    else { selectedKeys.insert(track.canonicalKey) }
                } label: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(checked ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }

            Button {
                if isMultiSelecting {
                    if selectedKeys.contains(track.canonicalKey) {
                        selectedKeys.remove(track.canonicalKey)
                    } else {
                        selectedKeys.insert(track.canonicalKey)
                    }
                } else {
                    player.playTrack(track, inQueue: queue, at: index, openFullPlayer: true)
                }
            } label: {
                HStack(spacing: 12) {
                    ArtworkImageView(urlString: track.artworkUrl, cornerRadius: 8, bridgeBaseURL: player.bridgeBaseURL)
                        .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.body.weight(isCurrent ? .semibold : .medium))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(track.artist)
                                .lineLimit(1)
                            if let fmt = track.downloadedQuality, !fmt.isEmpty {
                                Text(fmt)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                            }
                            if let size = track.fileSizeBytes, size > 0 {
                                Text(DownloadsManagerView.formatBytes(size))
                                    .monospacedDigit()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("立即播放", systemImage: "play.fill") {
                    player.playTrack(track, inQueue: queue, at: index, openFullPlayer: true)
                }
                Button("添加到播放列表", systemImage: "text.badge.plus") {
                    addToPlaylistTracks = [track]
                }
                Button("编辑歌曲信息", systemImage: "pencil") {
                    editingTrack = track
                }
                Button("从本机删除", systemImage: "trash", role: .destructive) {
                    localAudio.deleteTracks(keys: [track.canonicalKey])
                }
            }

            if track.durationSec > 0 {
                Text(formatTimeCode(track.durationSec))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// 编辑本地导入音乐元数据（标题 / 艺人 / 专辑）
private struct EditLocalTrackMetadataSheet: View {
    let track: TrackItem
    @Environment(LocalAudioStore.self) private var localAudio
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var artist: String = ""
    @State private var album: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("曲目信息") {
                    TextField("歌名", text: $title)
                    TextField("艺人", text: $artist)
                    TextField("专辑", text: $album)
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("编辑本地音频信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        localAudio.updateMetadata(
                            trackKey: track.canonicalKey,
                            title: title,
                            artist: artist,
                            album: album
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                title = track.title
                artist = track.artist
                album = track.album
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 440, minHeight: 260, idealHeight: 300)
        #endif
    }
}
