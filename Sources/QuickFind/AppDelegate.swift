import AppKit
import SwiftUI
import QuickFindCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var statusCountMenuItem: NSMenuItem?
    private var searchPanel: FloatingSearchPanel?
    private var settingsWindow: NSWindow?
    private let viewModel = SearchViewModel()
    private let hotkeyManager = HotkeyManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep app in menu bar without cluttering Dock
        NSApp.setActivationPolicy(.accessory)

        setupMainMenu()
        setupMenuBar()
        setupSearchPanel()
        setupHotkeys()
        setupWorkspaceObservers()

        viewModel.startIndexing()

        // Show the search bar immediately on first launch so user sees it right away
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.showSearchPanel()
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 QuickFind", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSearchPanel()
        return true
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "bolt.magnifyingglass", accessibilityDescription: "QuickFind")
                ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "QuickFind")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "QuickFind 极速搜索"
        }

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "打开搜索窗口", action: #selector(menuOpenSearch), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let countItem = NSMenuItem(title: "正在准备索引…", action: nil, keyEquivalent: "")
        countItem.isEnabled = false
        self.statusCountMenuItem = countItem
        menu.addItem(countItem)

        menu.addItem(.separator())

        let rebuildItem = NSMenuItem(title: "立即重建索引", action: #selector(menuRebuildIndex), keyEquivalent: "r")
        rebuildItem.target = self
        menu.addItem(rebuildItem)

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 QuickFind", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item

        // Keep status menu index count fresh
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let count = SearchView.formatCount(self.viewModel.indexedCount)
                if self.viewModel.isScanning {
                    self.statusCountMenuItem?.title = "正在索引：\(count) 项…"
                } else {
                    self.statusCountMenuItem?.title = "已索引：\(count) 项（实时监听）"
                }
            }
        }
    }

    // MARK: - Floating Search Panel

    private func setupSearchPanel() {
        let rootView = SearchView(vm: viewModel) { [weak self] interactiveHeight in
            self?.searchPanel?.updateInteractiveHeight(interactiveHeight)
        }

        let panel = FloatingSearchPanel(rootView: rootView) { [weak self] in
            self?.viewModel.onPanelDidHide()
        }
        self.searchPanel = panel

        viewModel.onDismissPanel = { [weak self] restorePrev in
            guard let self else { return }
            if restorePrev {
                self.searchPanel?.dismiss(restorePreviousApp: true, animated: true) { [weak self] in
                    self?.viewModel.playDismissAnimation()
                }
            } else {
                self.searchPanel?.dismiss(restorePreviousApp: false, animated: false)
            }
        }

        viewModel.onOpenSettings = { [weak self] in
            self?.searchPanel?.dismiss(restorePreviousApp: false)
            self?.showSettingsWindow()
        }

        viewModel.onRequestAccessibility = { [weak self] in
            self?.hotkeyManager.requestAccessibilityPermissionPrompt()
            self?.hotkeyManager.openAccessibilitySystemSettings()
        }

        viewModel.onSettingsChanged = { [weak self] newSettings in
            self?.hotkeyManager.configure(
                mode: newSettings.hotkeyMode,
                enableFallbackOptionSpace: newSettings.enableFallbackOptionSpace
            )
        }
    }

    // MARK: - Global Hotkeys

    private func setupHotkeys() {
        hotkeyManager.onTrigger = { [weak self] in
            self?.toggleSearchPanel()
        }
        hotkeyManager.onAccessibilityChanged = { [weak self] granted in
            self?.viewModel.hasAccessibilityPermission = granted
        }
        hotkeyManager.configure(
            mode: viewModel.settings.hotkeyMode,
            enableFallbackOptionSpace: viewModel.settings.enableFallbackOptionSpace
        )
        viewModel.hasAccessibilityPermission = hotkeyManager.hasAccessibilityPermission
    }

    // MARK: - External Volume Mount / Unmount Observers

    private func setupWorkspaceObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            self,
            selector: #selector(handleVolumesChanged),
            name: NSWorkspace.didMountNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(handleVolumesChanged),
            name: NSWorkspace.didUnmountNotification,
            object: nil
        )
    }

    @objc private func handleVolumesChanged() {
        guard viewModel.settings.includeExternalVolumes else { return }
        viewModel.indexer.rebuildIndex()
    }

    // MARK: - Panel & Settings Presentation

    private func toggleSearchPanel() {
        guard let panel = searchPanel else { return }
        if panel.isVisible && panel.isKeyWindow {
            panel.dismiss(restorePreviousApp: true, animated: true) { [weak self] in
                self?.viewModel.playDismissAnimation()
            }
        } else {
            showSearchPanel()
        }
    }

    private func showSearchPanel() {
        hotkeyManager.refreshAccessibilityStatus()
        viewModel.onPanelWillShow()
        searchPanel?.present()
        viewModel.playEntranceAnimation()
    }

    private func showSettingsWindow() {
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 470),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "QuickFind 偏好设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView(vm: viewModel))
        self.settingsWindow = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Menu Actions

    @objc private func menuOpenSearch() {
        showSearchPanel()
    }

    @objc private func menuRebuildIndex() {
        viewModel.rebuildIndex()
    }

    @objc private func menuOpenSettings() {
        showSettingsWindow()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
