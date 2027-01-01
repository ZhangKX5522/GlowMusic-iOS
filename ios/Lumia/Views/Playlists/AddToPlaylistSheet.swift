import SwiftUI

/// 通用「添加到播放列表 / 新建播放列表」弹窗：供歌曲、歌单、专辑、播客单集与播放页复用
struct AddToPlaylistSheet: View {
    let tracks: [TrackItem]
    var suggestedPlaylistName: String = ""
    var suggestedKind: UserPlaylistKind = .music

    @Environment(PlaylistStore.self) private var playlists
    @Environment(PlayerStore.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var showCreateInline = false
    @State private var newName: String = ""
    @State private var newNote: String = ""
    @State private var newKind: UserPlaylistKind = .music

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if showCreateInline {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("输入播放列表名称", text: $newName)
                                .textFieldStyle(.roundedBorder)
                            TextField("备注（可选）", text: $newNote)
                                .textFieldStyle(.roundedBorder)
                            Picker("类型", selection: $newKind) {
                                ForEach(UserPlaylistKind.allCases) { kind in
                                    Text(kind.label).tag(kind)
                                }
                            }
                            .pickerStyle(.segmented)

                            HStack(spacing: 10) {
                                GlassCapsuleActionButton(title: "取消", fullWidth: true) {
                                    withAnimation { showCreateInline = false }
                                }
                                GlassCapsuleActionButton(
                                    title: "创建歌单",
                                    systemImage: "plus.circle.fill",
                                    tint: .accentColor,
                                    prominent: true,
                                    fullWidth: true
                                ) {
                                    let created = playlists.createPlaylist(
                                        name: newName,
                                        note: newNote,
                                        kind: newKind,
                                        initialTracks: tracks
                                    )
                                    player.showTransientBanner("已创建「\(created.name)」并加入 \(created.tracks.count) 项")
                                    dismiss()
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    } else {
                        Button {
                            newName = suggestedPlaylistName
                            newKind = suggestedKind
                            withAnimation { showCreateInline = true }
                        } label: {
                            Label("新建歌单", systemImage: "plus.circle.fill")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }

                if !playlists.playlists.isEmpty {
                    Section("添加到现有播放列表") {
                        ForEach(playlists.playlists) { playlist in
                            Button {
                                let added = playlists.addTracks(tracks, to: playlist.id)
                                player.syncQueueIfActivePlaylistChanged(playlist.id)
                                if added > 0 {
                                    player.showTransientBanner("已加入「\(playlist.name)」（新增 \(added) 项）")
                                } else {
                                    player.showTransientBanner("「\(playlist.name)」中已包含所选曲目")
                                }
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    PlaylistCoverView(playlist: playlist, size: 44, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(playlist.tracks.count) 项 · \(playlist.kind.label)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "plus")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("添加到播放列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
                #else
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                    }
                }
                #endif
            }
            .onAppear {
                newName = suggestedPlaylistName
                newKind = suggestedKind
                if playlists.playlists.isEmpty {
                    showCreateInline = true
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 500)
        #endif
    }
}

/// 播放列表封面组件：0 张展示分类图标渐变；1~3 张展示单封面；4+ 张展示 2×2 拼图
struct PlaylistCoverView: View {
    let playlist: UserPlaylist
    var size: CGFloat = 56
    var cornerRadius: CGFloat = 12

    @Environment(PlayerStore.self) private var player

    var body: some View {
        let urls = playlist.coverArtworkUrls
        Group {
            if urls.count >= 4 {
                let half = size * 0.5
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ArtworkImageView(urlString: urls[0], cornerRadius: 0, bridgeBaseURL: player.bridgeBaseURL, maxPixelSize: 220)
                            .frame(width: half, height: half)
                        ArtworkImageView(urlString: urls[1], cornerRadius: 0, bridgeBaseURL: player.bridgeBaseURL, maxPixelSize: 220)
                            .frame(width: half, height: half)
                    }
                    HStack(spacing: 0) {
                        ArtworkImageView(urlString: urls[2], cornerRadius: 0, bridgeBaseURL: player.bridgeBaseURL, maxPixelSize: 220)
                            .frame(width: half, height: half)
                        ArtworkImageView(urlString: urls[3], cornerRadius: 0, bridgeBaseURL: player.bridgeBaseURL, maxPixelSize: 220)
                            .frame(width: half, height: half)
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else if let first = urls.first {
                ArtworkImageView(urlString: first, cornerRadius: cornerRadius, bridgeBaseURL: player.bridgeBaseURL, maxPixelSize: 360)
                    .frame(width: size, height: size)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                    Image(systemName: playlist.kind.systemImage)
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: size, height: size)
            }
        }
    }
}
