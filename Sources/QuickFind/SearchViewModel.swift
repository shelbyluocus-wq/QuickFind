import AppKit
import SwiftUI
import QuickFindCore

public struct SpotlightSection: Identifiable {
    public let id: String
    public let title: String
    public let items: [(flatIndex: Int, result: SearchResult)]
}

private final class SearchGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64 = 0

    func next() -> UInt64 {
        lock.lock()
        current &+= 1
        let val = current
        lock.unlock()
        return val
    }

    func isCurrent(_ gen: UInt64) -> Bool {
        lock.lock()
        let ok = (current == gen)
        lock.unlock()
        return ok
    }
}

@MainActor
public final class SearchViewModel: ObservableObject {
    @Published public var query: String = "" {
        didSet {
            if query != oldValue {
                isActionMenuVisible = false
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    isRecentsExpanded = false
                }
                scheduleSearch()
            }
        }
    }
    @Published public var selectedCategory: SearchCategory = .all {
        didSet {
            if selectedCategory != oldValue {
                isActionMenuVisible = false
                scheduleSearch()
            }
        }
    }
    @Published public var isRecentsExpanded: Bool = false {
        didSet {
            if isRecentsExpanded != oldValue {
                scheduleSearch()
            }
        }
    }
    @Published public var results: [SearchResult] = []
    @Published public var sections: [SpotlightSection] = []
    @Published public var selectedIndex: Int = 0
    @Published public var isPreviewVisible: Bool = true
    @Published public var isActionMenuVisible: Bool = false
    @Published public var selectedActionIndex: Int = 0
    @Published public var toastMessage: String?
    @Published public var focusToken: Int = 0
    @Published public var isStageVisible: Bool = false
    @Published public var areBubblesExpanded: Bool = false

    @Published public var isScanning: Bool = false
    @Published public var indexedCount: Int = 0
    @Published public var lastIndexedAt: Date?
    @Published public var activeRoots: [String] = []
    @Published public var hasAccessibilityPermission: Bool = AXIsProcessTrusted()
    @Published public var settings: AppSettings

    public let indexer: FileIndexer
    public let frecencyStore: FrecencyStore
    public let settingsStore: SettingsStore
    private let searchEngine = SearchEngine()
    private let searchQueue = DispatchQueue(label: "com.quickfind.search", qos: .userInteractive)
    private let generationBox = SearchGenerationBox()
    private var toastTask: Task<Void, Never>?

    public var onDismissPanel: ((_ restorePreviousApp: Bool) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onRequestAccessibility: (() -> Void)?
    public var onSettingsChanged: ((AppSettings) -> Void)?

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        frecencyStore: FrecencyStore = FrecencyStore()
    ) {
        self.settingsStore = settingsStore
        let loaded = settingsStore.load()
        self.settings = loaded
        self.isPreviewVisible = true
        self.frecencyStore = frecencyStore
        self.indexer = FileIndexer(settings: loaded)

        self.indexer.onUpdate = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScanning = progress.isScanning
                self.indexedCount = progress.indexedCount
                self.lastIndexedAt = progress.lastIndexedAt
                self.activeRoots = progress.activeRoots
                self.scheduleSearch(keepSelectionIfPossible: true)
            }
        }
    }

    public var hasActiveQueryOrFilter: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedCategory != .all || isRecentsExpanded
    }

    public var isExpanded: Bool {
        hasActiveQueryOrFilter
    }

    public var selectedResult: SearchResult? {
        guard selectedIndex >= 0 && selectedIndex < results.count else { return nil }
        return results[selectedIndex]
    }

    public var availableActions: [FileActionKind] {
        FileActionKind.allCases
    }

    public func startIndexing() {
        indexer.start()
    }

    public func rebuildIndex() {
        indexer.rebuildIndex()
        showToast("正在后台重建索引…")
    }

    private var entranceTask: Task<Void, Never>?

    public func onPanelWillShow() {
        entranceTask?.cancel()
        isActionMenuVisible = false
        selectedActionIndex = 0
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedCategory == .all {
            isRecentsExpanded = false
        }
        // Reset animation state before reveal so every invocation plays the signature Liquid Glass spring
        isStageVisible = false
        areBubblesExpanded = false
        focusToken &+= 1
        scheduleSearch(keepSelectionIfPossible: true)
    }

    public func playEntranceAnimation() {
        entranceTask?.cancel()
        entranceTask = Task { @MainActor [weak self] in
            // Wait 1 display frame so SwiftUI commits the initial collapsed state cleanly
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                self.isStageVisible = true
            }
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.48, dampingFraction: 0.70)) {
                self.areBubblesExpanded = true
            }
        }
    }

    public func playDismissAnimation() {
        entranceTask?.cancel()
        withAnimation(.spring(response: 0.16, dampingFraction: 0.90)) {
            self.areBubblesExpanded = false
            self.isStageVisible = false
        }
    }

    public func onPanelDidHide() {
        entranceTask?.cancel()
        isStageVisible = false
        areBubblesExpanded = false
        isActionMenuVisible = false
    }

    public func updateSettings(_ newSettings: AppSettings, rebuildIfNeeded: Bool = true) {
        let indexRelatedChanged =
            newSettings.indexedRoots != settings.indexedRoots ||
            newSettings.includeExternalVolumes != settings.includeExternalVolumes ||
            newSettings.includeICloudDrive != settings.includeICloudDrive ||
            newSettings.includeHiddenFiles != settings.includeHiddenFiles ||
            newSettings.excludeHomeLibrary != settings.excludeHomeLibrary ||
            newSettings.excludedFolderNames != settings.excludedFolderNames

        settings = newSettings
        settingsStore.save(newSettings)
        onSettingsChanged?(newSettings)

        if rebuildIfNeeded && indexRelatedChanged {
            indexer.updateSettings(newSettings, rebuild: true)
        } else {
            indexer.updateSettings(newSettings, rebuild: false)
            scheduleSearch(keepSelectionIfPossible: true)
        }
    }

    // MARK: - Search Execution & Spotlight Grouping

    public func scheduleSearch(keepSelectionIfPossible: Bool = false) {
        let gen = generationBox.next()
        let currentQuery = query
        let currentCat = selectedCategory
        let recentsOpen = isRecentsExpanded
        let maxResults = settings.maxResults
        let previousSelectedPath = keepSelectionIfPossible ? selectedResult?.entry.path : nil
        let indexer = self.indexer
        let frecency = self.frecencyStore
        let engine = self.searchEngine
        let genBox = self.generationBox

        // Keep idle Spotlight bar super fast & clean when nothing is typed or toggled
        if currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && currentCat == .all && !recentsOpen {
            self.results = []
            self.sections = []
            self.selectedIndex = 0
            return
        }

        searchQueue.async { [weak self] in
            guard genBox.isCurrent(gen) else { return }
            let entries = indexer.currentEntriesSnapshot()
            let scores = frecency.scoresSnapshot()
            let found = engine.search(
                entries: entries,
                query: currentQuery,
                category: currentCat,
                frecencyScores: scores,
                limit: maxResults,
                isCancelled: { !genBox.isCurrent(gen) }
            )
            guard genBox.isCurrent(gen) else { return }

            let isPureRecents = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && currentCat == .all
            let (orderedResults, groupedSections) = Self.buildSpotlightSections(
                from: found,
                isPureRecents: isPureRecents,
                selectedCategory: currentCat
            )

            Task { @MainActor [weak self] in
                guard let self, genBox.isCurrent(gen) else { return }
                self.results = orderedResults
                self.sections = groupedSections
                if let prev = previousSelectedPath,
                   let matchIdx = orderedResults.firstIndex(where: { $0.entry.path == prev }) {
                    self.selectedIndex = matchIdx
                } else {
                    self.selectedIndex = 0
                }
            }
        }
    }

    nonisolated private static func buildSpotlightSections(
        from raw: [SearchResult],
        isPureRecents: Bool,
        selectedCategory: SearchCategory
    ) -> ([SearchResult], [SpotlightSection]) {
        guard !raw.isEmpty else { return ([], []) }

        if isPureRecents {
            let items = raw.enumerated().map { ($0.offset, $0.element) }
            return (raw, [SpotlightSection(id: "recents", title: "最近使用", items: items)])
        }

        if selectedCategory != .all {
            let items = raw.enumerated().map { ($0.offset, $0.element) }
            return (raw, [SpotlightSection(id: selectedCategory.id, title: selectedCategory.title, items: items)])
        }

        // Authentic Spotlight layout: Top Hit first, followed by semantic groups
        var flat: [SearchResult] = []
        var sections: [SpotlightSection] = []

        let topHit = raw[0]
        flat.append(topHit)
        sections.append(SpotlightSection(id: "top_hit", title: "最佳匹配", items: [(0, topHit)]))

        let rest = Array(raw.dropFirst())
        if rest.isEmpty {
            return (flat, sections)
        }

        var apps: [SearchResult] = []
        var folders: [SearchResult] = []
        var docs: [SearchResult] = []
        var images: [SearchResult] = []
        var code: [SearchResult] = []
        var others: [SearchResult] = []

        for item in rest {
            let entry = item.entry
            if entry.isApplication {
                apps.append(item)
            } else if entry.isDirectory {
                folders.append(item)
            } else if SearchCategory.documents.matches(entry) {
                docs.append(item)
            } else if SearchCategory.images.matches(entry) {
                images.append(item)
            } else if SearchCategory.code.matches(entry) {
                code.append(item)
            } else {
                others.append(item)
            }
        }

        let orderedBuckets: [(String, String, [SearchResult])] = [
            ("apps", "应用程序", apps),
            ("folders", "文件夹", folders),
            ("documents", "文稿", docs),
            ("images", "图像", images),
            ("code", "代码与开发", code),
            ("others", "其他文件", others)
        ]

        for (id, title, bucket) in orderedBuckets where !bucket.isEmpty {
            var pairs: [(Int, SearchResult)] = []
            pairs.reserveCapacity(bucket.count)
            for item in bucket {
                let idx = flat.count
                flat.append(item)
                pairs.append((idx, item))
            }
            sections.append(SpotlightSection(id: id, title: title, items: pairs))
        }

        return (flat, sections)
    }

    // MARK: - Keyboard Navigation & Actions

    public func moveSelection(delta: Int) {
        if !isExpanded && delta > 0 {
            isRecentsExpanded = true
            return
        }

        if isActionMenuVisible {
            let count = availableActions.count
            guard count > 0 else { return }
            selectedActionIndex = (selectedActionIndex + delta + count) % count
            return
        }

        let count = results.count
        guard count > 0 else {
            selectedIndex = 0
            return
        }
        selectedIndex = max(0, min(count - 1, selectedIndex + delta))
    }

    public func handleReturn(commandPressed: Bool) {
        guard let entry = selectedResult?.entry else { return }
        if isActionMenuVisible {
            let action = availableActions[min(selectedActionIndex, availableActions.count - 1)]
            perform(action: action, on: entry)
            return
        }
        if commandPressed {
            perform(action: .revealInFinder, on: entry)
        } else {
            perform(action: .open, on: entry)
        }
    }

    public func handleEscape() {
        if isActionMenuVisible {
            isActionMenuVisible = false
            return
        }
        if !query.isEmpty {
            query = ""
            selectedCategory = .all
            isRecentsExpanded = false
            return
        }
        if selectedCategory != .all || isRecentsExpanded {
            selectedCategory = .all
            isRecentsExpanded = false
            return
        }
        onDismissPanel?(true)
    }

    public func togglePreview() {
        guard !results.isEmpty else { return }
        isActionMenuVisible = false
        withAnimation(.easeOut(duration: 0.14)) {
            isPreviewVisible.toggle()
        }
    }

    public func toggleActionMenu() {
        guard !results.isEmpty else { return }
        selectedActionIndex = 0
        withAnimation(.easeOut(duration: 0.12)) {
            isActionMenuVisible.toggle()
        }
    }

    public func selectCategory(digit: Int) {
        if let cat = SearchCategory.allCases.first(where: { $0.shortcutDigit == digit }) {
            selectedCategory = (selectedCategory == cat && cat != .all) ? .all : cat
        }
    }

    public func toggleCategory(_ cat: SearchCategory) {
        if selectedCategory == cat {
            selectedCategory = .all
        } else {
            selectedCategory = cat
        }
    }

    public func perform(action: FileActionKind, on entry: IndexedEntry) {
        switch action {
        case .open:
            frecencyStore.recordOpen(path: entry.path)
            isActionMenuVisible = false
            onDismissPanel?(false)
            FileActions.open(entry)

        case .revealInFinder:
            frecencyStore.recordOpen(path: entry.path)
            isActionMenuVisible = false
            onDismissPanel?(false)
            FileActions.revealInFinder(entry)

        case .quickLook:
            isActionMenuVisible = false
            withAnimation(.easeOut(duration: 0.14)) {
                isPreviewVisible = true
            }

        case .copyPath:
            FileActions.copyPath(entry)
            isActionMenuVisible = false
            showToast("已复制完整路径")

        case .copyFile:
            FileActions.copyFile(entry)
            isActionMenuVisible = false
            showToast("已复制文件，可直接 ⌘V 粘贴")

        case .copyName:
            FileActions.copyName(entry)
            isActionMenuVisible = false
            showToast("已复制文件名")

        case .openInTerminal:
            frecencyStore.recordOpen(path: entry.path)
            isActionMenuVisible = false
            onDismissPanel?(false)
            FileActions.openInTerminal(entry)

        case .moveToTrash:
            isActionMenuVisible = false
            FileActions.moveToTrash(entry) { [weak self] success in
                guard let self else { return }
                if success {
                    self.frecencyStore.remove(path: entry.path)
                    self.scheduleSearch(keepSelectionIfPossible: false)
                    self.showToast("已移到废纸篓")
                } else {
                    self.showToast("移动失败，请检查文件权限")
                }
            }
        }
    }

    public func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            toastMessage = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.18)) {
                    self?.toastMessage = nil
                }
            }
        }
    }
}
