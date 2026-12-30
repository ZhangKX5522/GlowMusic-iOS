import SwiftUI

/// 单个播放列表详情页：
/// - 清晰呈现本列表独立保存的当前曲目、精确播放时间点与播放/暂停态
/// - 支持恢复原断点态（不破坏暂停态）、从断点续播、从头播放、排序、筛选、拖拽调整顺序与曲目管理
struct PlaylistDetailView: View {
    let playlistId: String

    @Environment(PlaylistStore.self) private var playlists
    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.dismiss) private var dismiss

    @State private var filterText: String = ""
    @State private var editMode: EditMode = .inactive
    @State private var isBatchSelecting: Bool = false
    @State private var selectedTrackKeys: Set<String> = []
    @State private var showEditMetaSheet = false
    @State private var showAddFromLibrarySheet = false
    @State private var addToOtherPlaylistTracks: [TrackItem]? = nil
    @State private var showDeleteConfirm = false

    private var playlist: UserPlaylist? {
        playlists.playlist(id: playlistId)
    }

    private var isActivePlaylist: Bool {
        player.activePlaylistId == playlistId
    }

    var body: some View {
        Group {
            if let playlist {
                detailContent(for: playlist)
            } else {
                ContentUnavailableView("播放列表不存在", systemImage: "music.note.list")
            }
        }
        .navigationTitle(playlist?.name ?? "播放列表")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showEditMetaSheet) {
            if let playlist {
                PlaylistEditorSheet(existing: playlist)
            }
        }
        .sheet(isPresented: $showAddFromLibrarySheet) {
            if let playlist {
                LibraryTrackPickerSheet(targetPlaylistId: playlist.id)
            }
        }
        .sheet(isPresented: Binding(
            get: { addToOtherPlaylistTracks != nil },
            set: { if !$0 { addToOtherPlaylistTracks = nil } }
        )) {
            if let items = addToOtherPlaylistTracks {
                AddToPlaylistSheet(tracks: items)
            }
        }
        .alert("删除此播放列表？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                playlists.deletePlaylist(id: playlistId)
                dismiss()
            }
        } message: {
            Text("仅移除播放列表本身及其断点记录，不会删除本地资料库中的收藏曲目。")
        }
    }

    @ViewBuilder
    private func detailContent(for playlist: UserPlaylist) -> some View {
        let ordered = playlist.orderedTracks
        let savedResolved = playlist.resolvedSavedTrack()
        let savedState = playlist.playbackState
        let displayedEntries: [(originalIndex: Int, track: TrackItem)] = {
            let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return ordered.enumerated().map { ($0.offset, $0.element) }
            }
            return ordered.enumerated().compactMap { idx, item in
                let hit = item.title.localizedCaseInsensitiveContains(trimmed)
                    || item.artist.localizedCaseInsensitiveContains(trimmed)
                    || item.album.localizedCaseInsensitiveContains(trimmed)
                return hit ? (idx, item) : nil
            }
        }()

        List {
            // 头部封面、简介、断点状态卡与播放控制
            Section {
                VStack(spacing: 14) {
                    PlaylistCoverView(playlist: playlist, size: 184, cornerRadius: 18)
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)

                    VStack(spacing: 5) {
                        Text(playlist.name)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        if !playlist.note.isEmpty {
                            Text(playlist.note)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        HStack(spacing: 8) {
                            Label(playlist.kind.label, systemImage: playlist.kind.systemImage)
                            Text("·")
                            Text("\(ordered.count) 项")
                            let offlineCount = downloads.downloadedCount(in: ordered)
                            if offlineCount > 0 {
                                Text("·")
                                Label("离线 \(offlineCount)/\(ordered.count)", systemImage: "arrow.down.circle.fill")
                                    .foregroundStyle(.green)
                            }
                            if playlist.totalDurationSec > 0 {
                                Text("·")
                                Text(formatPlaylistDuration(playlist.totalDurationSec))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    // 独立保存的播放进度状态栏
                    if let saved = savedResolved, (isActivePlaylist || savedState.hasSavedBreakpoint) {
                        savedBreakpointCard(
                            playlist: playlist,
                            savedTrack: saved.track,
                            savedIndex: saved.index,
                            savedState: savedState
                        )
                    }

                    // 主操作按钮组
                    if !ordered.isEmpty {
                        primaryActionButtons(
                            playlist: playlist,
                            savedState: savedState
                        )
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }

            // 筛选与排序条
            if ordered.count > 1 {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("在列表中筛选曲目或艺人", text: $filterText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !filterText.isEmpty {
                            Button {
                                filterText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack {
                        Menu {
                            ForEach(TrackSortOrder.allCases) { order in
                                Button {
                                    playlists.setSortOrder(order, for: playlist.id)
                                    player.syncQueueIfActivePlaylistChanged(playlist.id)
                                } label: {
                                    HStack {
                                        Text(order.label)
                                        if playlist.sortOrder == order {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label("排序：\(playlist.sortOrder.label)", systemImage: "arrow.up.arrow.down")
                                .font(.subheadline)
                        }
                        Spacer()
                        HStack(spacing: 12) {
                            Button(isBatchSelecting ? "完成多选" : "批量下载") {
                                withAnimation {
                                    isBatchSelecting.toggle()
                                    if isBatchSelecting {
                                        editMode = .inactive
                                    } else {
                                        selectedTrackKeys.removeAll()
                                    }
                                }
                            }
                            .font(.subheadline.weight(.medium))

                            Divider()
                                .frame(height: 14)

                            Button(editMode == .active ? "完成排序" : "编辑顺序") {
                                withAnimation {
                                    editMode = (editMode == .active) ? .inactive : .active
                                    if editMode == .active {
                                        isBatchSelecting = false
                                        selectedTrackKeys.removeAll()
                                    }
                                }
                            }
                            .font(.subheadline.weight(.medium))
                        }
                    }

                    if isBatchSelecting {
                        HStack(spacing: 10) {
                            Button(selectedTrackKeys.count == ordered.count ? "取消全选" : "全选 (\(ordered.count))") {
                                if selectedTrackKeys.count == ordered.count {
                                    selectedTrackKeys.removeAll()
                                } else {
                                    selectedTrackKeys = Set(ordered.map(\.canonicalKey))
                                }
                            }
                            .font(.caption.weight(.semibold))

                            Button("选未下载") {
                                selectedTrackKeys = Set(ordered.filter { !downloads.isDownloaded($0) }.map(\.canonicalKey))
                            }
                            .font(.caption.weight(.semibold))

                            Spacer()

                            GlassCapsuleActionButton(
                                title: "下载所选 (\(selectedTrackKeys.count))",
                                systemImage: "arrow.down.circle.fill",
                                tint: .accentColor,
                                prominent: true
                            ) {
                                let chosen = ordered.filter { selectedTrackKeys.contains($0.canonicalKey) }
                                player.enqueueBatchDownload(chosen, sourceGroupTitle: playlist.name)
                                withAnimation {
                                    isBatchSelecting = false
                                    selectedTrackKeys.removeAll()
                                }
                            }
                            .disabled(selectedTrackKeys.isEmpty)
                        }
                    }
                }
            }

            // 曲目列表
            if ordered.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        Text("此播放列表还是空的")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        GlassCapsuleActionButton(
                            title: "从资料库添加曲目",
                            systemImage: "plus",
                            tint: .accentColor,
                            prominent: true
                        ) {
                            showAddFromLibrarySheet = true
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                Section("曲目列表（\(displayedEntries.count)）") {
                    ForEach(displayedEntries, id: \.originalIndex) { entry in
                        trackRow(
                            playlist: playlist,
                            track: entry.track,
                            index: entry.originalIndex,
                            savedIndex: savedResolved?.index,
                            savedState: savedState
                        )
                    }
                    .onMove(perform: filterText.isEmpty ? { source, dest in
                        playlists.moveTracks(fromOffsets: source, toOffset: dest, in: playlist.id)
                        player.syncQueueIfActivePlaylistChanged(playlist.id)
                    } : nil)
                    .onDelete { offsets in
                        let mappedKeys = Set(offsets.compactMap { displayedEntries.indices.contains($0) ? displayedEntries[$0].track.canonicalKey : nil })
                        playlists.removeTracks(withKeys: mappedKeys, from: playlist.id)
                        player.syncQueueIfActivePlaylistChanged(playlist.id)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        .safeAreaPadding(.bottom, 110)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showAddFromLibrarySheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加曲目")

                Menu {
                    Button("编辑名称与备注", systemImage: "pencil") {
                        showEditMetaSheet = true
                    }
                    if !ordered.isEmpty {
                        Button("批量离线下载全部 (\(ordered.count))", systemImage: "arrow.down.circle") {
                            player.enqueueBatchDownload(ordered, sourceGroupTitle: playlist.name)
                        }
                        Button("从第一首重新播放", systemImage: "play.circle") {
                            player.playPlaylistFromBeginning(playlist.id, shuffled: false, openFullPlayer: true)
                        }
                        Button("随机播放全部", systemImage: "shuffle") {
                            player.playPlaylistFromBeginning(playlist.id, shuffled: true, openFullPlayer: true)
                        }
                    }
                    Divider()
                    Button("删除播放列表", systemImage: "trash", role: .destructive) {
                        showDeleteConfirm = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    @ViewBuilder
    private func savedBreakpointCard(
        playlist: UserPlaylist,
        savedTrack: TrackItem,
        savedIndex: Int,
        savedState: PlaylistPlaybackSnapshot
    ) -> some View {
        let displayPos = isActivePlaylist ? player.currentTimeSec : savedState.positionSec
        let displayPlaying = isActivePlaylist ? player.isPlaying : savedState.wasPlaying
        let displayRate = isActivePlaylist ? player.playbackRate : savedState.playbackRate

        HStack(spacing: 12) {
            Image(systemName: displayPlaying ? "waveform" : "pause.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(isActivePlaylist ? "当前活动播放列表" : "已保留上次播放位置")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text("第 \(savedIndex + 1) 首 · \(savedTrack.title)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(formatTimeCode(displayPos))
                        .font(.caption.monospacedDigit().weight(.semibold))
                    Text("·")
                    Text(displayPlaying ? "播放中" : "已暂停")
                        .font(.caption)
                    if abs(displayRate - 1.0) > 0.02 {
                        Text("·")
                        Text(String(format: "%.2g×", displayRate))
                            .font(.caption.monospacedDigit())
                    }
                }
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    @ViewBuilder
    private func primaryActionButtons(
        playlist: UserPlaylist,
        savedState: PlaylistPlaybackSnapshot
    ) -> some View {
        let hasSaved = savedState.hasSavedBreakpoint
        let savedTimeLabel = formatTimeCode(savedState.positionSec)

        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if isActivePlaylist {
                    GlassCapsuleActionButton(
                        title: player.isPlaying ? "暂停" : "继续播放",
                        systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                        tint: .accentColor,
                        prominent: true,
                        fullWidth: true
                    ) {
                        player.togglePlayPause()
                    }
                    GlassCapsuleActionButton(
                        title: "随机播放",
                        systemImage: "shuffle",
                        foreground: .accentColor,
                        fullWidth: true
                    ) {
                        player.playPlaylistFromBeginning(playlist.id, shuffled: true, openFullPlayer: true)
                    }
                } else if hasSaved {
                    // 严格恢复本列表上次保存的曲目、时间点与播放/暂停态（例如列表 B 停在 15:40 暂停态，载入后仍位于 15:40 暂停态）
                    GlassCapsuleActionButton(
                        title: savedState.wasPlaying ? "恢复播放 \(savedTimeLabel)" : "恢复至 \(savedTimeLabel)",
                        systemImage: savedState.wasPlaying ? "play.fill" : "arrow.uturn.backward.circle.fill",
                        tint: .accentColor,
                        prominent: true,
                        fullWidth: true
                    ) {
                        player.restorePlaylist(playlist.id, forcePlay: nil, openFullPlayer: false)
                    }

                    GlassCapsuleActionButton(
                        title: savedState.wasPlaying ? "从头播放" : "从 \(savedTimeLabel) 播",
                        systemImage: "play.fill",
                        foreground: .accentColor,
                        fullWidth: true
                    ) {
                        if savedState.wasPlaying {
                            player.playPlaylistFromBeginning(playlist.id, shuffled: false, openFullPlayer: true)
                        } else {
                            player.restorePlaylist(playlist.id, forcePlay: true, openFullPlayer: true)
                        }
                    }
                } else {
                    GlassCapsuleActionButton(
                        title: "播放",
                        systemImage: "play.fill",
                        tint: .accentColor,
                        prominent: true,
                        fullWidth: true
                    ) {
                        player.playPlaylistFromBeginning(playlist.id, shuffled: false, openFullPlayer: true)
                    }
                    GlassCapsuleActionButton(
                        title: "随机播放",
                        systemImage: "shuffle",
                        foreground: .accentColor,
                        fullWidth: true
                    ) {
                        player.playPlaylistFromBeginning(playlist.id, shuffled: true, openFullPlayer: true)
                    }
                }
            }
        }
    }

    private func trackRow(
        playlist: UserPlaylist,
        track: TrackItem,
        index: Int,
        savedIndex: Int?,
        savedState: PlaylistPlaybackSnapshot
    ) -> some View {
        let isSavedHere = (savedIndex == index) && (isActivePlaylist || savedState.hasSavedBreakpoint)
        let isPlayingHere = isActivePlaylist && player.queueIndex == index && player.currentTrack?.canonicalKey == track.canonicalKey
        let fav = player.isTrackFavorite(track)

        return HStack(spacing: 12) {
            if isBatchSelecting {
                let checked = selectedTrackKeys.contains(track.canonicalKey)
                Button {
                    if checked { selectedTrackKeys.remove(track.canonicalKey) }
                    else { selectedTrackKeys.insert(track.canonicalKey) }
                } label: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(checked ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }

            Button {
                if isBatchSelecting {
                    if selectedTrackKeys.contains(track.canonicalKey) {
                        selectedTrackKeys.remove(track.canonicalKey)
                    } else {
                        selectedTrackKeys.insert(track.canonicalKey)
                    }
                } else {
                    player.playTrackInPlaylist(playlist.id, at: index, restartFromBeginning: false, openFullPlayer: false)
                }
            } label: {
                HStack(spacing: 12) {
                    Text("\(index + 1)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(isSavedHere ? Color.accentColor : .secondary)
                        .frame(width: 22, alignment: .center)

                    ArtworkImageView(urlString: track.artworkUrl, cornerRadius: 8, bridgeBaseURL: player.bridgeBaseURL)
                        .frame(width: 46, height: 46)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.body.weight(isSavedHere ? .semibold : .regular))
                            .foregroundStyle(isSavedHere ? Color.accentColor : .primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(track.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if isSavedHere {
                                let pos = isPlayingHere ? player.currentTimeSec : savedState.positionSec
                                Text(isPlayingHere && player.isPlaying ? "播放中 \(formatTimeCode(pos))" : "停在 \(formatTimeCode(pos))")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                            }
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if isSavedHere && savedState.positionSec > 1 {
                    Button("从断点 \(formatTimeCode(savedState.positionSec)) 继续", systemImage: "play.fill") {
                        player.playTrackInPlaylist(playlist.id, at: index, restartFromBeginning: false, openFullPlayer: false)
                    }
                }
                Button("从头播放此曲", systemImage: "play.circle") {
                    player.playTrackInPlaylist(playlist.id, at: index, restartFromBeginning: true, openFullPlayer: false)
                }
                Button("添加到其他播放列表", systemImage: "text.badge.plus") {
                    addToOtherPlaylistTracks = [track]
                }
                if !downloads.isDownloaded(track) && !track.isLocalAudioFile {
                    Button("下载到本地离线播放", systemImage: "arrow.down.circle") {
                        player.enqueueBatchDownload([track], sourceGroupTitle: playlist.name)
                    }
                } else if downloads.isDownloaded(track) {
                    Button("删除本地离线缓存", systemImage: "trash.circle", role: .destructive) {
                        downloads.deleteRecord(recordId: track.canonicalKey)
                    }
                }
                Button(fav ? "取消喜欢" : "喜欢", systemImage: fav ? "star.slash" : "star.fill") {
                    _ = player.toggleTrackFavorite(track)
                }
                if track.backend != "local" {
                    Button("前往艺人", systemImage: "music.mic") {
                        player.navigateToArtist(from: track)
                    }
                    if !track.album.isEmpty {
                        Button("前往专辑", systemImage: "square.stack") {
                            player.navigateToAlbum(from: track)
                        }
                    }
                }
                Button("从本列表移除", systemImage: "trash", role: .destructive) {
                    playlists.removeTracks(withKeys: [track.canonicalKey], from: playlist.id)
                    player.syncQueueIfActivePlaylistChanged(playlist.id)
                }
            }

            if !isBatchSelecting {
                TrackDownloadStatusButton(track: track, sourceGroupTitle: playlist.name)
            }

            if track.durationSec > 0 {
                Text(formatTimeCode(track.durationSec))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func formatPlaylistDuration(_ sec: Double) -> String {
        let totalMin = Int(sec / 60)
        if totalMin >= 60 {
            return "\(totalMin / 60) 小时 \(totalMin % 60) 分钟"
        }
        return "\(max(1, totalMin)) 分钟"
    }
}

/// 新建或编辑播放列表信息弹窗
struct PlaylistEditorSheet: View {
    var existing: UserPlaylist? = nil
    var initialTracks: [TrackItem] = []

    @Environment(PlaylistStore.self) private var playlists
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var note: String = ""
    @State private var kind: UserPlaylistKind = .music

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("播放列表名称", text: $name)
                    TextField("备注或场景说明（可选）", text: $note)
                    Picker("列表类型", selection: $kind) {
                        ForEach(UserPlaylistKind.allCases) { item in
                            Label(item.label, systemImage: item.systemImage).tag(item)
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "新建播放列表" : "编辑播放列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        if let existing {
                            playlists.updatePlaylistMeta(id: existing.id, name: name, note: note, kind: kind)
                        } else {
                            _ = playlists.createPlaylist(name: name, note: note, kind: kind, initialTracks: initialTracks)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    note = existing.note
                    kind = existing.kind
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

/// 从本地音乐、已下载离线内容、本地收藏或最近播放勾选曲目加入指定播放列表
private struct LibraryTrackPickerSheet: View {
    let targetPlaylistId: String

    @Environment(LibraryStore.self) private var library
    @Environment(LocalAudioStore.self) private var localAudio
    @Environment(DownloadManager.self) private var downloads
    @Environment(PlaylistStore.self) private var playlists
    @Environment(PlayerStore.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var segment: Int = 0
    @State private var selectedKeys: Set<String> = []

    private var candidateTracks: [TrackItem] {
        switch segment {
        case 0: return localAudio.tracks
        case 1: return downloads.completedRecords.map(\.track)
        case 2: return library.favorites
        default: return library.recent
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("来源", selection: $segment) {
                    Text("本地 (\(localAudio.tracks.count))").tag(0)
                    Text("已下载 (\(downloads.completedRecords.count))").tag(1)
                    Text("收藏 (\(library.favorites.count))").tag(2)
                    Text("最近 (\(library.recent.count))").tag(3)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                if candidateTracks.isEmpty {
                    ContentUnavailableView("暂无可选曲目", systemImage: "music.note")
                } else {
                    List(candidateTracks) { track in
                        let selected = selectedKeys.contains(track.canonicalKey)
                        Button {
                            if selected {
                                selectedKeys.remove(track.canonicalKey)
                            } else {
                                selectedKeys.insert(track.canonicalKey)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                    .font(.title3)
                                ArtworkImageView(urlString: track.artworkUrl, cornerRadius: 8, bridgeBaseURL: player.bridgeBaseURL)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .padding(.top, 8)
            .navigationTitle("添加曲目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加 (\(selectedKeys.count))") {
                        let pool = localAudio.tracks + downloads.completedRecords.map(\.track) + library.favorites + library.recent
                        var seen = Set<String>()
                        let chosen = pool.filter { selectedKeys.contains($0.canonicalKey) && seen.insert($0.canonicalKey).inserted }
                        let added = playlists.addTracks(chosen, to: targetPlaylistId)
                        player.syncQueueIfActivePlaylistChanged(targetPlaylistId)
                        if added > 0 {
                            player.showTransientBanner("已添加 \(added) 项到播放列表")
                        }
                        dismiss()
                    }
                    .disabled(selectedKeys.isEmpty)
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if localAudio.tracks.isEmpty {
                    if !downloads.completedRecords.isEmpty { segment = 1 }
                    else if !library.favorites.isEmpty { segment = 2 }
                    else { segment = 3 }
                }
            }
        }
    }
}
