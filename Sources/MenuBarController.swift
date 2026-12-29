import AppKit
import Combine
import Foundation

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let settingsStore: SettingsStore
    private let library: WallpaperLibrary
    private let engine: WallpaperEngine
    private let onOpenWallpapers: () -> Void
    private let onQuit: () -> Void

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private let openWallpapersItem: NSMenuItem
    private let nextWallpaperItem: NSMenuItem
    private let changeAutomaticallyItem: NSMenuItem
    private let quitItem: NSMenuItem

    private var cancellables = Set<AnyCancellable>()

    init(
        settingsStore: SettingsStore,
        library: WallpaperLibrary,
        engine: WallpaperEngine,
        onOpenWallpapers: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
        self.library = library
        self.engine = engine
        self.onOpenWallpapers = onOpenWallpapers
        self.onQuit = onQuit

        self.openWallpapersItem = NSMenuItem(
            title: "Open Wallpapers",
            action: #selector(handleOpenWallpapers),
            keyEquivalent: ""
        )
        self.nextWallpaperItem = NSMenuItem(
            title: "Next Wallpaper",
            action: #selector(handleNextWallpaper),
            keyEquivalent: ""
        )
        self.changeAutomaticallyItem = NSMenuItem(
            title: "Change Automatically",
            action: #selector(handleToggleChangeAutomatically),
            keyEquivalent: ""
        )
        self.quitItem = NSMenuItem(
            title: "Quit",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )

        super.init()

        setupStatusItem()
        observeState()
        updateMenuState()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let image = NSImage(
                systemSymbolName: "photo.on.rectangle.angled",
                accessibilityDescription: "Mac Wallpaper Changer"
            ) {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "W"
            }
            button.toolTip = "Mac Wallpaper Changer"
        }

        menu.autoenablesItems = false
        menu.delegate = self

        openWallpapersItem.target = self
        nextWallpaperItem.target = self
        changeAutomaticallyItem.target = self
        quitItem.target = self

        menu.addItem(openWallpapersItem)
        menu.addItem(nextWallpaperItem)
        menu.addItem(changeAutomaticallyItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    private func observeState() {
        settingsStore.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateMenuState()
            }
            .store(in: &cancellables)

        library.$wallpapers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateMenuState()
            }
            .store(in: &cancellables)
    }

    private func updateMenuState() {
        changeAutomaticallyItem.state = settingsStore.settings.changeAutomatically ? .on : .off
        nextWallpaperItem.isEnabled = !library.wallpapers.isEmpty
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateMenuState()
    }

    @objc private func handleOpenWallpapers() {
        onOpenWallpapers()
    }

    @objc private func handleNextWallpaper() {
        engine.nextWallpaper()
    }

    @objc private func handleToggleChangeAutomatically() {
        let current = settingsStore.settings.changeAutomatically
        settingsStore.setChangeAutomatically(!current)
        updateMenuState()
    }

    @objc private func handleQuit() {
        onQuit()
    }

    func teardown() {
        cancellables.removeAll()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }
}
