import Foundation
import CoreServices

/// Ultra-fast compact binary cache for `IndexedEntry` arrays so warm startup loads 100k+ files in <50ms.
public enum IndexBinaryCache {
    private static let magic: UInt32 = 0x5146_4931 // "QFI1"
    private static let version: UInt32 = 2

    public struct Snapshot: Sendable {
        public let indexedAt: Date
        public let entries: [IndexedEntry]
    }

    public static func save(entries: [IndexedEntry], indexedAt: Date, to url: URL) throws {
        var data = Data()
        data.reserveCapacity(entries.count * 128 + 64)

        appendUInt32(&data, magic)
        appendUInt32(&data, version)
        appendDouble(&data, indexedAt.timeIntervalSince1970)
        appendUInt32(&data, UInt32(entries.count))

        for e in entries {
            appendString(&data, e.path)
            appendString(&data, e.name)
            appendString(&data, e.localizedName)
            appendString(&data, e.parentPath)
            appendString(&data, e.extLower)
            appendString(&data, e.pinyinFull)
            appendString(&data, e.pinyinInitials)
            var flags: UInt8 = 0
            if e.isDirectory { flags |= 1 }
            if e.isApplication { flags |= 2 }
            data.append(flags)
            appendInt64(&data, e.size)
            appendDouble(&data, e.modifiedAt)
        }

        try data.write(to: url, options: .atomic)
    }

    public static func load(from url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url), data.count >= 20 else { return nil }
        var offset = 0

        guard let m = readUInt32(data, &offset), m == magic,
              let v = readUInt32(data, &offset), v == version,
              let ts = readDouble(data, &offset),
              let count = readUInt32(data, &offset) else {
            return nil
        }

        var entries: [IndexedEntry] = []
        entries.reserveCapacity(Int(count))

        for _ in 0..<count {
            guard let path = readString(data, &offset),
                  let name = readString(data, &offset),
                  let localizedName = readString(data, &offset),
                  let parentPath = readString(data, &offset),
                  let extLower = readString(data, &offset),
                  let pinyinFull = readString(data, &offset),
                  let pinyinInitials = readString(data, &offset),
                  offset < data.count else {
                return nil
            }
            let flags = data[offset]
            offset += 1
            guard let size = readInt64(data, &offset),
                  let modAt = readDouble(data, &offset) else {
                return nil
            }
            entries.append(
                IndexedEntry(
                    path: path,
                    name: name,
                    parentPath: parentPath,
                    extLower: extLower,
                    isDirectory: (flags & 1) != 0,
                    isApplication: (flags & 2) != 0,
                    size: size,
                    modifiedAt: modAt,
                    localizedName: localizedName,
                    pinyinFull: pinyinFull,
                    pinyinInitials: pinyinInitials
                )
            )
        }

        return Snapshot(indexedAt: Date(timeIntervalSince1970: ts), entries: entries)
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendInt64(_ data: inout Data, _ value: Int64) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendDouble(_ data: inout Data, _ value: Double) {
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    private static func appendString(_ data: inout Data, _ str: String) {
        let utf8 = str.utf8
        appendUInt32(&data, UInt32(utf8.count))
        data.append(contentsOf: utf8)
    }

    private static func readUInt32(_ data: Data, _ offset: inout Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        var value: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 4))
        }
        offset += 4
        return UInt32(littleEndian: value)
    }

    private static func readInt64(_ data: Data, _ offset: inout Int) -> Int64? {
        guard offset + 8 <= data.count else { return nil }
        var value: Int64 = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 8))
        }
        offset += 8
        return Int64(littleEndian: value)
    }

    private static func readDouble(_ data: Data, _ offset: inout Int) -> Double? {
        guard offset + 8 <= data.count else { return nil }
        var bits: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &bits) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 8))
        }
        offset += 8
        return Double(bitPattern: UInt64(littleEndian: bits))
    }

    private static func readString(_ data: Data, _ offset: inout Int) -> String? {
        guard let len = readUInt32(data, &offset) else { return nil }
        let byteLen = Int(len)
        guard offset + byteLen <= data.count else { return nil }
        let slice = data[offset..<(offset + byteLen)]
        offset += byteLen
        return String(decoding: slice, as: UTF8.self)
    }
}

/// Independent, Spotlight-free concurrent disk indexer + live FSEvents watcher.
public final class FileIndexer: @unchecked Sendable {
    public struct ScanProgress: Sendable {
        public let isScanning: Bool
        public let indexedCount: Int
        public let lastIndexedAt: Date?
        public let activeRoots: [String]
    }

    public static let packageExtensions: Set<String> = [
        "app", "framework", "kext", "plugin", "bundle", "xpc", "appex",
        "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle",
        "logicx", "garageband", "key", "pages", "numbers", "rtfd",
        "scptd", "workflow", "xcassets", "dsym", "pkg", "mpkg", "prefpane",
        "qlgenerator", "mdimporter", "saver", "wdgt", "xcodeproj", "xcworkspace"
    ]

    private let cacheURL: URL
    private let lock = NSLock()
    private var entriesArray: [IndexedEntry] = []
    private var pathToIndex: [String: Int] = [:]
    private var lastIndexedAt: Date?
    private var activeRoots: [String] = []
    private var isScanning: Bool = false
    private var scanGeneration: UInt64 = 0
    private var currentSettings: AppSettings

    private var eventStream: FSEventStreamRef?
    private let fsEventQueue = DispatchQueue(label: "com.quickfind.fsevents", qos: .utility)
    private var saveWorkItem: DispatchWorkItem?

    public var onUpdate: (@Sendable (ScanProgress) -> Void)?

    public init(settings: AppSettings, cacheURL: URL = AppSupportPaths.indexCacheURL) {
        self.currentSettings = settings
        self.cacheURL = cacheURL
    }

    deinit {
        stopWatching()
    }

    public func currentEntriesSnapshot() -> [IndexedEntry] {
        lock.lock()
        let copy = entriesArray
        lock.unlock()
        return copy
    }

    public func currentProgress() -> ScanProgress {
        lock.lock()
        let p = ScanProgress(
            isScanning: isScanning,
            indexedCount: entriesArray.count,
            lastIndexedAt: lastIndexedAt,
            activeRoots: activeRoots
        )
        lock.unlock()
        return p
    }

    /// Loads cached entries immediately (instant warm start), then starts background reconciliation + FSEvents.
    public func start() {
        let cached = IndexBinaryCache.load(from: cacheURL)
        if let cached {
            replaceIndex(entries: cached.entries, indexedAt: cached.indexedAt, roots: resolveRoots(for: currentSettings))
        }
        rebuildIndex()
    }

    public func updateSettings(_ settings: AppSettings, rebuild: Bool = true) {
        lock.lock()
        currentSettings = settings
        lock.unlock()
        if rebuild {
            rebuildIndex()
        }
    }

    public func rebuildIndex() {
        lock.lock()
        scanGeneration &+= 1
        let gen = scanGeneration
        let settings = currentSettings
        isScanning = true
        let roots = resolveRoots(for: settings)
        activeRoots = roots
        let progress = ScanProgress(
            isScanning: true,
            indexedCount: entriesArray.count,
            lastIndexedAt: lastIndexedAt,
            activeRoots: roots
        )
        lock.unlock()

        onUpdate?(progress)
        stopWatching()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let scanned = self.performFullScan(roots: roots, settings: settings, generation: gen)

            self.lock.lock()
            let stillCurrent = (self.scanGeneration == gen)
            self.lock.unlock()
            guard stillCurrent else { return }

            let finishedAt = Date()
            self.replaceIndex(entries: scanned, indexedAt: finishedAt, roots: roots)

            self.lock.lock()
            self.isScanning = false
            let finalProgress = ScanProgress(
                isScanning: false,
                indexedCount: scanned.count,
                lastIndexedAt: finishedAt,
                activeRoots: roots
            )
            self.lock.unlock()

            self.onUpdate?(finalProgress)
            self.startWatching(roots: roots)
            self.scheduleCacheSave(entries: scanned, indexedAt: finishedAt)
        }
    }

    public func resolveRoots(for settings: AppSettings) -> [String] {
        let fm = FileManager.default
        var roots: [String] = []
        var seen = Set<String>()

        func addIfValid(_ rawPath: String) {
            let expanded = (rawPath as NSString).expandingTildeInPath
            let normalized = URL(fileURLWithPath: expanded).standardizedFileURL.path
            guard !normalized.isEmpty, !seen.contains(normalized) else { return }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else { return }
            seen.insert(normalized)
            roots.append(normalized)
        }

        for r in settings.indexedRoots {
            addIfValid(r)
        }

        // If ~/Library is excluded, still explicitly include iCloud Drive so user cloud documents are found!
        if settings.includeICloudDrive && settings.excludeHomeLibrary {
            let iCloud = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
            addIfValid(iCloud)
        }

        // Include mounted external volumes under /Volumes (excluding root symlink Macintosh HD)
        if settings.includeExternalVolumes {
            let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            let keys: [URLResourceKey] = [.isSymbolicLinkKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey]
            if let contents = try? fm.contentsOfDirectory(at: volumesURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
                for url in contents {
                    let values = try? url.resourceValues(forKeys: Set(keys))
                    if values?.isSymbolicLink == true { continue }
                    if values?.volumeIsRootFileSystem == true { continue }
                    if values?.volumeIsBrowsable == false { continue }
                    addIfValid(url.path)
                }
            }
        }

        return roots
    }

    private func replaceIndex(entries: [IndexedEntry], indexedAt: Date, roots: [String]) {
        var map: [String: Int] = [:]
        map.reserveCapacity(entries.count)
        for (i, e) in entries.enumerated() {
            map[e.path] = i
        }
        lock.lock()
        self.entriesArray = entries
        self.pathToIndex = map
        self.lastIndexedAt = indexedAt
        self.activeRoots = roots
        lock.unlock()
    }

    private func performFullScan(roots: [String], settings: AppSettings, generation: UInt64) -> [IndexedEntry] {
        let excludedNames = Set(settings.excludedFolderNames)
        let homeLibraryPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library")
        let fm = FileManager.default

        // Expand top-level items into independent work units for multi-core scanning
        var directEntries: [IndexedEntry] = []
        var subtreesToScan: [URL] = []

        let resourceKeys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        for root in roots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            let options: FileManager.DirectoryEnumerationOptions = settings.includeHiddenFiles ? [] : [.skipsHiddenFiles]
            guard let children = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: Array(resourceKeys), options: options) else {
                continue
            }
            for child in children {
                let name = child.lastPathComponent
                if shouldSkip(url: child, name: name, excludedNames: excludedNames, excludeHomeLibrary: settings.excludeHomeLibrary, homeLibraryPath: homeLibraryPath, includeHidden: settings.includeHiddenFiles) {
                    continue
                }
                if let (entry, shouldDescend) = makeEntry(for: child, keys: resourceKeys) {
                    directEntries.append(entry)
                    if shouldDescend {
                        subtreesToScan.append(child)
                    }
                }
            }
        }

        // Scan subtrees concurrently across CPU cores
        let counterLock = NSLock()
        var totalCount = directEntries.count
        var lastProgressEmit = Date().timeIntervalSince1970
        var buckets = Array<[IndexedEntry]>(repeating: [], count: subtreesToScan.count)

        buckets.withUnsafeMutableBufferPointer { buffer in
            DispatchQueue.concurrentPerform(iterations: subtreesToScan.count) { idx in
                if !self.isGenerationActive(generation) { return }
                let subtreeRoot = subtreesToScan[idx]
                var local: [IndexedEntry] = []
                local.reserveCapacity(256)

                var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
                if !settings.includeHiddenFiles {
                    options.insert(.skipsHiddenFiles)
                }

                guard let enumerator = FileManager.default.enumerator(
                    at: subtreeRoot,
                    includingPropertiesForKeys: Array(resourceKeys),
                    options: options,
                    errorHandler: { _, _ in true }
                ) else {
                    return
                }

                var batchCounter = 0
                for case let url as URL in enumerator {
                    if (batchCounter & 1023) == 0 && !self.isGenerationActive(generation) {
                        return
                    }
                    let name = url.lastPathComponent
                    if self.shouldSkip(
                        url: url,
                        name: name,
                        excludedNames: excludedNames,
                        excludeHomeLibrary: settings.excludeHomeLibrary,
                        homeLibraryPath: homeLibraryPath,
                        includeHidden: settings.includeHiddenFiles
                    ) {
                        enumerator.skipDescendants()
                        continue
                    }

                    guard let (entry, shouldDescend) = self.makeEntry(for: url, keys: resourceKeys) else {
                        continue
                    }
                    local.append(entry)
                    if !shouldDescend && entry.isDirectory {
                        enumerator.skipDescendants()
                    }

                    batchCounter += 1
                    if batchCounter % 1500 == 0 {
                        counterLock.lock()
                        totalCount += 1500
                        let now = Date().timeIntervalSince1970
                        let emit = (now - lastProgressEmit) > 0.18
                        let countSnapshot = totalCount
                        if emit { lastProgressEmit = now }
                        counterLock.unlock()

                        if emit {
                            self.onUpdate?(ScanProgress(
                                isScanning: true,
                                indexedCount: countSnapshot,
                                lastIndexedAt: self.currentProgress().lastIndexedAt,
                                activeRoots: roots
                            ))
                        }
                    }
                }

                buffer[idx] = local
            }
        }

        // Deduplicate & merge
        var merged: [IndexedEntry] = []
        let estTotal = directEntries.count + buckets.reduce(0) { $0 + $1.count }
        merged.reserveCapacity(estTotal)
        var seenPaths = Set<String>()
        seenPaths.reserveCapacity(estTotal)

        for entry in directEntries {
            if seenPaths.insert(entry.path).inserted {
                merged.append(entry)
            }
        }
        for bucket in buckets {
            for entry in bucket {
                if seenPaths.insert(entry.path).inserted {
                    merged.append(entry)
                }
            }
        }

        return merged
    }

    private func isGenerationActive(_ gen: UInt64) -> Bool {
        lock.lock()
        let active = (scanGeneration == gen)
        lock.unlock()
        return active
    }

    private func shouldSkip(
        url: URL,
        name: String,
        excludedNames: Set<String>,
        excludeHomeLibrary: Bool,
        homeLibraryPath: String,
        includeHidden: Bool
    ) -> Bool {
        if !includeHidden && name.hasPrefix(".") {
            return true
        }
        if excludedNames.contains(name) {
            return true
        }
        if excludeHomeLibrary && url.path == homeLibraryPath {
            return true
        }
        return false
    }

    private func makeEntry(for url: URL, keys: Set<URLResourceKey>) -> (IndexedEntry, Bool)? {
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return nil
        }
        if values.isSymbolicLink == true {
            return nil
        }
        let name = url.lastPathComponent
        let extLower = url.pathExtension.lowercased()
        let isDir = values.isDirectory ?? false
        let isApp = extLower == "app"
        let isPackage = (values.isPackage ?? false) || Self.packageExtensions.contains(extLower)
        let shouldDescend = isDir && !isPackage && !isApp

        var localizedName = ""
        if isApp {
            let display = FileManager.default.displayName(atPath: url.path)
            let strippedDisplay = display.lowercased().hasSuffix(".app") ? String(display.dropLast(4)) : display
            let strippedName = name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
            if !strippedDisplay.isEmpty && strippedDisplay.lowercased() != strippedName.lowercased() {
                localizedName = strippedDisplay
            }
        }

        let entry = IndexedEntry(
            path: url.path,
            name: name,
            parentPath: url.deletingLastPathComponent().path,
            extLower: extLower,
            isDirectory: isDir,
            isApplication: isApp,
            size: Int64(values.fileSize ?? 0),
            modifiedAt: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
            localizedName: localizedName
        )
        return (entry, shouldDescend)
    }

    // MARK: - Live FSEvents Watcher

    private func startWatching(roots: [String]) {
        stopWatching()
        guard !roots.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPathsPointer, _, _ in
            guard let clientInfo else { return }
            let indexer = Unmanaged<FileIndexer>.fromOpaque(clientInfo).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(eventPathsPointer).takeUnretainedValue() as? [String] ?? []
            if numEvents > 0 && !paths.isEmpty {
                indexer.handleFSEvents(paths: paths)
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.4,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(stream, fsEventQueue)
        FSEventStreamStart(stream)
        self.eventStream = stream
    }

    private func stopWatching() {
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
    }

    private func handleFSEvents(paths: [String]) {
        lock.lock()
        let settings = currentSettings
        let roots = activeRoots
        lock.unlock()

        let excludedNames = Set(settings.excludedFolderNames)
        let homeLibraryPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library")
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        let uniquePaths = Array(Set(paths))
        var changed = false

        for rawPath in uniquePaths {
            let normalized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            // Ensure path is not inside an excluded path component
            if isInsideExcludedPath(normalized, excludedNames: excludedNames, excludeHomeLibrary: settings.excludeHomeLibrary, homeLibraryPath: homeLibraryPath, includeICloud: settings.includeICloudDrive, includeHidden: settings.includeHiddenFiles) {
                continue
            }

            if fm.fileExists(atPath: normalized) {
                let url = URL(fileURLWithPath: normalized)
                if let (entry, shouldDescend) = makeEntry(for: url, keys: resourceKeys) {
                    let wasNew = upsert(entry: entry)
                    changed = true
                    if wasNew && shouldDescend {
                        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
                        if !settings.includeHiddenFiles {
                            options.insert(.skipsHiddenFiles)
                        }
                        if let enumerator = fm.enumerator(
                            at: url,
                            includingPropertiesForKeys: Array(resourceKeys),
                            options: options,
                            errorHandler: { _, _ in true }
                        ) {
                            for case let childURL as URL in enumerator {
                                if shouldSkip(
                                    url: childURL,
                                    name: childURL.lastPathComponent,
                                    excludedNames: excludedNames,
                                    excludeHomeLibrary: settings.excludeHomeLibrary,
                                    homeLibraryPath: homeLibraryPath,
                                    includeHidden: settings.includeHiddenFiles
                                ) {
                                    enumerator.skipDescendants()
                                    continue
                                }
                                if let (childEntry, childDescend) = makeEntry(for: childURL, keys: resourceKeys) {
                                    _ = upsert(entry: childEntry)
                                    if !childDescend && childEntry.isDirectory {
                                        enumerator.skipDescendants()
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                if removePathAndDescendants(normalized) {
                    changed = true
                }
            }
        }

        if changed {
            lock.lock()
            let snapshot = entriesArray
            let updatedAt = Date()
            lastIndexedAt = updatedAt
            let progress = ScanProgress(
                isScanning: isScanning,
                indexedCount: snapshot.count,
                lastIndexedAt: updatedAt,
                activeRoots: roots
            )
            lock.unlock()

            onUpdate?(progress)
            scheduleCacheSave(entries: snapshot, indexedAt: updatedAt)
        }
    }

    private func isInsideExcludedPath(
        _ path: String,
        excludedNames: Set<String>,
        excludeHomeLibrary: Bool,
        homeLibraryPath: String,
        includeICloud: Bool,
        includeHidden: Bool
    ) -> Bool {
        if excludeHomeLibrary && path.hasPrefix(homeLibraryPath) {
            let iCloudPrefix = homeLibraryPath + "/Mobile Documents/com~apple~CloudDocs"
            if !(includeICloud && path.hasPrefix(iCloudPrefix)) {
                return true
            }
        }

        let components = (path as NSString).pathComponents
        for (idx, comp) in components.enumerated() {
            if comp == "/" { continue }
            if !includeHidden && comp.hasPrefix(".") { return true }
            if excludedNames.contains(comp) { return true }
            // Don't index files inside a package bundle (.app, .framework, etc.)
            if idx < components.count - 1 {
                let ext = (comp as NSString).pathExtension.lowercased()
                if !ext.isEmpty && Self.packageExtensions.contains(ext) {
                    return true
                }
            }
        }
        return false
    }

    @discardableResult
    private func upsert(entry: IndexedEntry) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let existingIndex = pathToIndex[entry.path] {
            entriesArray[existingIndex] = entry
            return false
        } else {
            let newIdx = entriesArray.count
            entriesArray.append(entry)
            pathToIndex[entry.path] = newIdx
            return true
        }
    }

    private func removePathAndDescendants(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let prefix = path + "/"
        var removedAny = false

        if let idx = pathToIndex[path] {
            removeEntryAt(index: idx)
            removedAny = true
        }

        let descendantPaths = pathToIndex.keys.filter { $0.hasPrefix(prefix) }
        for descPath in descendantPaths {
            if let idx = pathToIndex[descPath] {
                removeEntryAt(index: idx)
                removedAny = true
            }
        }

        return removedAny
    }

    private func removeEntryAt(index: Int) {
        let removedPath = entriesArray[index].path
        let lastIndex = entriesArray.count - 1
        if index != lastIndex {
            let movedEntry = entriesArray[lastIndex]
            entriesArray[index] = movedEntry
            pathToIndex[movedEntry.path] = index
        }
        entriesArray.removeLast()
        pathToIndex.removeValue(forKey: removedPath)
    }

    private func scheduleCacheSave(entries: [IndexedEntry], indexedAt: Date) {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [cacheURL] in
            try? IndexBinaryCache.save(entries: entries, indexedAt: indexedAt, to: cacheURL)
        }
        saveWorkItem = item
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 2.5, execute: item)
    }
}
