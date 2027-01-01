import CoreGraphics
import Foundation
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
import IOKit.pwr_mgt
#endif

// MARK: - Cross-Platform App & System Helpers

enum LumiaPlatform {
    @MainActor
    static func copyToPasteboard(_ string: String) {
        #if os(iOS)
        UIPasteboard.general.string = string
        #elseif os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
        #endif
    }

    @MainActor
    static func dismissKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #elseif os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #endif
    }

    @MainActor
    static func openExternalURL(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #elseif os(macOS)
        NSWorkspace.shared.open(url)
        #endif
    }

    @MainActor
    static var isApplicationActive: Bool {
        #if os(iOS)
        return UIApplication.shared.applicationState == .active
        #elseif os(macOS)
        return NSApp?.isActive ?? true
        #endif
    }

    @MainActor
    static var isApplicationBackgrounded: Bool {
        #if os(iOS)
        return UIApplication.shared.applicationState == .background
        #elseif os(macOS)
        return false
        #endif
    }

    @MainActor
    static var isVoiceOverRunning: Bool {
        #if os(iOS)
        return UIAccessibility.isVoiceOverRunning
        #elseif os(macOS)
        return NSWorkspace.shared.isVoiceOverEnabled
        #endif
    }

    static var isPadOrDesktop: Bool {
        #if os(macOS)
        return true
        #else
        return MainActor.assumeIsolated { UIDevice.current.userInterfaceIdiom == .pad }
        #endif
    }

    #if os(macOS)
    @MainActor private static var sleepAssertionID: IOPMAssertionID = 0
    @MainActor private static var hasSleepAssertion: Bool = false
    #endif

    @MainActor
    static func setPreventDisplaySleep(_ prevent: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = prevent
        #elseif os(macOS)
        if prevent {
            guard !hasSleepAssertion else { return }
            let reason = "Lumia Lyrics Playback" as CFString
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &sleepAssertionID
            )
            hasSleepAssertion = (status == kIOReturnSuccess)
        } else if hasSleepAssertion {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
            hasSleepAssertion = false
        }
        #endif
    }

    @MainActor
    static func saveImage(_ image: UIImage, suggestedName: String = "Lumia-QR.png") -> Bool {
        #if os(iOS)
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        return true
        #elseif os(macOS)
        guard let pngData = image.pngData() else { return false }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try pngData.write(to: dest, options: .atomic)
                return true
            } catch {
                return false
            }
        }
        return false
        #endif
    }
}

// MARK: - macOS Compatibility Shims (Zero Runtime Impact on iOS)

#if os(macOS)
typealias UIImage = NSImage
typealias UIColor = NSColor
typealias UIFont = NSFont

extension NSImage {
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    var cgImage: CGImage? {
        var proposed = NSRect(origin: .zero, size: size)
        if let cg = cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
            return cg
        }
        if let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            return rep.cgImage
        }
        return nil
    }

    var scale: CGFloat { 1.0 }

    func pngData() -> Data? {
        guard let cg = self.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .png, properties: [:])
    }

    func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let cg = self.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}

extension Image {
    init(uiImage: NSImage) {
        self.init(nsImage: uiImage)
    }
}

extension NSColor {
    static var secondarySystemFill: NSColor {
        NSColor.quaternaryLabelColor
    }

    static var tertiarySystemFill: NSColor {
        NSColor.quinaryLabelColor
    }

    static var systemGroupedBackground: NSColor {
        NSColor.windowBackgroundColor
    }

    static var secondarySystemGroupedBackground: NSColor {
        NSColor.controlBackgroundColor
    }
}

extension Color {
    init(_ nsColor: NSColor) {
        self.init(nsColor: nsColor)
    }

    init(uiColor: NSColor) {
        self.init(nsColor: uiColor)
    }
}

enum LumiaNavigationBarTitleDisplayMode {
    case automatic
    case inline
    case large
}

enum LumiaTextInputAutocapitalization {
    case never
    case words
    case sentences
    case characters
}

enum LumiaKeyboardType {
    case `default`
    case URL
    case emailAddress
    case numberPad
}

enum LumiaHoverEffect {
    case automatic
    case highlight
    case lift
}

enum UserInterfaceSizeClass: Hashable {
    case compact
    case regular
}

enum EditMode: Hashable {
    case inactive
    case transient
    case active

    var isEditing: Bool { self != .inactive }
}

private struct LumiaEditModeKey: EnvironmentKey {
    static let defaultValue: Binding<EditMode>? = nil
}

extension EnvironmentValues {
    var horizontalSizeClass: UserInterfaceSizeClass? {
        get { .regular }
        set {}
    }

    var verticalSizeClass: UserInterfaceSizeClass? {
        get { .regular }
        set {}
    }

    var editMode: Binding<EditMode>? {
        get { self[LumiaEditModeKey.self] }
        set { self[LumiaEditModeKey.self] = newValue }
    }
}

extension ListStyle where Self == InsetListStyle {
    static var insetGrouped: InsetListStyle { .inset }
}

extension ToolbarPlacement {
    static var navigationBar: ToolbarPlacement { .windowToolbar }
}

extension View {
    func navigationBarTitleDisplayMode(_ mode: LumiaNavigationBarTitleDisplayMode) -> some View {
        self
    }

    func textInputAutocapitalization(_ autocapitalization: LumiaTextInputAutocapitalization?) -> some View {
        self
    }

    func keyboardType(_ type: LumiaKeyboardType) -> some View {
        self
    }

    func hoverEffect(_ effect: LumiaHoverEffect = .automatic) -> some View {
        modifier(LumiaMacHoverEffectModifier(effect: effect))
    }

    func statusBarHidden(_ hidden: Bool) -> some View {
        self
    }
}

private struct LumiaMacHoverEffectModifier: ViewModifier {
    let effect: LumiaHoverEffect
    @State private var isHovering: Bool = false

    func body(content: Content) -> some View {
        switch effect {
        case .lift:
            content
                .scaleEffect(isHovering ? 1.018 : 1.0)
                .animation(.easeOut(duration: 0.16), value: isHovering)
                .onHover { isHovering = $0 }
        case .highlight, .automatic:
            content
                .scaleEffect(isHovering ? 1.055 : 1.0)
                .brightness(isHovering ? 0.045 : 0)
                .animation(.easeOut(duration: 0.13), value: isHovering)
                .onHover { isHovering = $0 }
        }
    }
}

extension ToolbarItemPlacement {
    static var topBarLeading: ToolbarItemPlacement { .navigation }
    static var topBarTrailing: ToolbarItemPlacement { .automatic }
}
#endif

// MARK: - Cross-Platform Semantic List Style

extension View {
    @ViewBuilder
    func lumiaInsetGroupedListStyle() -> some View {
        #if os(iOS)
        self.listStyle(.insetGrouped)
        #else
        self.listStyle(.inset)
        #endif
    }

    @ViewBuilder
    func lumiaHiddenNavBarBackground() -> some View {
        #if os(iOS)
        self.toolbarBackground(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }

    @ViewBuilder
    func lumiaInteractiveScrollDismissKeyboard() -> some View {
        #if os(iOS)
        self.scrollDismissesKeyboard(.interactively)
        #else
        self
        #endif
    }
}
