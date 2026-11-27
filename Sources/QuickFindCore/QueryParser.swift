import Foundation

public enum QueryToken: Equatable, Sendable {
    case text(String)
    case pathFragment(String)
}

public struct ParsedQuery: Equatable, Sendable {
    public let rawQuery: String
    public let tokens: [QueryToken]
    public let requiredExtensions: [String]
    public let onlyFolders: Bool
    public let onlyApps: Bool
    public let category: SearchCategory

    public var isEmpty: Bool {
        tokens.isEmpty && requiredExtensions.isEmpty && !onlyFolders && !onlyApps && category == .all
    }
}

public enum QueryParser {
    public static func parse(_ raw: String, category: SearchCategory = .all) -> ParsedQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedQuery(
                rawQuery: raw,
                tokens: [],
                requiredExtensions: [],
                onlyFolders: category == .folders,
                onlyApps: category == .apps,
                category: category
            )
        }

        let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map { String($0).lowercased() }
        var tokens: [QueryToken] = []
        var extensions: [String] = []
        var onlyFolders = (category == .folders)
        var onlyApps = (category == .apps)

        for part in parts {
            if part.hasPrefix("ext:") {
                let ext = String(part.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if !ext.isEmpty {
                    extensions.append(ext)
                }
                continue
            }
            if part.hasPrefix("*.") && part.count > 2 {
                let ext = String(part.dropFirst(2))
                extensions.append(ext)
                continue
            }
            if part == "dir:" || part == "folder:" || part == "f:" {
                onlyFolders = true
                continue
            }
            if part.hasPrefix("dir:") || part.hasPrefix("folder:") || part.hasPrefix("f:") {
                onlyFolders = true
                let rest = part.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
                if !rest.isEmpty {
                    tokens.append(rest.contains("/") ? .pathFragment(rest) : .text(rest))
                }
                continue
            }
            if part == "app:" {
                onlyApps = true
                continue
            }
            if part.hasPrefix("app:") {
                onlyApps = true
                let rest = String(part.dropFirst(4))
                if !rest.isEmpty {
                    tokens.append(.text(rest))
                }
                continue
            }
            if part.hasPrefix("in:") || part.hasPrefix("path:") {
                let rest = part.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
                if !rest.isEmpty {
                    tokens.append(.pathFragment(rest))
                }
                continue
            }
            if part.hasPrefix(".") && part.count >= 2 && part.count <= 10 && !part.dropFirst().contains(".") && !part.contains("/") {
                // Treat `.pdf`, `.xlsx`, `.swift` as extension filter unless there are other dots.
                let ext = String(part.dropFirst())
                if ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    extensions.append(ext)
                    continue
                }
            }
            if part.contains("/") {
                let cleaned = part.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !cleaned.isEmpty {
                    tokens.append(.pathFragment(cleaned))
                }
                continue
            }
            tokens.append(.text(part))
        }

        return ParsedQuery(
            rawQuery: raw,
            tokens: tokens,
            requiredExtensions: extensions,
            onlyFolders: onlyFolders,
            onlyApps: onlyApps,
            category: category
        )
    }
}
