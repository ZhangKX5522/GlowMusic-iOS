import SwiftUI

/// 播放列表 Tab（替代原「调参」Tab，调参已迁入设置页）：
/// - 支持创建、编辑、拖拽排序与删除多个播放列表
/// - 每个列表独立展示其保存的当前曲目、播放位置与播放/暂停态，切换或点播其他列表绝不清空旧列表历史
/// - 卡片仅点击进入列表详情查看与操作，不提供“一键切换并立即播放”按钮
struct PlaylistsView: View {
    var isSelectedTab: Bool = true
    @Environment(PlayerStore.self) private var player
    @Environment(PlaylistStore.self) private var playlists
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var navPath = NavigationPath()
    @State private var showCreateSheet = false
    @State private var editingPlaylist: UserPlaylist? = nil
    @State private var showSaveQueueSheet = false
    @State private var showSettingsSheet = false
    @State private var editMode: EditMode = .inactive

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if playlists.playlists.isEmpty {
                    emptyPlaylistsState
                } else {
                    playlistsListContent
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("播放列表")
                        .font(.system(size: isRegularWidth ? 32 : 34, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !playlists.playlists.isEmpty {
                        Button {
                            withAnimation {
                                editMode = (editMode == .active) ? .inactive : .active
                            }
                        } label: {
                            Image(systemName: editMode == .active ? "checkmark" : "arrow.up.arrow.down")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .accessibilityLabel(editMode == .active ? "完成排序" : "排序播放列表")
                    }

                    Button {
                        showCreateSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .accessibilityLabel("新建播放列表")

                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .accessibilityLabel("播放器设置")
                }
            }
            .navigationDestination(for: String.self) { playlistId in
                PlaylistDetailView(playlistId: playlistId)
            }
            .navigationDestinationForArtistSongs()
            .navigationDestination(for: CatalogCard.self) { card in
                CatalogCardDestinationView(card: card)
            }
            .navigationDestination(for: CatalogRouteTarget.self) { target in
                CatalogRouteDestinationView(target: target)
            }
            .sheet(isPresented: $showCreateSheet) {
                PlaylistEditorSheet()
            }
            .sheet(item: $editingPlaylist) { pl in
                PlaylistEditorSheet(existing: pl)
            }
            .sheet(isPresented: $showSaveQueueSheet) {
                PlaylistEditorSheet(initialTracks: player.queue)
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheetView()
            }
        }
        .onChange(of: player.pendingRouteTarget, initial: true) { _, target in
            consumePendingRouteIfActive(target)
        }
        .onChange(of: isSelectedTab) { _, selected in
            if selected { consumePendingRouteIfActive(player.pendingRouteTarget) }
        }
    }

    private var emptyPlaylistsState: some View {
        ScrollView {
            VStack(spacing: 18) {
                if !player.queue.isEmpty && player.activePlaylistId == nil {
                    saveCurrentQueueBanner
                }

                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                            .frame(width: 88, height: 88)
                        Image(systemName: "music.note.list")
                            .font(.system(size: 38))
                            .foregroundStyle(Color.accentColor)
                    }

                    Text("还没有播放列表")
                        .font(.headline)

                    Text("你可以为音乐、播客或本地导入曲目创建多个独立播放列表。每个列表都会独立记住上次播到的曲目、精确时间点和暂停/播放状态。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)

                    GlassCapsuleActionButton(
                        title: "新建播放列表",
                        systemImage: "plus",
                        tint: .accentColor,
                        prominent: true
                    ) {
                        showCreateSheet = true
                    }
                    .padding(.top, 4)
                }
                .padding(.top, 40)
            }
            .padding(.horizontal, isRegularWidth ? 28 : 16)
            .padding(.bottom, 120)
        }
    }

    private var playlistsListContent: some View {
        List {
            if !player.queue.isEmpty && player.activePlaylistId == nil {
                Section {
                    saveCurrentQueueBanner
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }
            }

            Section {
                ForEach(playlists.playlists) { playlist in
                    NavigationLink(value: playlist.id) {
                        playlistRow(playlist)
                    }
                    .contextMenu {
                        Button("编辑名称与备注", systemImage: "pencil") {
                            editingPlaylist = playlist
                        }
                        Button("删除播放列表", systemImage: "trash", role: .destructive) {
                            playlists.deletePlaylist(id: playlist.id)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除", role: .destructive) {
                            playlists.deletePlaylist(id: playlist.id)
                        }
                    }
                }
                .onMove { source, dest in
                    playlists.movePlaylists(fromOffsets: source, toOffset: dest)
                }
            } header: {
                Text("我的播放列表（\(playlists.playlists.count)）")
            } footer: {
                Text("每个播放列表均独立保存曲目位置与状态；切换或点播其他列表不会清空历史进度。")
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        .safeAreaPadding(.bottom, 110)
    }

    private var saveCurrentQueueBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "text.badge.plus")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("当前待播队列未归档（\(player.queue.count) 首）")
                    .font(.subheadline.weight(.medium))
                Text("存为独立列表并保留当前进度")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            GlassCapsuleActionButton(title: "存为列表", tint: .accentColor, prominent: true) {
                let snapshot = PlaylistPlaybackSnapshot(
                    currentTrackKey: player.currentTrack?.canonicalKey,
                    currentTrackIndex: player.queueIndex,
                    positionSec: player.currentTimeSec,
                    wasPlaying: player.isPlaying,
                    isShuffled: player.isShuffled,
                    repeatMode: player.repeatMode,
                    playbackRate: player.playbackRate,
                    updatedAt: Date().timeIntervalSince1970
                )
                let suggested = player.currentTrack.map { "\($0.title) 等 \(player.queue.count) 首" } ?? "当前播放队列"
                let created = playlists.createPlaylist(
                    name: suggested,
                    kind: .mixed,
                    initialTracks: player.queue,
                    initialSnapshot: snapshot
                )
                playlists.setActivePlaylistId(created.id)
                player.showTransientBanner("已保存为播放列表「\(created.name)」")
            }
        }
        .padding(.vertical, 4)
    }

    private func playlistRow(_ playlist: UserPlaylist) -> some View {
        let isActive = (player.activePlaylistId == playlist.id)
        let savedResolved = playlist.resolvedSavedTrack()
        let savedState = playlist.playbackState

        return HStack(spacing: 14) {
            PlaylistCoverView(playlist: playlist, size: 60, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(playlist.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(playlist.kind.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color(.secondarySystemFill)))

                    if isActive {
                        Text("当前")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor))
                    }
                }

                Text("\(playlist.tracks.count) 项\(playlist.note.isEmpty ? "" : " · \(playlist.note)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let saved = savedResolved, (isActive || savedState.hasSavedBreakpoint) {
                    let pos = isActive ? player.currentTimeSec : savedState.positionSec
                    let playing = isActive ? player.isPlaying : savedState.wasPlaying
                    HStack(spacing: 4) {
                        Image(systemName: playing ? "waveform" : "pause.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(formatTimeCode(pos)) · \(playing ? "播放中" : "已暂停")")
                            .fontWeight(.medium)
                            .fixedSize()
                        Text("·")
                            .fixedSize()
                        Text(saved.track.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                } else {
                    Text("尚未开始播放")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private func consumePendingRouteIfActive(_ target: CatalogRouteTarget?) {
        guard isSelectedTab, let target, player.pendingRouteTarget == target else { return }
        player.pendingRouteTarget = nil
        navPath.append(target)
    }
}
