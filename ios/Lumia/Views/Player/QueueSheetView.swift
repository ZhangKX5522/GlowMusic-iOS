import SwiftUI

/// 待播队列与最近播放抽屉（支持左滑删除、批量清空与拖拽排序）
struct QueueSheetView: View {
    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSection: Int = 0
    @State private var showClearConfirm: Bool = false

    private var currentList: [TrackItem] {
        selectedSection == 0 ? player.queue : library.recent
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Picker("队列分类", selection: $selectedSection) {
                        Text("待播 (\(player.queue.count))").tag(0)
                        Text("最近 (\(library.recent.count))").tag(1)
                    }
                    .pickerStyle(.segmented)

                    if selectedSection == 0 {
                        GlassCircleIconButton(
                            systemImage: "shuffle",
                            size: 34,
                            iconFont: .system(size: 13, weight: .semibold),
                            foreground: player.isShuffled ? .white : .primary,
                            isActive: player.isShuffled,
                            activeTint: .accentColor
                        ) {
                            HapticsManager.shared.transportTap(isPrimary: false)
                            player.toggleShuffle()
                        }
                        .accessibilityLabel(player.isShuffled ? "关闭随机播放" : "开启随机播放")

                        GlassCircleIconButton(
                            systemImage: player.repeatMode.systemImage,
                            size: 34,
                            iconFont: .system(size: 13, weight: .semibold),
                            foreground: player.repeatMode != .off ? .white : .primary,
                            isActive: player.repeatMode != .off,
                            activeTint: .accentColor
                        ) {
                            HapticsManager.shared.transportTap(isPrimary: false)
                            player.cycleRepeatMode()
                        }
                        .accessibilityLabel("切换循环模式")
                    }
                }
                .padding(.horizontal, 16)

                let list = currentList
                if list.isEmpty {
                    ContentUnavailableView(
                        selectedSection == 0 ? "待播队列为空" : "暂无最近播放",
                        systemImage: "music.note.list"
                    )
                } else {
                    List {
                        ForEach(Array(list.enumerated()), id: \.offset) { index, track in
                            let isCurrent = player.currentTrack?.canonicalKey == track.canonicalKey
                                && (selectedSection != 0 || player.queueIndex == index)
                            Button {
                                HapticsManager.shared.trackSelected()
                                player.playTrack(track, inQueue: list, at: index, openFullPlayer: false)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        urlString: track.artworkUrl,
                                        cornerRadius: 8,
                                        bridgeBaseURL: player.bridgeBaseURL
                                    )
                                    .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.body.weight(isCurrent ? .semibold : .regular))
                                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if isCurrent {
                                        Image(systemName: "waveform")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    if selectedSection == 0 {
                                        player.removeQueueItems(atOffsets: IndexSet(integer: index))
                                    } else {
                                        library.removeRecent(atOffsets: IndexSet(integer: index))
                                    }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        .onMove(perform: selectedSection == 0 ? { source, dest in
                            player.moveQueueItems(fromOffsets: source, toOffset: dest)
                        } : nil)
                    }
                    .listStyle(.plain)
                }
            }
            .padding(.top, 8)
            .navigationTitle("播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !currentList.isEmpty {
                        Button("清空", role: .destructive) {
                            showClearConfirm = true
                        }
                        .foregroundStyle(.red)
                    }
                }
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
                    .accessibilityLabel("关闭")
                }
                #endif
            }
            .alert(
                selectedSection == 0 ? "清空待播队列？" : "清空最近播放？",
                isPresented: $showClearConfirm
            ) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    if selectedSection == 0 {
                        player.clearQueue()
                    } else {
                        library.clearRecent()
                        player.showTransientBanner("已清空最近播放")
                    }
                }
            } message: {
                Text(selectedSection == 0
                    ? "将清空当前待播队列并停止播放；已保存的播放列表与进度不受影响。"
                    : "将清空全部最近播放记录，收藏与播放列表不受影响。")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #if os(iOS)
        .preferredColorScheme(.dark)
        #else
        .frame(minWidth: 420, idealWidth: 460, minHeight: 480, idealHeight: 580)
        #endif
    }
}
