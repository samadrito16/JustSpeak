import AppKit
import SwiftUI

@MainActor
final class MainWindowController {
    private var window: NSWindow?

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
        window?.close()
        window = nil
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "JustSpeak"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 740, height: 520)
        window.contentView = NSHostingView(
            rootView: SettingsView().environmentObject(AppModel.shared)
        )
        window.center()
        return window
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let mainWindow = MainWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // LSUIElement in the bundled Info.plist hides the Dock icon; this also covers `swift run`.
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        AppModel.shared.onMenuBarSymbolChange = { [weak self] symbol in
            self?.updateStatusIcon(symbol)
        }
        AppModel.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        mainWindow.close()
        AppModel.shared.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return false
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateStatusIcon(AppModel.shared.menuBarSymbol)
    }

    private func updateStatusIcon(_ symbol: String) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "JustSpeak")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Open JustSpeak", action: #selector(openMainWindow), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit", action: #selector(quitApp), keyEquivalent: "q")
            for item in menu.items { item.target = self }
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
            return
        }
        openMainWindow()
    }

    @objc private func openMainWindow() {
        mainWindow.show()
    }

    @objc private func quitApp() {
        AppModel.shared.quit()
    }
}

@MainActor
@main
struct JustSpeakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}
