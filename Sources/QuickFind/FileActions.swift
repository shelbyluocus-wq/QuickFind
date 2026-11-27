import AppKit
import QuickFindCore

public enum FileActionKind: String, CaseIterable, Identifiable {
    case open
    case revealInFinder
    case quickLook
    case copyPath
    case copyFile
    case copyName
    case openInTerminal
    case moveToTrash

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .open: return "打开"
        case .revealInFinder: return "在访达中显示"
        case .quickLook: return "快速预览"
        case .copyPath: return "复制完整路径"
        case .copyFile: return "复制文件"
        case .copyName: return "复制名称"
        case .openInTerminal: return "在终端中打开所在文件夹"
        case .moveToTrash: return "移到废纸篓"
        }
    }

    public var shortcutLabel: String {
        switch self {
        case .open: return "↩"
        case .revealInFinder: return "⌘↩"
        case .quickLook: return "⇧Space"
        case .copyPath: return "⌘⇧C"
        case .copyFile: return "⌥⌘C"
        case .copyName: return ""
        case .openInTerminal: return "⌘T"
        case .moveToTrash: return "⌘⌫"
        }
    }

    public var systemImage: String {
        switch self {
        case .open: return "arrow.up.forward.app"
        case .revealInFinder: return "folder"
        case .quickLook: return "eye"
        case .copyPath: return "doc.on.clipboard"
        case .copyFile: return "document.on.document"
        case .copyName: return "textformat"
        case .openInTerminal: return "terminal"
        case .moveToTrash: return "trash"
        }
    }

    public var isDestructive: Bool {
        self == .moveToTrash
    }
}

@MainActor
public enum FileActions {
    public static func open(_ entry: IndexedEntry) {
        let url = URL(fileURLWithPath: entry.path)
        NSWorkspace.shared.open(url)
    }

    public static func revealInFinder(_ entry: IndexedEntry) {
        let url = URL(fileURLWithPath: entry.path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public static func copyPath(_ entry: IndexedEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(entry.path, forType: .string)
    }

    public static func copyName(_ entry: IndexedEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(entry.name, forType: .string)
    }

    public static func copyFile(_ entry: IndexedEntry) {
        let url = URL(fileURLWithPath: entry.path)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
    }

    public static func openInTerminal(_ entry: IndexedEntry) {
        let targetDir: URL
        if entry.isDirectory && !entry.isApplication {
            targetDir = URL(fileURLWithPath: entry.path, isDirectory: true)
        } else {
            targetDir = URL(fileURLWithPath: entry.parentPath, isDirectory: true)
        }

        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([targetDir], withApplicationAt: terminalURL, configuration: config)
    }

    public static func moveToTrash(_ entry: IndexedEntry, completion: @escaping @MainActor (Bool) -> Void) {
        let url = URL(fileURLWithPath: entry.path)
        NSWorkspace.shared.recycle([url]) { _, error in
            Task { @MainActor in
                completion(error == nil)
            }
        }
    }
}
