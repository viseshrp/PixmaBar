import AppKit
import SwiftUI
import PixmaCore

@main
struct PixmaBarEntryPoint {
    static func main() {
        let app = NSApplication.shared
        let delegate = PixmaBarAppDelegate()
        app.delegate = delegate
        app.run()
    }
}

/// AppKit status-item + popover + Studio window lifecycle controller (modeled on `steipete/CodexBar`).
@MainActor
final class PixmaBarAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var store: PrinterStore!
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var studioWindow: NSWindow?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = PrinterStore()
        store.onMenuBarNeedsRedraw = { [weak self] in
            self?.redrawMenuBarIcon()
        }
        store.onOpenStudioWindow = { [weak self] tab in
            self?.openStudioWindow(selecting: tab)
        }
        store.onOpenSettingsWindow = { [weak self] in
            self?.openSettingsWindow()
        }

        setupMainMenu()
        setupStatusItem()
        redrawMenuBarIcon()

        // Open and activate the Studio Window as a regular foreground app FIRST so macOS
        // reliably shows the native Local Network "Allow" dialog. Closing the window
        // transitions cleanly back to menu-bar-only accessory mode.
        openStudioWindow(selecting: .overview)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.store.startDiscovery()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Stay alive in the menu bar when Studio window is closed!
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.stopLiveStreams()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openStudioWindow(selecting: nil)
        }
        return true
    }

    // MARK: - Menu Bar Status Item & Popover

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.imagePosition = .imageLeading
            button.toolTip = "PixmaBar — Canon MX490 Control Center"
        }

        let hosting = NSHostingController(rootView: MenuBarPopoverView(store: store))
        hosting.sizingOptions = [.preferredContentSize]

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = hosting
        popover = pop
    }

    private func redrawMenuBarIcon() {
        guard let button = statusItem?.button else { return }
        button.image = MenuBarIconRenderer.render(
            telemetry: store.telemetry,
            style: store.menuBarStyle,
            bwOnly: store.blackAndWhiteOnlyMode,
            hasAttentionWarning: store.hasEffectiveAttentionWarning
        )
        button.title = MenuBarIconRenderer.statusTitle(telemetry: store.telemetry, style: store.menuBarStyle)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.contentViewController?.view.layoutSubtreeIfNeeded()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            Task { await store.refreshAll(includeExtended: false) }
        }
    }

    // MARK: - Studio & Settings Windows

    private func openStudioWindow(selecting tab: StudioTab?) {
        popover?.performClose(nil)
        if let tab {
            if tab == .advanced && !store.showAdvancedFeatures {
                store.showAdvancedFeatures = true
            }
            store.selectedTab = tab
        }

        NSApp.setActivationPolicy(.regular)

        if let win = studioWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: StudioWindowView(store: store))
        let win = NSWindow(contentViewController: hosting)
        win.title = "PixmaBar Studio — Canon MX490"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.toolbarStyle = .unified

        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let initialWidth = min(1080, max(760, visible.width - 80))
        let initialHeight = min(720, max(540, visible.height - 80))
        win.setContentSize(NSSize(width: initialWidth, height: initialHeight))
        win.minSize = NSSize(width: 720, height: 520)
        win.center()
        win.delegate = self
        win.isReleasedWhenClosed = false
        studioWindow = win

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openSettingsWindow() {
        popover?.performClose(nil)
        if let win = settingsWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(store: store))
        let win = NSWindow(contentViewController: hosting)
        win.title = "PixmaBar Settings"
        win.styleMask = [.titled, .closable, .resizable]
        win.setContentSize(NSSize(width: 520, height: 460))
        win.minSize = NSSize(width: 460, height: 380)
        win.center()
        win.isReleasedWhenClosed = false
        settingsWindow = win

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) == studioWindow {
            // Return cleanly to menu-bar-only accessory mode when Studio window is closed
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                if self?.studioWindow?.isVisible != true && self?.settingsWindow?.isVisible != true {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    // MARK: - Standard macOS App Menu (⌘Q, ⌘W, ⌘,, ⌘O)

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)

        let appMenu = NSMenu(title: "PixmaBar")
        appMenu.addItem(withTitle: "Open Studio", action: #selector(menuOpenStudio), keyEquivalent: "o")
        appMenu.addItem(withTitle: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit PixmaBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuOpenStudio() { openStudioWindow(selecting: nil) }
    @objc private func menuOpenSettings() { openSettingsWindow() }
}
