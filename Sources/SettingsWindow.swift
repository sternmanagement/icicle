import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general, layout, snapping, windows, focus, hotCorners, clipboard, appearance, lockScreen, hotkeys, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .layout: return "Menu Bar Layout"
        case .snapping: return "Window Snapping"
        case .windows: return "Windows"
        case .focus: return "Focus & Meetings"
        case .hotCorners: return "Hot Corners"
        case .clipboard: return "Clipboard"
        case .appearance: return "Appearance"
        case .lockScreen: return "Lock Screen"
        case .hotkeys: return "Hotkeys"
        case .about: return "About"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "How hidden items appear and disappear."
        case .layout: return "Choose which icons stay in your menu bar."
        case .snapping: return "Drag a window to the top of the screen to pick a layout."
        case .windows: return "Switch, save and spot your windows."
        case .focus: return "A focus timer and your next meeting, right beside ❄."
        case .hotCorners: return "Push the pointer into a corner to make something happen."
        case .clipboard: return "Everything you've copied, one shortcut away."
        case .appearance: return "Give the menu bar some colour."
        case .lockScreen: return "A lock screen with music, timers, widgets and notifications."
        case .hotkeys: return "Keyboard shortcuts that work in any app."
        case .about: return "Icicle, a tidy menu bar for your Mac."
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .layout: return "menubar.rectangle"
        case .snapping: return "rectangle.split.2x2.fill"
        case .windows: return "macwindow.on.rectangle"
        case .focus: return "target"
        case .hotCorners: return "arrow.up.left.and.arrow.down.right"
        case .clipboard: return "doc.on.clipboard.fill"
        case .appearance: return "paintbrush.fill"
        case .lockScreen: return "lock.fill"
        case .hotkeys: return "command"
        case .about: return "snowflake"
        }
    }

    var colors: [Color] {
        switch self {
        case .general: return [Color(white: 0.62), Color(white: 0.45)]
        case .layout: return [Color(red: 0.36, green: 0.70, blue: 1.0), Color(red: 0.13, green: 0.45, blue: 0.95)]
        case .snapping: return [Color(red: 0.70, green: 0.48, blue: 1.0), Color(red: 0.47, green: 0.27, blue: 0.92)]
        case .windows: return [Color(red: 1.0, green: 0.45, blue: 0.55), Color(red: 0.90, green: 0.22, blue: 0.40)]
        case .focus: return [Color(red: 1.0, green: 0.42, blue: 0.36), Color(red: 0.88, green: 0.20, blue: 0.22)]
        case .hotCorners: return [Color(red: 0.30, green: 0.80, blue: 0.85), Color(red: 0.08, green: 0.55, blue: 0.70)]
        case .clipboard: return [Color(red: 0.36, green: 0.85, blue: 0.62), Color(red: 0.10, green: 0.62, blue: 0.45)]
        case .appearance: return [Color(red: 1.0, green: 0.78, blue: 0.30), Color(red: 0.98, green: 0.55, blue: 0.12)]
        case .lockScreen: return [Color(red: 0.50, green: 0.55, blue: 1.0), Color(red: 0.30, green: 0.30, blue: 0.85)]
        case .hotkeys: return [Color(red: 1.0, green: 0.62, blue: 0.30), Color(red: 0.96, green: 0.40, blue: 0.20)]
        case .about: return [Color(red: 0.50, green: 0.85, blue: 1.0), Color(red: 0.15, green: 0.50, blue: 0.90)]
        }
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab? = .general
}

final class SettingsWindowController {
    var showAllItems: (() -> Void)?
    let itemsModel = MenuBarItemsModel()

    private var window: NSWindow?
    private let navigation = SettingsNavigation()

    func show(tab: SettingsTab) {
        navigation.tab = tab
        if window == nil {
            let root = SettingsView(
                settings: .shared,
                navigation: navigation,
                itemsModel: itemsModel,
                showAllItems: { [weak self] in self?.showAllItems?() }
            )
            let hosting = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Icicle Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unified
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.center()
            // SwiftUI doesn't report the page disappearing when the window closes, so stop editing here.
            // Closing also lets go of the whole view tree: the lock screen preview would otherwise keep
            // redrawing offscreen, and its live data only stays fresh while a window is counted as open.
            Live.windows += 1
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                if let token { NotificationCenter.default.removeObserver(token) }
                self?.itemsModel.stopEditing()
                Live.windows -= 1
                self?.window = nil
                DispatchQueue.main.async {
                    window.contentViewController = nil
                    ImageCache.purge()
                }
            }
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if tab == .layout, AccessibilityAccess.isTrusted { itemsModel.startEditing() }
    }
}
