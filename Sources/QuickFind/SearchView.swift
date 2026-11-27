import AppKit
import SwiftUI
import QuickFindCore

struct SearchView: View {
    @ObservedObject var vm: SearchViewModel
    var onInteractiveHeightChange: (CGFloat) -> Void

    @Namespace private var glassNamespace
    @State private var hoveredPath: String?
    @State private var hoveredModeID: String?

    private let contentWidth: CGFloat = 760
    private let sidePad: CGFloat = 28
    private let topPad: CGFloat = 20
    private let barHeight: CGFloat = 54
    private let gapBetweenBarAndCard: CGFloat = 12
    private let fixedResultsCardHeight: CGFloat = 436

    private var needsAccessibilityBanner: Bool {
        vm.settings.hotkeyMode.requiresAccessibilityForGlobalTap && !vm.hasAccessibilityPermission
    }

    private var interactiveTopHeight: CGFloat {
        var h = topPad + barHeight + 24
        if needsAccessibilityBanner {
            h += 10 + 36
        }
        if vm.isExpanded {
            h += gapBetweenBarAndCard + fixedResultsCardHeight + 16
        }
        return min(FloatingSearchPanel.fixedHeight, h)
    }

    private struct QuickModeItem: Identifiable {
        let id: String
        let category: SearchCategory
        let icon: String
        let label: String
        let shortcut: String
    }

    private let quickModes: [QuickModeItem] = [
        QuickModeItem(id: "mode_apps", category: .apps, icon: "square.grid.2x2", label: "应用", shortcut: "⌘2"),
        QuickModeItem(id: "mode_folders", category: .folders, icon: "folder", label: "文件夹", shortcut: "⌘3"),
        QuickModeItem(id: "mode_docs", category: .documents, icon: "doc.text", label: "文稿", shortcut: "⌘4"),
        QuickModeItem(id: "mode_images", category: .images, icon: "photo", label: "图像", shortcut: "⌘5")
    ]

    var body: some View {
        VStack(spacing: gapBetweenBarAndCard) {
            // Detached Top Row: pinned rock-solid at the top — never affected by results/typing animations
            topFloatingRow
                .scaleEffect(vm.isStageVisible ? 1.0 : 0.92, anchor: .top)
                .offset(y: vm.isStageVisible ? 0 : -10)
                .opacity(vm.isStageVisible ? 1.0 : 0.0)

            // Optional detached Accessibility Banner (only when Double-Tap mode needs permission)
            if needsAccessibilityBanner {
                accessibilityBannerPill
                    .transition(.opacity)
            }

            // Detached Floating Results Glass Card (fixed height so typing never causes vertical jitter!)
            ZStack(alignment: .top) {
                if vm.isExpanded {
                    detachedResultsCard
                        .frame(width: contentWidth, height: fixedResultsCardHeight)
                        .opacity(vm.isStageVisible ? 1.0 : 0.0)
                        .transition(
                            .asymmetric(
                                insertion: .opacity
                                    .combined(with: .scale(scale: 0.97, anchor: .top))
                                    .combined(with: .offset(y: -10)),
                                removal: .opacity
                                    .combined(with: .scale(scale: 0.98, anchor: .top))
                                    .combined(with: .offset(y: -6))
                            )
                        )
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: vm.isExpanded)

            Spacer(minLength: 0)
        }
        .frame(width: contentWidth, alignment: .top)
        .padding(.horizontal, sidePad)
        .padding(.top, topPad)
        .frame(width: FloatingSearchPanel.fixedWidth, height: FloatingSearchPanel.fixedHeight, alignment: .top)
        .onChange(of: interactiveTopHeight) { _, newH in
            onInteractiveHeightChange(newH)
        }
        .onAppear {
            onInteractiveHeightChange(interactiveTopHeight)
        }
    }

    // MARK: - Top Detached Row (Search Capsule + Peeling Liquid Glass Mode Bubbles)

    @ViewBuilder
    private var topFloatingRow: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 24) {
                topFloatingRowContent
            }
        } else {
            topFloatingRowContent
        }
    }

    private var topFloatingRowContent: some View {
        HStack(spacing: 8) {
            searchCapsule
                .frame(maxWidth: .infinity)
                .frame(height: barHeight)
                .modifier(LiquidGlassCapsuleModifier(id: "search_capsule", namespace: glassNamespace))
                .padding(.trailing, vm.areBubblesExpanded ? 4 : 0)

            if vm.areBubblesExpanded {
                ForEach(Array(quickModes.enumerated()), id: \.element.id) { index, item in
                    detachedModeBubble(item, staggerIndex: index)
                        .transition(
                            .asymmetric(
                                insertion: .opacity
                                    .combined(with: .scale(scale: 0.4, anchor: .leading))
                                    .combined(with: .offset(x: -CGFloat(index + 1) * 18)),
                                removal: .opacity
                                    .combined(with: .scale(scale: 0.5, anchor: .leading))
                                    .combined(with: .offset(x: -24))
                            )
                        )
                }

                detachedSettingsBubble
                    .transition(
                        .asymmetric(
                            insertion: .opacity
                                .combined(with: .scale(scale: 0.4, anchor: .leading))
                                .combined(with: .offset(x: -90)),
                            removal: .opacity
                                .combined(with: .scale(scale: 0.5, anchor: .leading))
                                .combined(with: .offset(x: -24))
                        )
                    )
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.80), value: vm.selectedCategory)
        .frame(width: contentWidth, height: barHeight)
    }

    private var searchCapsule: some View {
        HStack(spacing: 11) {
            Group {
                if vm.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
            }
            .help(vm.isScanning ? "正在后台更新索引（已扫描 \(Self.formatCount(vm.indexedCount)) 项）" : "已实时索引 \(Self.formatCount(vm.indexedCount)) 项")

            NativeSearchField(
                text: $vm.query,
                placeholder: vm.selectedCategory == .all ? "聚焦搜索" : "搜索\(vm.selectedCategory.title)…",
                focusToken: vm.focusToken,
                callbacks: SearchKeyCallbacks(
                    onMoveUp: { vm.moveSelection(delta: -1) },
                    onMoveDown: { vm.moveSelection(delta: 1) },
                    onReturn: { cmd in vm.handleReturn(commandPressed: cmd) },
                    onEscape: { vm.handleEscape() },
                    onTogglePreview: { vm.togglePreview() },
                    onToggleActionMenu: { vm.toggleActionMenu() },
                    onCloseActionMenu: { vm.isActionMenuVisible = false },
                    onCopyPath: {
                        if let entry = vm.selectedResult?.entry {
                            vm.perform(action: .copyPath, on: entry)
                        }
                    },
                    onCopyFile: {
                        if let entry = vm.selectedResult?.entry {
                            vm.perform(action: .copyFile, on: entry)
                        }
                    },
                    onOpenInTerminal: {
                        if let entry = vm.selectedResult?.entry {
                            vm.perform(action: .openInTerminal, on: entry)
                        }
                    },
                    onMoveToTrash: {
                        if let entry = vm.selectedResult?.entry {
                            vm.perform(action: .moveToTrash, on: entry)
                        }
                    },
                    onSelectCategoryDigit: { digit in
                        vm.selectCategory(digit: digit)
                    },
                    onSpacePreviewWhenEmpty: {
                        if !vm.isExpanded {
                            vm.isRecentsExpanded = true
                        } else {
                            vm.togglePreview()
                        }
                    },
                    isActionMenuOpen: { vm.isActionMenuVisible },
                    hasResults: { !vm.results.isEmpty }
                )
            )
            .frame(height: 28)

            // Keep clear button's footprint permanently reserved so typing never shifts the text field
            Button {
                vm.query = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .opacity(vm.query.isEmpty ? 0 : 1)
            .allowsHitTesting(!vm.query.isEmpty)
            .help("清空输入")
        }
        .padding(.horizontal, 18)
    }

    private func detachedModeBubble(_ item: QuickModeItem, staggerIndex: Int) -> some View {
        let active = vm.selectedCategory == item.category
        let hovered = hoveredModeID == item.id

        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.76)) {
                vm.toggleCategory(item.category)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: item.icon)
                    .font(.system(size: 15, weight: active ? .semibold : .regular))
                if active {
                    Text(item.label)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .foregroundStyle(active ? .white : .primary.opacity(hovered ? 0.98 : 0.78))
            .padding(.horizontal, active ? 13 : 0)
            .frame(minWidth: barHeight - 6, minHeight: barHeight - 6)
            .frame(height: barHeight - 6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(
            LiquidGlassBubbleModifier(
                id: item.id,
                namespace: glassNamespace,
                isActive: active,
                isPill: active
            )
        )
        .scaleEffect(hovered && !active ? 1.07 : 1.0)
        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: hovered)
        .animation(.spring(response: 0.34, dampingFraction: 0.72).delay(Double(staggerIndex) * 0.025), value: vm.areBubblesExpanded)
        .onHover { isOver in
            hoveredModeID = isOver ? item.id : (hoveredModeID == item.id ? nil : hoveredModeID)
        }
        .help("\(item.label) (\(item.shortcut))")
    }

    private var detachedSettingsBubble: some View {
        let hovered = hoveredModeID == "mode_settings"
        return Button {
            vm.onOpenSettings?()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.primary.opacity(hovered ? 0.98 : 0.72))
                .frame(width: barHeight - 6, height: barHeight - 6)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(
            LiquidGlassBubbleModifier(
                id: "mode_settings",
                namespace: glassNamespace,
                isActive: false,
                isPill: false
            )
        )
        .scaleEffect(hovered ? 1.07 : 1.0)
        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: hovered)
        .onHover { isOver in
            hoveredModeID = isOver ? "mode_settings" : (hoveredModeID == "mode_settings" ? nil : hoveredModeID)
        }
        .help("偏好设置")
    }

    // MARK: - Optional Detached Accessibility Banner

    private var accessibilityBannerPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.circle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 13))

            Text("全局「\(vm.settings.hotkeyMode.title)」需授权辅助功能；未授权前可用 ⌥Space 呼出")
                .font(.system(size: 11.5))
                .foregroundStyle(.primary.opacity(0.9))
                .lineLimit(1)

            Spacer()

            Button("一键授权") {
                vm.onRequestAccessibility?()
            }
            .font(.system(size: 11, weight: .semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(.horizontal, 16)
        .frame(width: contentWidth, height: 36)
        .modifier(LiquidGlassCardModifier(cornerRadius: 18))
    }

    // MARK: - Detached Results Liquid Glass Card

    private var detachedResultsCard: some View {
        VStack(spacing: 0) {
            if vm.results.isEmpty {
                emptyResultsView
            } else {
                HStack(spacing: 0) {
                    groupedResultsList
                        .frame(width: (vm.isPreviewVisible || vm.isActionMenuVisible) ? 316 : nil)
                        .frame(maxWidth: (vm.isPreviewVisible || vm.isActionMenuVisible) ? 316 : .infinity, maxHeight: .infinity)

                    if vm.isActionMenuVisible, let entry = vm.selectedResult?.entry {
                        Divider().opacity(0.4)
                        actionInspectorView(for: entry)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity)
                    } else if vm.isPreviewVisible, let entry = vm.selectedResult?.entry {
                        Divider().opacity(0.4)
                        spotlightPreviewPane(for: entry)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity)
                    }
                }
            }

            Divider().opacity(0.32)

            spotlightFooter
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .modifier(LiquidGlassCardModifier(cornerRadius: 24))
    }

    private var emptyResultsView: some View {
        VStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.secondary.opacity(0.65))
            if vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && vm.isRecentsExpanded {
                Text("暂无最近打开记录")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("输入文件名、中文拼音首字母或 .pdf 开始搜索")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary.opacity(0.8))
            } else {
                Text("无搜索结果")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(vm.isScanning ? "索引仍在后台更新中…" : "尝试换个关键词、拼音首字母，或点右侧气泡切换分类")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left Grouped Spotlight List

    private var groupedResultsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(vm.sections) { section in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.top, section.id == vm.sections.first?.id ? 10 : 12)
                                .padding(.bottom, 2)

                            ForEach(section.items, id: \.result.id) { item in
                                let isTopHit = (section.id == "top_hit")
                                SpotlightResultRow(
                                    result: item.result,
                                    isTopHit: isTopHit,
                                    isSelected: item.flatIndex == vm.selectedIndex,
                                    isHovered: hoveredPath == item.result.entry.path,
                                    onSelect: {
                                        vm.selectedIndex = item.flatIndex
                                        vm.isActionMenuVisible = false
                                    },
                                    onOpen: {
                                        vm.selectedIndex = item.flatIndex
                                        vm.perform(action: .open, on: item.result.entry)
                                    },
                                    onAction: { action in
                                        vm.selectedIndex = item.flatIndex
                                        vm.perform(action: action, on: item.result.entry)
                                    }
                                )
                                .id(item.result.id)
                                .onHover { hovering in
                                    hoveredPath = hovering ? item.result.entry.path : (hoveredPath == item.result.entry.path ? nil : hoveredPath)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .onChange(of: vm.selectedIndex) { _, newIdx in
                if newIdx >= 0 && newIdx < vm.results.count {
                    withAnimation(.easeOut(duration: 0.08)) {
                        proxy.scrollTo(vm.results[newIdx].id, anchor: .center)
                    }
                }
            }
        }
    }

    // MARK: - Right Authentic Spotlight Preview Inspector

    private func spotlightPreviewPane(for entry: IndexedEntry) -> some View {
        VStack(spacing: 0) {
            if entry.isApplication || entry.isDirectory {
                VStack(spacing: 10) {
                    Spacer(minLength: 8)
                    Image(nsImage: IconCache.shared.largeIcon(forPath: entry.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 112, height: 112)
                        .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 7)

                    Text(entry.displayName)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)

                    Text(entry.isApplication ? "应用程序" : "文件夹")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    QuickLookPreviewView(url: URL(fileURLWithPath: entry.path))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 10)

                    VStack(spacing: 2) {
                        Text(entry.displayName)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 18)

                        Text("\(kindLabel(for: entry))  ·  \(Self.formatSize(entry.size))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
                .opacity(0.35)
                .padding(.horizontal, 16)

            VStack(spacing: 5) {
                metadataRow("种类", kindLabel(for: entry))
                if !entry.isDirectory {
                    metadataRow("大小", Self.formatSize(entry.size))
                }
                if entry.modifiedAt > 0 {
                    metadataRow("修改时间", Self.formatFullDate(entry.modifiedAt))
                }
                metadataRow("位置", entry.displayParentPath)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            HStack(spacing: 8) {
                spotlightActionButton(title: "打开", icon: "arrow.up.forward.app", prominent: true) {
                    vm.perform(action: .open, on: entry)
                }
                spotlightActionButton(title: "访达定位", icon: "folder") {
                    vm.perform(action: .revealInFinder, on: entry)
                }
                spotlightActionButton(title: "复制路径", icon: "doc.on.clipboard") {
                    vm.perform(action: .copyPath, on: entry)
                }
                Spacer()
                Button {
                    vm.toggleActionMenu()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("更多文件动作 (⌘K)")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)

            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func spotlightActionButton(
        title: String,
        icon: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                Text(title)
                    .font(.system(size: 11.5, weight: prominent ? .semibold : .medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(prominent ? .white : .primary)
            .background(
                Capsule()
                    .fill(prominent ? Color.accentColor : Color.primary.opacity(0.08))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Action Inspector (Swaps Right Pane on ⌘K / →)

    private func actionInspectorView(for entry: IndexedEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: IconCache.shared.icon(forPath: entry.path))
                    .resizable()
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("选择文件动作（↑↓ 选择，↩ 执行，← 返回预览）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    vm.isActionMenuVisible = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().opacity(0.35)

            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(vm.availableActions.enumerated()), id: \.element.id) { idx, action in
                        let selected = idx == vm.selectedActionIndex
                        Button {
                            vm.perform(action: action, on: entry)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: action.systemImage)
                                    .font(.system(size: 13))
                                    .frame(width: 20)
                                    .foregroundStyle(selected ? .white : (action.isDestructive ? .red : .secondary))

                                Text(action.title)
                                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                                    .foregroundStyle(selected ? .white : (action.isDestructive ? .red : .primary))

                                Spacer()

                                if !action.shortcutLabel.isEmpty {
                                    Text(action.shortcutLabel)
                                        .font(.system(size: 11, design: .rounded))
                                        .foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.accentColor : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
        }
    }

    // MARK: - Quiet Spotlight Bottom Path Bar

    private var spotlightFooter: some View {
        HStack(spacing: 8) {
            if let toast = vm.toastMessage {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
            } else if let entry = vm.selectedResult?.entry {
                Image(systemName: entry.isDirectory ? "folder" : "doc")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(entry.displayParentPath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("已实时索引 \(Self.formatCount(vm.indexedCount)) 项")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Text("↩ 打开  ·  ⌘↩ 访达  ·  ⌘⇧C 路径  ·  ⌘K 更多")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary.opacity(0.85))
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(height: 28)
    }

    // MARK: - Helpers

    private func kindLabel(for entry: IndexedEntry) -> String {
        if entry.isApplication { return "应用程序" }
        if entry.isDirectory { return "文件夹" }
        if entry.extLower.isEmpty { return "文稿" }
        return "\(entry.extLower.uppercased()) 文件"
    }

    static func formatCount(_ count: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    static func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func formatFullDate(_ timestamp: TimeInterval) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        let cal = Calendar.current
        let df = DateFormatter()
        if cal.isDateInToday(date) {
            df.dateFormat = "今天 HH:mm"
        } else if cal.isDateInYesterday(date) {
            df.dateFormat = "昨天 HH:mm"
        } else {
            df.dateFormat = "yyyy/MM/dd HH:mm"
        }
        return df.string(from: date)
    }
}

// MARK: - Native macOS 26 Liquid Glass Modifiers (with macOS 14/15 Fallback)

private struct LiquidGlassCapsuleModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: Capsule())
                .glassEffectID(id, in: namespace)
                .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 8)
        } else {
            content
                .background(.ultraThickMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.22), radius: 16, x: 0, y: 8)
        }
    }
}

private struct LiquidGlassBubbleModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    let isActive: Bool
    let isPill: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let glass: Glass = isActive
                ? .regular.tint(Color.accentColor.opacity(0.82)).interactive()
                : .regular.interactive()
            if isPill {
                content
                    .glassEffect(glass, in: Capsule())
                    .glassEffectID(id, in: namespace)
                    .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 6)
            } else {
                content
                    .glassEffect(glass, in: Circle())
                    .glassEffectID(id, in: namespace)
                    .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 6)
            }
        } else {
            if isPill {
                content
                    .background(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.ultraThickMaterial), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 6)
            } else {
                content
                    .background(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.ultraThickMaterial), in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 6)
            }
        }
    }
}

private struct LiquidGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(
                    .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.20)),
                    in: shape
                )
                .shadow(color: .black.opacity(0.22), radius: 22, x: 0, y: 12)
        } else {
            content
                .background(.ultraThickMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.25), radius: 20, x: 0, y: 10)
        }
    }
}

// MARK: - Compact Authentic Spotlight Result Row

private struct SpotlightResultRow: View {
    let result: SearchResult
    let isTopHit: Bool
    let isSelected: Bool
    let isHovered: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onAction: (FileActionKind) -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: IconCache.shared.icon(forPath: result.entry.path))
                .resizable()
                .interpolation(.high)
                .frame(width: isTopHit ? 24 : 20, height: isTopHit ? 24 : 20)

            VStack(alignment: .leading, spacing: 1) {
                highlightedNameText
                    .font(.system(size: isTopHit ? 13.5 : 13, weight: isTopHit ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isTopHit {
                    Text(result.entry.displayParentPath)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.82) : .secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer(minLength: 4)

            if isTopHit {
                Text(result.entry.isApplication ? "应用" : (result.entry.isDirectory ? "文件夹" : result.entry.extLower.uppercased()))
                    .font(.system(size: 10.5))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.82) : .secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: isTopHit ? 40 : 32)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor
                        : (isHovered ? Color.primary.opacity(0.08) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onOpen()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .contextMenu {
            ForEach(FileActionKind.allCases) { action in
                if action.isDestructive {
                    Divider()
                }
                Button(role: action.isDestructive ? .destructive : nil) {
                    onAction(action)
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
            }
        }
    }

    private var highlightedNameText: Text {
        let name = result.entry.displayName
        let matched = Set(result.matchedNameIndices)
        guard !matched.isEmpty else {
            return Text(name).foregroundColor(isSelected ? .white : .primary)
        }

        var attributed = AttributedString()
        for (idx, ch) in name.enumerated() {
            var part = AttributedString(String(ch))
            if matched.contains(idx) {
                part.font = .system(size: isTopHit ? 13.5 : 13, weight: .bold)
                part.foregroundColor = isSelected ? .white : .primary
            } else {
                part.foregroundColor = isSelected ? .white.opacity(0.88) : .primary.opacity(0.82)
            }
            attributed.append(part)
        }
        return Text(attributed)
    }
}
