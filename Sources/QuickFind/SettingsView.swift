import AppKit
import ServiceManagement
import SwiftUI
import QuickFindCore

struct SettingsView: View {
    @ObservedObject var vm: SearchViewModel
    @State private var newExcludedFolder: String = ""
    @State private var launchAtLoginError: String?

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("通用与快捷键", systemImage: "command")
                }

            indexTab
                .tabItem {
                    Label("索引范围", systemImage: "folder.badge.gearshape")
                }

            syntaxHelpTab
                .tabItem {
                    Label("搜索技巧", systemImage: "sparkles")
                }
        }
        .frame(width: 580, height: 470)
    }

    // MARK: - General Tab

    private var generalTab: some View {
        Form {
            Section("全局呼出快捷键") {
                Picker("呼出方式", selection: Binding(
                    get: { vm.settings.hotkeyMode },
                    set: { newMode in
                        var s = vm.settings
                        s.hotkeyMode = newMode
                        vm.updateSettings(s, rebuildIfNeeded: false)
                    }
                )) {
                    ForEach(HotkeyTriggerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                if vm.settings.hotkeyMode == .commandSpace {
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                        Text("如按 ⌘ + Space 仍弹出系统聚焦搜索，请在「键盘快捷键 → 聚焦」中取消勾选 ⌘ + Space")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("打开键盘设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }

                if vm.settings.hotkeyMode.requiresAccessibilityForGlobalTap {
                    Toggle("同时保留 Option + Space 备用呼出（无需任何系统权限）", isOn: Binding(
                        get: { vm.settings.enableFallbackOptionSpace },
                        set: { value in
                            var s = vm.settings
                            s.enableFallbackOptionSpace = value
                            vm.updateSettings(s, rebuildIfNeeded: false)
                        }
                    ))

                    HStack(spacing: 10) {
                        Image(systemName: vm.hasAccessibilityPermission ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(vm.hasAccessibilityPermission ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.hasAccessibilityPermission ? "已获得辅助功能权限，双击快捷键全局生效" : "尚未授予辅助功能权限")
                                .font(.system(size: 12.5, weight: .medium))
                            if !vm.hasAccessibilityPermission {
                                Text("macOS 要求辅助功能权限才能在其它软件中监听「双击 ⌘/⌥」")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if !vm.hasAccessibilityPermission {
                            Button("打开系统授权") {
                                vm.onRequestAccessibility?()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("界面与启动") {
                Toggle("默认展开右侧快速预览面板", isOn: Binding(
                    get: { vm.settings.showPreviewByDefault },
                    set: { value in
                        var s = vm.settings
                        s.showPreviewByDefault = value
                        vm.isPreviewVisible = value
                        vm.updateSettings(s, rebuildIfNeeded: false)
                    }
                ))

                Toggle("登录 macOS 时自动启动 QuickFind", isOn: Binding(
                    get: { vm.settings.launchAtLogin },
                    set: { value in
                        applyLaunchAtLogin(enabled: value)
                    }
                ))

                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    // MARK: - Index Tab

    private var indexTab: some View {
        Form {
            Section("当前索引状态") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("已建立本地索引：\(SearchView.formatCount(vm.indexedCount)) 个项目")
                            .font(.system(size: 13, weight: .semibold))
                        if let date = vm.lastIndexedAt {
                            Text("最近同步：\(date.formatted(date: .abbreviated, time: .standard))（文件变动自动实时更新）")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("正在扫描磁盘目录…")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        vm.rebuildIndex()
                    } label: {
                        if vm.isScanning {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("索引中…")
                            }
                        } else {
                            Label("立即重建", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(vm.isScanning)
                }
            }

            Section("索引目录") {
                ForEach(vm.settings.indexedRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.blue)
                        Text(root)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            var s = vm.settings
                            s.indexedRoots.removeAll { $0 == root }
                            vm.updateSettings(s)
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.settings.indexedRoots.count <= 1)
                    }
                }

                HStack {
                    Button {
                        pickFolderToAdd()
                    } label: {
                        Label("添加文件夹…", systemImage: "plus")
                    }
                    Spacer()
                }
            }

            Section("扫描规则") {
                Toggle("自动索引外接移动硬盘 / U 盘（/Volumes）", isOn: Binding(
                    get: { vm.settings.includeExternalVolumes },
                    set: { val in
                        var s = vm.settings
                        s.includeExternalVolumes = val
                        vm.updateSettings(s)
                    }
                ))

                Toggle("包含 iCloud 云盘文档", isOn: Binding(
                    get: { vm.settings.includeICloudDrive },
                    set: { val in
                        var s = vm.settings
                        s.includeICloudDrive = val
                        vm.updateSettings(s)
                    }
                ))

                Toggle("忽略 ~/Library 系统缓存与配置目录（推荐开启）", isOn: Binding(
                    get: { vm.settings.excludeHomeLibrary },
                    set: { val in
                        var s = vm.settings
                        s.excludeHomeLibrary = val
                        vm.updateSettings(s)
                    }
                ))

                Toggle("包含隐藏文件与点目录（以 . 开头）", isOn: Binding(
                    get: { vm.settings.includeHiddenFiles },
                    set: { val in
                        var s = vm.settings
                        s.includeHiddenFiles = val
                        vm.updateSettings(s)
                    }
                ))
            }

            Section("排除的目录名") {
                HStack {
                    TextField("输入要跳过的目录名（例如 node_modules）", text: $newExcludedFolder)
                        .textFieldStyle(.roundedBorder)
                    Button("添加") {
                        let trimmed = newExcludedFolder.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, !vm.settings.excludedFolderNames.contains(trimmed) else { return }
                        var s = vm.settings
                        s.excludedFolderNames.append(trimmed)
                        newExcludedFolder = ""
                        vm.updateSettings(s)
                    }
                    Button("恢复默认") {
                        var s = vm.settings
                        s.excludedFolderNames = AppSettings.defaultExcludedFolderNames
                        vm.updateSettings(s)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(vm.settings.excludedFolderNames, id: \.self) { folder in
                            HStack(spacing: 4) {
                                Text(folder)
                                    .font(.system(size: 11))
                                Button {
                                    var s = vm.settings
                                    s.excludedFolderNames.removeAll { $0 == folder }
                                    vm.updateSettings(s)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.08))
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    // MARK: - Syntax Help Tab

    private var syntaxHelpTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("像 Listary 一样用键盘极速搜索")
                    .font(.system(size: 15, weight: .semibold))

                helpCard(title: "搜索语法", rows: [
                    ("拼音 / 首字母", "输入 jh 或 jihua 可直接匹配「计划表.xlsx」；输入 wx 搜「微信」"),
                    ("空格多词组合", "输入 2026 策划 同时匹配包含两个关键词的文件或所在目录"),
                    ("按后缀过滤", "输入 .xlsx 或 ext:pdf 只看指定格式文件"),
                    ("只搜文件夹", "输入 f:文档 或 dir:github 只匹配文件夹"),
                    ("只搜应用程序", "输入 app:chr 或按 ⌘2 切换到应用分类"),
                    ("按路径片段搜", "输入 github/quick 跨文件夹和文件名匹配路径")
                ])

                helpCard(title: "常用操作快捷键", rows: [
                    ("↩ (回车)", "打开选中文件、文件夹或启动应用"),
                    ("⌘ + ↩", "在访达（Finder）中直接定位到该文件"),
                    ("⇧ + Space / ⌘Y / Tab", "展开或收起原生 Quick Look 快速预览面板"),
                    ("→ 或 ⌘K", "打开文件动作菜单（打开 / 复制 / 终端 / 废纸篓）"),
                    ("⌘⇧C（或未选中文字时 ⌘C）", "复制文件完整路径"),
                    ("⌥⌘C", "复制文件实体，可直接 ⌘V 粘贴到微信或访达"),
                    ("⌘T", "在终端中打开该文件所在目录"),
                    ("⌘1 ~ ⌘6", "快速切换分类（全部 / 应用 / 文件夹 / 文档 / 图片 / 代码）")
                ])
            }
            .padding(20)
        }
    }

    private func helpCard(title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                    HStack(alignment: .top, spacing: 12) {
                        Text(row.0)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .frame(width: 170, alignment: .leading)
                            .foregroundStyle(Color.accentColor)
                        Text(row.1)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    if idx < rows.count - 1 {
                        Divider().opacity(0.4)
                    }
                }
            }
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func pickFolderToAdd() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加到索引"
        if panel.runModal() == .OK {
            var s = vm.settings
            var added = false
            for url in panel.urls {
                let p = url.standardizedFileURL.path
                if !s.indexedRoots.contains(p) {
                    s.indexedRoots.append(p)
                    added = true
                }
            }
            if added {
                vm.updateSettings(s)
            }
        }
    }

    private func applyLaunchAtLogin(enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            var s = vm.settings
            s.launchAtLogin = enabled
            vm.updateSettings(s, rebuildIfNeeded: false)
        } catch {
            launchAtLoginError = "无法修改开机自启状态：\(error.localizedDescription)"
        }
    }
}
