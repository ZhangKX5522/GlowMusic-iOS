import AVFoundation
import MediaPlayer
import Observation
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
import CoreAudio
#endif

/// 系统音量双向实时统一控制器：
/// - iOS：KVO 监听 `AVAudioSession.outputVolume` + 隐蔽 `MPVolumeView` 驱动真实系统音量；
/// - macOS：原生 App 内音频增益控制（同步驱动 `AVPlayer.volume` 并持久化），同时通过 CoreAudio 实时读取系统当前音频输出设备名称。
@Observable
@MainActor
final class SystemVolumeController {
    static let shared = SystemVolumeController()

    private(set) var volume: Float
    private(set) var routeName: String

    @ObservationIgnored var onVolumeChanged: ((Float) -> Void)?
    @ObservationIgnored var onRouteChanged: ((String) -> Void)?

    @ObservationIgnored private var outputVolumeObservation: NSKeyValueObservation?
    @ObservationIgnored private var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    #if os(iOS)
    @ObservationIgnored private weak var boundVolumeView: MPVolumeView?
    @ObservationIgnored private weak var boundSlider: UISlider?
    #endif

    @ObservationIgnored private var isUserDragging: Bool = false
    @ObservationIgnored private var suppressExternalUntil: CFTimeInterval = 0
    @ObservationIgnored private var lastWrittenValue: Float = -1
    @ObservationIgnored private var lastWriteTimestamp: CFTimeInterval = 0

    @ObservationIgnored private let nowProvider: () -> CFTimeInterval
    @ObservationIgnored private let systemWriterOverride: ((Float) -> Void)?
    @ObservationIgnored private let observeSystemSession: Bool

    #if os(macOS)
    private static let macVolumeDefaultsKey = "lumia.mac.playerVolume.v1"
    #endif

    init(
        initialVolume: Float? = nil,
        initialRouteName: String? = nil,
        observeSystemSession: Bool = true,
        nowProvider: @escaping () -> CFTimeInterval = { CACurrentMediaTime() },
        systemWriter: ((Float) -> Void)? = nil
    ) {
        self.observeSystemSession = observeSystemSession
        self.nowProvider = nowProvider
        self.systemWriterOverride = systemWriter
        let initial = initialVolume ?? Self.readAudioSessionVolume()
        self.volume = Self.clampVolume(initial)
        self.routeName = initialRouteName ?? Self.readCurrentAudioRouteName()

        if observeSystemSession {
            startObservingSystemSession()
        }
    }

    deinit {
        outputVolumeObservation?.invalidate()
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    #if os(iOS)
    // MARK: - MPVolumeView Host Binding

    func attachVolumeView(_ view: MPVolumeView) {
        boundVolumeView = view
        boundSlider = Self.findSlider(in: view)
    }

    func detachVolumeView(_ view: MPVolumeView) {
        if boundVolumeView === view {
            boundVolumeView = nil
            boundSlider = nil
        }
    }
    #endif

    // MARK: - User Interactions

    func beginUserDrag() {
        isUserDragging = true
    }

    func setUserVolume(_ newValue: Float, forceCommit: Bool = false) {
        let clamped = Self.clampVolume(newValue)
        let now = nowProvider()
        volume = clamped
        onVolumeChanged?(clamped)
        suppressExternalUntil = now + 0.30

        let isBoundary = clamped <= 0.001 || clamped >= 0.999
        let movedEnough = abs(clamped - lastWrittenValue) >= 0.008
        let intervalElapsed = (now - lastWriteTimestamp) >= 0.018
        if forceCommit || isBoundary || (movedEnough && intervalElapsed) || lastWrittenValue < 0 {
            commitToSystem(clamped, at: now)
        }
    }

    func endUserDrag(finalValue: Float) {
        let clamped = Self.clampVolume(finalValue)
        let now = nowProvider()
        volume = clamped
        onVolumeChanged?(clamped)
        commitToSystem(clamped, at: now)
        isUserDragging = false
        suppressExternalUntil = now + 0.30
    }

    /// 点按左右喇叭图标做微调或边界直达
    @discardableResult
    func stepUserVolume(delta: Float) -> Float {
        let target = Self.clampVolume(volume + delta)
        let now = nowProvider()
        volume = target
        onVolumeChanged?(target)
        commitToSystem(target, at: now)
        suppressExternalUntil = now + 0.30
        return target
    }

    // MARK: - System Sync

    func refreshFromSystem() {
        guard observeSystemSession else { return }
        let updatedRoute = Self.readCurrentAudioRouteName()
        if updatedRoute != routeName {
            routeName = updatedRoute
            onRouteChanged?(updatedRoute)
        }
        #if os(iOS)
        handleExternalSystemVolume(Self.readAudioSessionVolume())
        #endif
    }

    /// 收到来自硬件音量键 / 控制中心 / 蓝牙耳机 / 路由切换的真实系统音量（公开供单测注入验证）
    func handleExternalSystemVolume(_ rawValue: Float, force: Bool = false) {
        let clamped = Self.clampVolume(rawValue)
        if !force {
            guard !isUserDragging else { return }
            guard nowProvider() >= suppressExternalUntil else { return }
        }
        guard abs(clamped - volume) >= 0.001 else { return }
        volume = clamped
        lastWrittenValue = clamped
        onVolumeChanged?(clamped)
    }

    private func commitToSystem(_ value: Float, at now: CFTimeInterval) {
        lastWrittenValue = value
        lastWriteTimestamp = now
        if let systemWriterOverride {
            systemWriterOverride(value)
            return
        }
        #if os(iOS)
        if boundSlider == nil, let view = boundVolumeView {
            boundSlider = Self.findSlider(in: view)
        }
        guard let slider = boundSlider else { return }
        if abs(slider.value - value) >= 0.0005 || value <= 0.001 || value >= 0.999 {
            slider.setValue(value, animated: false)
            slider.sendActions(for: .valueChanged)
        }
        #elseif os(macOS)
        UserDefaults.standard.set(value, forKey: Self.macVolumeDefaultsKey)
        #endif
    }

    private func startObservingSystemSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        outputVolumeObservation = session.observe(\.outputVolume, options: [.initial, .new]) { [weak self] observedSession, _ in
            let current = observedSession.outputVolume
            Task { @MainActor in
                self?.handleExternalSystemVolume(current)
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let updatedRoute = Self.readCurrentAudioRouteName()
                if updatedRoute != self.routeName {
                    self.routeName = updatedRoute
                    self.onRouteChanged?(updatedRoute)
                }
                self.handleExternalSystemVolume(Self.readAudioSessionVolume(), force: !self.isUserDragging)
            }
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshFromSystem()
            }
        }
        #elseif os(macOS)
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshFromSystem()
            }
        }
        #endif
    }

    private static func clampVolume(_ value: Float) -> Float {
        guard value.isFinite else { return 0.5 }
        return max(0.0, min(1.0, value))
    }

    static func readAudioSessionVolume() -> Float {
        #if os(iOS)
        let v = AVAudioSession.sharedInstance().outputVolume
        return clampVolume(v)
        #elseif os(macOS)
        if UserDefaults.standard.object(forKey: macVolumeDefaultsKey) != nil {
            return clampVolume(UserDefaults.standard.float(forKey: macVolumeDefaultsKey))
        }
        return 0.85
        #endif
    }

    static func readCurrentAudioRouteName() -> String {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if let first = outputs.first, !first.portName.isEmpty {
            return first.portName
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #elseif os(macOS)
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        if status == noErr, deviceID != kAudioObjectUnknown {
            var nameRef: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var nameAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceNameCFString,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let nameStatus = AudioObjectGetPropertyData(
                deviceID,
                &nameAddr,
                0,
                nil,
                &nameSize,
                &nameRef
            )
            if nameStatus == noErr, let name = nameRef?.takeRetainedValue() as String?, !name.isEmpty {
                return name
            }
        }
        return "Mac 扬声器"
        #endif
    }

    #if os(iOS)
    private static func findSlider(in root: UIView) -> UISlider? {
        for subview in root.subviews {
            if let slider = subview as? UISlider {
                return slider
            }
            if let nested = findSlider(in: subview) {
                return nested
            }
        }
        return nil
    }
    #endif
}

#if os(iOS)
/// 挂载到播放页视图树中的隐蔽原生 `MPVolumeView` 桥接器
struct SystemVolumeBridgeView: UIViewRepresentable {
    var controller: SystemVolumeController = .shared

    func makeUIView(context: Context) -> SystemVolumeHostUIView {
        let host = SystemVolumeHostUIView(controller: controller)
        return host
    }

    func updateUIView(_ uiView: SystemVolumeHostUIView, context: Context) {
        uiView.syncAttachment()
    }

    static func dismantleUIView(_ uiView: SystemVolumeHostUIView, coordinator: ()) {
        uiView.detach()
    }
}

final class SystemVolumeHostUIView: UIView {
    private let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private weak var controller: SystemVolumeController?

    init(controller: SystemVolumeController) {
        self.controller = controller
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = true
        alpha = 0.01

        volumeView.isUserInteractionEnabled = false
        volumeView.showsVolumeSlider = true
        volumeView.setMinimumVolumeSliderImage(UIImage(), for: .normal)
        volumeView.setMaximumVolumeSliderImage(UIImage(), for: .normal)
        volumeView.setVolumeThumbImage(UIImage(), for: .normal)
        volumeView.alpha = 0.01
        addSubview(volumeView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            syncAttachment()
        } else {
            detach()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        volumeView.frame = bounds
        if window != nil {
            syncAttachment()
        }
    }

    func syncAttachment() {
        controller?.attachVolumeView(volumeView)
    }

    func detach() {
        controller?.detachVolumeView(volumeView)
    }
}
#else
struct SystemVolumeBridgeView: View {
    var controller: SystemVolumeController = .shared
    var body: some View { Color.clear }
}
#endif
