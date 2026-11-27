import Foundation

public enum SearchCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case all = "all"
    case apps = "apps"
    case folders = "folders"
    case documents = "documents"
    case images = "images"
    case code = "code"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .apps: return "应用"
        case .folders: return "文件夹"
        case .documents: return "文档"
        case .images: return "图片"
        case .code: return "代码"
        }
    }

    public var systemImage: String {
        switch self {
        case .all: return "magnifyingglass"
        case .apps: return "app.dashed"
        case .folders: return "folder"
        case .documents: return "doc.text"
        case .images: return "photo"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }

    public var shortcutDigit: Int {
        switch self {
        case .all: return 1
        case .apps: return 2
        case .folders: return 3
        case .documents: return 4
        case .images: return 5
        case .code: return 6
        }
    }

    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "xlsm", "csv", "ppt", "pptx",
        "key", "pages", "numbers", "txt", "md", "markdown", "rtf", "rtfd",
        "epub", "wps", "et", "dps", "xmind", "opml", "org"
    ]

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "tiff",
        "tif", "svg", "psd", "ai", "ico", "icns", "raw", "cr2", "nef", "arw",
        "avif", "tga", "exr"
    ]

    private static let codeExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "vue", "py", "rs",
        "go", "java", "kt", "kts", "c", "cc", "cpp", "h", "hpp", "m", "mm",
        "cs", "rb", "php", "sh", "zsh", "bash", "lua", "sql", "json", "yaml",
        "yml", "toml", "xml", "html", "css", "scss", "less", "gradle", "cmake",
        "dockerfile", "proto", "graphql"
    ]

    public func matches(_ entry: IndexedEntry) -> Bool {
        switch self {
        case .all:
            return true
        case .apps:
            return entry.isApplication
        case .folders:
            return entry.isDirectory && !entry.isApplication
        case .documents:
            return !entry.isDirectory && Self.documentExtensions.contains(entry.extLower)
        case .images:
            return !entry.isDirectory && Self.imageExtensions.contains(entry.extLower)
        case .code:
            return !entry.isDirectory && Self.codeExtensions.contains(entry.extLower)
        }
    }
}

public struct IndexedEntry: Hashable, Sendable {
    public let path: String
    public let name: String
    public let localizedName: String
    public let nameLower: String
    public let localizedNameLower: String
    public let stemLower: String
    public let pinyinFull: String
    public let pinyinInitials: String
    public let parentPath: String
    public let parentLower: String
    public let extLower: String
    public let isDirectory: Bool
    public let isApplication: Bool
    public let size: Int64
    public let modifiedAt: TimeInterval
    public let pathDepth: Int

    public init(
        path: String,
        name: String,
        parentPath: String,
        extLower: String,
        isDirectory: Bool,
        isApplication: Bool,
        size: Int64,
        modifiedAt: TimeInterval,
        localizedName: String = "",
        pinyinFull: String? = nil,
        pinyinInitials: String? = nil
    ) {
        self.path = path
        self.name = name
        self.localizedName = localizedName
        let lower = name.lowercased()
        self.nameLower = lower
        self.localizedNameLower = localizedName.lowercased()
        self.extLower = extLower
        if !extLower.isEmpty && lower.count > extLower.count + 1 && lower.hasSuffix(".\(extLower)") {
            self.stemLower = String(lower.dropLast(extLower.count + 1))
        } else {
            self.stemLower = lower
        }
        self.parentPath = parentPath
        self.parentLower = parentPath.lowercased()
        self.isDirectory = isDirectory
        self.isApplication = isApplication
        self.size = size
        self.modifiedAt = modifiedAt
        self.pathDepth = path.utf8.reduce(0) { $0 + ($1 == 47 ? 1 : 0) }

        if let pinyinFull, let pinyinInitials {
            self.pinyinFull = pinyinFull
            self.pinyinInitials = pinyinInitials
        } else {
            let source = localizedName.isEmpty ? name : "\(localizedName) \(name)"
            let converted = PinyinConverter.shared.convert(source)
            self.pinyinFull = converted.full
            self.pinyinInitials = converted.initials
        }
    }

    public var displayParentPath: String {
        let home = NSHomeDirectory()
        if parentPath == home {
            return "~"
        }
        if parentPath.hasPrefix(home + "/") {
            return "~" + parentPath.dropFirst(home.count)
        }
        return parentPath
    }

    public var displayName: String {
        if isApplication {
            let rawStem = name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
            if !localizedName.isEmpty && localizedName.lowercased() != rawStem.lowercased() {
                return "\(localizedName) (\(rawStem))"
            }
            return rawStem
        }
        return name
    }
}

public struct SearchResult: Identifiable, Sendable {
    public var id: String { entry.path }
    public let entry: IndexedEntry
    public let score: Int
    public let matchedNameIndices: [Int]

    public init(entry: IndexedEntry, score: Int, matchedNameIndices: [Int] = []) {
        self.entry = entry
        self.score = score
        self.matchedNameIndices = matchedNameIndices
    }
}

public enum HotkeyTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case commandSpace
    case optionSpace
    case commandShiftSpace
    case doubleCommand
    case doubleOption

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .commandSpace: return "Command + Space (⌘ Space)"
        case .optionSpace: return "Option + Space (⌥ Space)"
        case .commandShiftSpace: return "Command + Shift + Space (⌘⇧Space)"
        case .doubleCommand: return "双击 Command (⌘)"
        case .doubleOption: return "双击 Option (⌥)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .commandSpace: return "⌘ Space"
        case .optionSpace: return "⌥ Space"
        case .commandShiftSpace: return "⌘⇧Space"
        case .doubleCommand: return "⌘ ⌘"
        case .doubleOption: return "⌥ ⌥"
        }
    }

    public var requiresAccessibilityForGlobalTap: Bool {
        switch self {
        case .doubleCommand, .doubleOption: return true
        case .commandSpace, .optionSpace, .commandShiftSpace: return false
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var hotkeyMode: HotkeyTriggerMode
    public var enableFallbackOptionSpace: Bool
    public var indexedRoots: [String]
    public var includeExternalVolumes: Bool
    public var includeICloudDrive: Bool
    public var includeHiddenFiles: Bool
    public var excludeHomeLibrary: Bool
    public var excludedFolderNames: [String]
    public var maxResults: Int
    public var showPreviewByDefault: Bool
    public var launchAtLogin: Bool

    public static let defaultExcludedFolderNames: [String] = [
        ".Trash",
        ".git",
        ".svn",
        ".hg",
        "node_modules",
        "target",
        ".build",
        "DerivedData",
        "Pods",
        "__pycache__",
        ".venv",
        "venv",
        ".conda",
        ".mamba",
        ".cargo",
        ".npm",
        ".nuget",
        ".cache",
        "Caches",
        ".next",
        ".nuxt",
        "dist",
        "build"
    ]

    public static func defaultSettings() -> AppSettings {
        let home = NSHomeDirectory()
        var roots = [home, "/Applications", "/System/Applications"]
        let userApps = (home as NSString).appendingPathComponent("Applications")
        if FileManager.default.fileExists(atPath: userApps) && !roots.contains(userApps) {
            // Covered by home already, so no duplicate needed.
            _ = userApps
        }
        roots = Array(NSOrderedSet(array: roots).compactMap { $0 as? String })
        return AppSettings(
            hotkeyMode: .commandSpace,
            enableFallbackOptionSpace: true,
            indexedRoots: roots,
            includeExternalVolumes: true,
            includeICloudDrive: true,
            includeHiddenFiles: false,
            excludeHomeLibrary: true,
            excludedFolderNames: defaultExcludedFolderNames,
            maxResults: 80,
            showPreviewByDefault: false,
            launchAtLogin: false
        )
    }
}

public enum AppSupportPaths {
    public static var directoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("QuickFind", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var settingsURL: URL {
        directoryURL.appendingPathComponent("settings.json")
    }

    public static var indexCacheURL: URL {
        directoryURL.appendingPathComponent("index-v1.bin")
    }

    public static var frecencyURL: URL {
        directoryURL.appendingPathComponent("frecency.json")
    }
}

public final class SettingsStore {
    private let url: URL

    public init(url: URL = AppSupportPaths.settingsURL) {
        self.url = url
    }

    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return .defaultSettings()
        }
        return decoded
    }

    public func save(_ settings: AppSettings) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(settings) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
