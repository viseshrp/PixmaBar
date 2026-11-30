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
final class PixmaBarAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private struct MenuBarRenderKey: Equatable {
        let state: PrinterOperationalState
        let isPrinting: Bool
        let colorLevel: Int
        let blackLevel: Int
        let hasWarning: Bool
        let style: MenuBarDisplayStyle
        let bwOnly: Bool
    }

    private var store: PrinterStore!
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var studioWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var lastStudioFrame: NSRect?
    private var lastMenuBarKey: MenuBarRenderKey?
    private var workspaceObservers: [NSObjectProtocol] = []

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
        setupSleepWakeObservers()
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
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        store?.stopLiveStreams()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openStudioWindow(selecting: nil)
        }
        return true
    }

    private func setupSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.store?.setSystemSleeping(true)
            }
        })
        workspaceObservers.append(nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.store?.setSystemSleeping(false)
            }
        })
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
        pop.delegate = self
        pop.contentViewController = hosting
        popover = pop
    }

    private func redrawMenuBarIcon() {
        guard let button = statusItem?.button else { return }
        let key = MenuBarRenderKey(
            state: store.telemetry.operationalState,
            isPrinting: store.telemetry.operationalState == .processing || !store.telemetry.activeJobs.isEmpty,
            colorLevel: store.telemetry.colorCartridge?.levelPercent ?? -1,
            blackLevel: store.telemetry.blackCartridge?.levelPercent ?? -1,
            hasWarning: store.hasEffectiveAttentionWarning,
            style: store.menuBarStyle,
            bwOnly: store.blackAndWhiteOnlyMode
        )
        guard key != lastMenuBarKey else { return }
        lastMenuBarKey = key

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
            store.isPopoverVisible = true
            popover.contentViewController?.view.layoutSubtreeIfNeeded()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        store.isPopoverVisible = false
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
            store.isStudioWindowVisible = true
            return
        }

        let hosting = NSHostingController(rootView: StudioWindowView(store: store))
        let win = NSWindow(contentViewController: hosting)
        win.title = "PixmaBar Studio — Canon MX490"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.toolbarStyle = .unified

        if let saved = lastStudioFrame {
            win.setFrame(saved, display: false)
        } else {
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let initialWidth = min(1080, max(760, visible.width - 80))
            let initialHeight = min(720, max(540, visible.height - 80))
            win.setContentSize(NSSize(width: initialWidth, height: initialHeight))
            win.center()
        }
        win.minSize = NSSize(width: 720, height: 520)
        win.delegate = self
        win.isReleasedWhenClosed = false
        studioWindow = win

        store.isStudioWindowVisible = true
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
        win.setContentSize(NSSize(width: 520, height: 520))
        win.minSize = NSSize(width: 460, height: 420)
        win.center()
        win.delegate = self
        win.isReleasedWhenClosed = false
        settingsWindow = win

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if (notification.object as? NSWindow) == studioWindow {
            store.isStudioWindowVisible = false
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if (notification.object as? NSWindow) == studioWindow {
            store.isStudioWindowVisible = true
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win == studioWindow else { return }
        let visibleNow = win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
        if store.isStudioWindowVisible != visibleNow {
            store.isStudioWindowVisible = visibleNow
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win == studioWindow {
            lastStudioFrame = win.frame
            store.isStudioWindowVisible = false
            // Tear down Studio hosting hierarchy so Swift Charts / ViewGraph memory is immediately reclaimed
            win.delegate = nil
            win.contentViewController = nil
            studioWindow = nil

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                if self?.studioWindow?.isVisible != true && self?.settingsWindow?.isVisible != true {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        } else if win == settingsWindow {
            win.delegate = nil
            win.contentViewController = nil
            settingsWindow = nil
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
