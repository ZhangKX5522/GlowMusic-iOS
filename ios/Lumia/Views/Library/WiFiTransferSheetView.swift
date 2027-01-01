import CoreImage.CIFilterBuiltins
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 局域网 Wi-Fi 传歌控制抽屉：
/// - 启动本机轻量 HTTP 服务并展示局域网访问地址与二维码
/// - 保持屏幕常亮以保障大体积无损整专稳定传输，关闭抽屉自动释放端口并恢复自动锁屏
struct WiFiTransferSheetView: View {
    @Environment(LocalAudioStore.self) private var localAudio
    @Environment(PlaylistStore.self) private var playlists
    @Environment(PlayerStore.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var server = WiFiTransferServer()
    @State private var copiedHint: Bool = false

    var body: some View {
        NavigationStack {
            List {
                // 1. 访问地址与二维码卡片
                Section {
                    VStack(spacing: 14) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(server.isRunning ? Color.green : Color.orange)
                                .frame(width: 9, height: 9)
                            Text(server.isRunning ? "局域网传歌服务运行中" : "正在启动传歌服务...")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button {
                                server.refreshIPAddress()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("刷新局域网地址")
                        }

                        if let err = server.errorMessage {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if !server.serverURLString.isEmpty {
                            Text(server.serverURLString)
                                .font(.title3.monospaced().bold())
                                .foregroundStyle(Color.accentColor)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)

                            if let qr = generateQRCode(for: server.serverURLString) {
                                Image(uiImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 148, height: 148)
                                    .padding(10)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }

                            GlassCapsuleActionButton(
                                title: copiedHint ? "已复制地址" : "复制地址",
                                systemImage: copiedHint ? "checkmark" : "doc.on.doc",
                                tint: .accentColor,
                                prominent: true
                            ) {
                                LumiaPlatform.copyToPasteboard(server.serverURLString)
                                HapticsManager.shared.toggleSwitch()
                                copiedHint = true
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    copiedHint = false
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                } footer: {
                    #if os(macOS)
                    Text("请确保传输设备与本机 Mac 连接同一 Wi-Fi，在浏览器打开上方地址即可互传音频或整个文件夹；也可直接将本地文件夹拖入 Lumia 窗口导入。")
                    #else
                    Text("请确保电脑与手机连接同一 Wi-Fi，在电脑浏览器打开上方地址即可直接拖入音频或整个文件夹。传输期间保持本页开启。")
                    #endif
                }

                // 2. 文件夹自动建歌单开关与实时计数
                Section {
                    Toggle("按文件夹自动生成播放列表", isOn: $server.autoCreatePlaylistsByFolder)

                    HStack(spacing: 0) {
                        statItem(value: "\(server.receivedFileCount)", label: "已接收")
                        Divider().frame(height: 28)
                        statItem(value: "\(server.importedTrackCount)", label: "已入库")
                        Divider().frame(height: 28)
                        statItem(value: "\(server.createdPlaylistCount)", label: "新歌单")
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text("拖入整个文件夹时，自动以文件夹名称创建或更新对应播放列表，并自动匹配同目录下的 .lrc / .ttml 外挂歌词。")
                }

                // 3. 实时传输动态
                if !server.recentEvents.isEmpty {
                    Section("传输动态") {
                        ForEach(server.recentEvents.prefix(15)) { event in
                            HStack(spacing: 10) {
                                Image(systemName: event.isHighlight ? "checkmark.circle.fill" : "arrow.down.doc")
                                    .foregroundStyle(event.isHighlight ? Color.accentColor : .secondary)
                                    .font(.subheadline)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.title)
                                        .font(.subheadline.weight(event.isHighlight ? .semibold : .regular))
                                        .lineLimit(1)
                                    if !event.detail.isEmpty {
                                        Text(event.detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Wi-Fi 传歌")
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
                    .accessibilityLabel("关闭")
                }
                #endif
            }
            .onAppear {
                LumiaPlatform.setPreventDisplaySleep(true)
                server.start(localAudio: localAudio, playlists: playlists, player: player)
            }
            .onDisappear {
                server.stop()
                LumiaPlatform.setPreventDisplaySleep(false)
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 500, idealHeight: 600)
        #endif
    }

    private func statItem(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func generateQRCode(for string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
