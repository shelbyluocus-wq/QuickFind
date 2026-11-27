import AppKit

/// Fast in-memory icon cache for native macOS file & application icons.
@MainActor
public final class IconCache {
    public static let shared = IconCache()

    private let smallCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 600
        return c
    }()

    private let largeCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 120
        return c
    }()

    public func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = smallCache.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 24, height: 24)
        smallCache.setObject(img, forKey: key)
        return img
    }

    public func largeIcon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = largeCache.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 128, height: 128)
        largeCache.setObject(img, forKey: key)
        return img
    }

    public func clear() {
        smallCache.removeAllObjects()
        largeCache.removeAllObjects()
    }
}
