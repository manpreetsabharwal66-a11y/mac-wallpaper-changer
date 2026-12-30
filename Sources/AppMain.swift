import AppKit
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let showWindowNotificationName = Notification.Name("com.local.mac-wallpaper-changer.showMainWindow")

    private var settingsStore: SettingsStore?
    private var wallpaperLibrary: WallpaperLibrary?
    private var wallpaperEngine: WallpaperEngine?
    private var wallpaperDownloader: WallpaperDownloader?
    private var menuBarController: MenuBarController?
    private var mainWindow: NSWindow?
    private var distributedObserver: NSObjectProtocol?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate

        let launchedInBackground = CommandLine.arguments.contains(LaunchAtLoginManager.backgroundLaunchArgument)
        app.setActivationPolicy(launchedInBackground ? .accessory : .regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchedInBackground = CommandLine.arguments.contains(LaunchAtLoginManager.backgroundLaunchArgument)

        // Never allow a second copy of the app to run.
        if activateExistingInstanceIfNeeded(launchedInBackground: launchedInBackground) {
            NSApp.terminate(nil)
            return
        }

        let store = SettingsStore()
        let library = WallpaperLibrary(settingsStore: store)
        let engine = WallpaperEngine(settingsStore: store, library: library)
        let downloader = WallpaperDownloader(settingsStore: store, library: library)
        let menuBar = MenuBarController(
            settingsStore: store,
            library: library,
            engine: engine,
            onOpenWallpapers: { [weak self] in
                self?.openMainWindow()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )

        self.settingsStore = store
        self.wallpaperLibrary = library
        self.wallpaperEngine = engine
        self.wallpaperDownloader = downloader
        self.menuBarController = menuBar

        observeSingleInstanceRequests()
        setupMainMenu()

        if !launchedInBackground {
            openMainWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let distributedObserver {
            DistributedNotificationCenter.default().removeObserver(distributedObserver)
            self.distributedObserver = nil
        }
        menuBarController?.teardown()
        wallpaperDownloader?.shutdown()
        wallpaperEngine?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    @objc private func openMainWindowAction() {
        openMainWindow()
    }

    private func openMainWindow() {
        guard let settingsStore, let wallpaperLibrary, let wallpaperEngine, let wallpaperDownloader else { return }

        let switchedFromAccessory = NSApp.activationPolicy() != .regular
        if switchedFromAccessory {
            NSApp.setActivationPolicy(.regular)
        }

        let window: NSWindow
        if let existing = mainWindow {
            window = existing
        } else {
            let rootView = WallpaperGridView(
                settingsStore: settingsStore,
                library: wallpaperLibrary,
                engine: wallpaperEngine,
                downloader: wallpaperDownloader
            )
            let hostingController = NSHostingController(rootView: rootView)
            let created = NSWindow(contentViewController: hostingController)
            created.title = "Mac Wallpaper Changer"
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.styleMask.insert(.fullSizeContentView)
            created.isMovableByWindowBackground = true
            created.setContentSize(NSSize(width: 1120, height: 740))
            created.minSize = NSSize(width: 840, height: 540)
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            self.mainWindow = created
            window = created
        }

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if switchedFromAccessory {
            DispatchQueue.main.async { [weak window] in
                window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func activateExistingInstanceIfNeeded(launchedInBackground: Bool) -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? LaunchAtLoginManager.launchAgentLabel
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let runningOthers = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }

        guard let existing = runningOthers.first else {
            return false
        }

        if !launchedInBackground {
            DistributedNotificationCenter.default().postNotificationName(
                Self.showWindowNotificationName,
                object: bundleID,
                userInfo: nil,
                deliverImmediately: true
            )
            existing.activate(options: [.activateIgnoringOtherApps])
        }
        return true
    }

    private func observeSingleInstanceRequests() {
        let bundleID = Bundle.main.bundleIdentifier ?? LaunchAtLoginManager.launchAgentLabel
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.showWindowNotificationName,
            object: bundleID,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.openMainWindow()
            }
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Quit Mac Wallpaper Changer",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        let openItem = NSMenuItem(
            title: "Open Wallpapers",
            action: #selector(openMainWindowAction),
            keyEquivalent: "1"
        )
        openItem.target = self
        windowMenu.addItem(openItem)
        windowMenu.addItem(
            withTitle: "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
