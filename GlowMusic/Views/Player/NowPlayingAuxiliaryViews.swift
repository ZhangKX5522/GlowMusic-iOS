import AVFoundation
import SwiftUI


/// 实时双向同步系统硬件音量的原生手感滑块：
/// - 显示值严格对齐 `AVAudioSession.outputVolume`，硬件音量键 / 控制中心 / AirPods 调节时平滑跟随；
/// - 横向拖动时展开加粗轨道、触达 0% / 100% 端点触发系统同款 `.light` 轻震；
/// - 轻点左右喇叭图标可按步进微调系统音量。
struct NowPlayingVolumeSlider: View {
    @Environment(PlayerStore.self) private var player

    let onInteractionBegan: () -> Void
    let onInteractionEnded: () -> Void

    @State private var isDragging: Bool = false
    @State private var dragVolume: Float = 0.5
    @State private var hasRejectedCurrentDrag: Bool = false
    @State private var hasHitBoundaryHaptic: Bool = false

    var body: some View {
        let shownVolume = isDragging ? dragVolume : player.volume
        let ratio = CGFloat(min(1, max(0, shownVolume)))
        let barHeight: CGFloat = isDragging ? 11.0 : 6.0

        HStack(spacing: 10) {
            Button {
                let updated = player.stepVolume(delta: -0.08)
                if updated <= 0.001 {
                    HapticsManager.shared.sliderBoundary()
                } else {
                    HapticsManager.shared.sliderEngage()
                }
                onInteractionEnded()
            } label: {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isDragging && shownVolume <= 0.01 ? 0.96 : 0.62))
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("减小音量")

            GeometryReader { volGeo in
                let w = max(1, volGeo.size.width)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 0.28 : 0.24))
                        .frame(height: barHeight)
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 0.98 : 0.84))
                        .frame(width: max(0, w * ratio), height: barHeight)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .animation(isDragging ? nil : .spring(response: 0.22, dampingFraction: 0.86), value: ratio)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { val in
                            if hasRejectedCurrentDrag { return }
                            if !isDragging {
                                let absX = abs(val.translation.width)
                                let absY = abs(val.translation.height)
                                // 明显纵向滑动让位给系统下拉收起播放页，绝不误改音量
                                if absY > 10 && absY > absX * 1.35 {
                                    hasRejectedCurrentDrag = true
                                    return
                                }
                                // 横向移动超过 4pt 进入跟手滑块展开态；极短轻点留到 onEnded 一次提交
                                guard absX >= 4 else { return }
                                isDragging = true
                                hasHitBoundaryHaptic = false
                                onInteractionBegan()
                                player.beginVolumeDrag()
                                HapticsManager.shared.sliderEngage()
                            }
                            let r = Float(min(1, max(0, val.location.x / w)))
                            dragVolume = r
                            if r <= 0.004 || r >= 0.996 {
                                if !hasHitBoundaryHaptic {
                                    hasHitBoundaryHaptic = true
                                    HapticsManager.shared.sliderBoundary()
                                }
                            } else if r > 0.025 && r < 0.975 {
                                hasHitBoundaryHaptic = false
                            }
                            player.updateVolume(r)
                        }
                        .onEnded { val in
                            if hasRejectedCurrentDrag {
                                hasRejectedCurrentDrag = false
                                return
                            }
                            let finalVal = Float(min(1, max(0, val.location.x / w)))
                            if isDragging {
                                dragVolume = finalVal
                                isDragging = false
                                hasHitBoundaryHaptic = false
                                player.endVolumeDrag(finalVal)
                            } else if hypot(val.translation.width, val.translation.height) < 10 {
                                // 单点音量条直接平滑定位并触发轻震
                                dragVolume = finalVal
                                player.beginVolumeDrag()
                                player.endVolumeDrag(finalVal)
                                if finalVal <= 0.004 || finalVal >= 0.996 {
                                    HapticsManager.shared.sliderBoundary()
                                } else {
                                    HapticsManager.shared.sliderEngage()
                                }
                            }
                            onInteractionEnded()
                        }
                )
            }
            .frame(height: 24)
            .animation(.spring(response: 0.24, dampingFraction: 0.80), value: isDragging)

            Button {
                let updated = player.stepVolume(delta: 0.08)
                if updated >= 0.999 {
                    HapticsManager.shared.sliderBoundary()
                } else {
                    HapticsManager.shared.sliderEngage()
                }
                onInteractionEnded()
            } label: {
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isDragging && shownVolume >= 0.99 ? 0.96 : 0.62))
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("增大音量")
        }
        .onDisappear {
            if isDragging {
                isDragging = false
                player.endVolumeDrag(dragVolume)
            }
            hasRejectedCurrentDrag = false
            hasHitBoundaryHaptic = false
        }
    }
}

/// 独立播放进度条子视图：
/// - 仅支持横向相对拖动，彻底去掉单点跳转，避免听歌时误触进度条跳歌；
/// - 拖动期间实时同步逐字歌词高亮与滚动锚点，松手才真正提交音频 seek；
/// - 播放中由局部 `TimelineView(.animation(minimumInterval: 1/60))` 依据单调时钟锚点丝滑推进，
///   彻底消除周期轮询导致的进度条卡顿与秒数忽快忽慢；暂停、隐藏或退后台时自动休眠零开销。
struct NowPlayingProgressScrubber: View {
    @Environment(PlayerStore.self) private var player

    @Binding var isScrubbing: Bool
    let isVisible: Bool
    let onInteractionBegan: () -> Void
    let onInteractionEnded: () -> Void

    @State private var scrubPositionSec: Double = 0
    @State private var scrubStartSec: Double = 0
    @State private var scrubStartTranslationX: CGFloat = 0
    @State private var hasRejectedCurrentDrag: Bool = false
    @State private var hasHitBoundaryHaptic: Bool = false
    @State private var frozenTimeSec: Double = 0

    var body: some View {
        let anchor = player.progressAnchor
        let shouldAnimateSmoothly = isVisible && !isScrubbing && anchor.isAdvancing && player.isAppForeground

        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldAnimateSmoothly)) { _ in
            let dur = max(1.0, max(player.durationSec, anchor.durationSec))
            let hostNow = CACurrentMediaTime()
            let liveSec: Double = isVisible ? anchor.interpolatedTime(at: hostNow) : frozenTimeSec
            let shown = isScrubbing ? scrubPositionSec : liveSec
            let progress = min(1.0, max(0.0, shown / dur))
            let timeParts = PlaybackProgressAnchor.displayTimeComponents(positionSec: shown, durationSec: dur)

            VStack(spacing: 5) {
                GeometryReader { barGeo in
                    let w = max(1, barGeo.size.width)
                    let barHeight: CGFloat = isScrubbing ? 12.5 : 7.0
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(isScrubbing ? 0.28 : 0.22))
                            .frame(height: barHeight)
                        Capsule()
                            .fill(Color.white.opacity(isScrubbing ? 0.98 : 0.80))
                            .frame(width: max(0, w * progress), height: barHeight)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .local)
                            .onChanged { val in
                                if hasRejectedCurrentDrag { return }

                                if !isScrubbing {
                                    let absX = abs(val.translation.width)
                                    let absY = abs(val.translation.height)
                                    // 纵向擦碰直接忽略，只有明确横向拖动才进入进度条拖控
                                    if absY > absX * 1.35 {
                                        hasRejectedCurrentDrag = true
                                        return
                                    }
                                    let startSec = player.progressAnchor.interpolatedTime(at: CACurrentMediaTime())
                                    isScrubbing = true
                                    scrubStartSec = startSec
                                    scrubStartTranslationX = val.translation.width
                                    scrubPositionSec = startSec
                                    hasHitBoundaryHaptic = false
                                    onInteractionBegan()
                                    player.beginProgressScrubbing(initialSeconds: startSec)
                                    HapticsManager.shared.sliderEngage()
                                }

                                let deltaX = val.translation.width - scrubStartTranslationX
                                let rawTarget = scrubStartSec + Double(deltaX / w) * dur
                                let clamped = min(dur, max(0, rawTarget))

                                // 拖到 0:00 或曲尾边界后自动重锚，反方向回拉零死区并给轻触反馈
                                if rawTarget <= 0 {
                                    scrubStartSec = 0
                                    scrubStartTranslationX = val.translation.width
                                    if !hasHitBoundaryHaptic {
                                        hasHitBoundaryHaptic = true
                                        HapticsManager.shared.sliderBoundary()
                                    }
                                } else if rawTarget >= dur {
                                    scrubStartSec = dur
                                    scrubStartTranslationX = val.translation.width
                                    if !hasHitBoundaryHaptic {
                                        hasHitBoundaryHaptic = true
                                        HapticsManager.shared.sliderBoundary()
                                    }
                                } else {
                                    hasHitBoundaryHaptic = false
                                }

                                scrubPositionSec = clamped
                                player.previewProgressScrub(to: clamped)
                            }
                            .onEnded { val in
                                if hasRejectedCurrentDrag {
                                    hasRejectedCurrentDrag = false
                                    return
                                }
                                guard isScrubbing else { return }

                                let deltaX = val.translation.width - scrubStartTranslationX
                                let target = min(dur, max(0, scrubStartSec + Double(deltaX / w) * dur))
                                scrubPositionSec = target
                                frozenTimeSec = target
                                isScrubbing = false
                                hasHitBoundaryHaptic = false
                                player.endProgressScrubbing(commitSeconds: target)
                                onInteractionEnded()
                            }
                    )
                }
                .frame(height: 26)
                .animation(.spring(response: 0.25, dampingFraction: 0.80), value: isScrubbing)

                HStack {
                    Text(formatWholeSeconds(timeParts.elapsedSec))
                    Spacer()
                    if !player.qualityBadge.isEmpty {
                        Text(player.qualityBadge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.72))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    Spacer()
                    Text("-\(formatWholeSeconds(timeParts.remainingSec))")
                }
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(isScrubbing ? 0.90 : 0.62))
                .offset(y: isScrubbing ? 1.5 : 0)
                .animation(.spring(response: 0.25, dampingFraction: 0.80), value: isScrubbing)
            }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                frozenTimeSec = player.progressAnchor.interpolatedTime(at: CACurrentMediaTime())
            }
        }
        .onDisappear {
            hasRejectedCurrentDrag = false
            hasHitBoundaryHaptic = false
            if isScrubbing {
                isScrubbing = false
                player.endProgressScrubbing(commitSeconds: nil)
                onInteractionEnded()
            }
        }
    }
}
