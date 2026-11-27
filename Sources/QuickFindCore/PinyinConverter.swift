import Foundation

public struct PinyinResult: Sendable {
    public let full: String
    public let initials: String
}

/// Fast thread-safe Mandarin Pinyin converter with per-scalar caching.
/// Pure ASCII strings take a zero-allocation fast path returning empty strings.
public final class PinyinConverter: @unchecked Sendable {
    public static let shared = PinyinConverter()

    private let lock = NSLock()
    private var scalarCache: [UInt32: String] = [:]

    public init() {}

    public func convert(_ input: String) -> PinyinResult {
        var hasNonASCII = false
        for scalar in input.unicodeScalars {
            if !scalar.isASCII {
                hasNonASCII = true
                break
            }
        }
        if !hasNonASCII {
            return PinyinResult(full: "", initials: "")
        }

        var full = ""
        full.reserveCapacity(input.count * 3)
        var initials = ""
        initials.reserveCapacity(input.count)

        var previousWasWordASCII = false

        for scalar in input.unicodeScalars {
            if scalar.isASCII {
                let value = scalar.value
                let isAlphaNum = (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
                let loweredScalar = (value >= 65 && value <= 90) ? UnicodeScalar(value + 32)! : scalar
                full.unicodeScalars.append(loweredScalar)

                if isAlphaNum {
                    let isDigit = (value >= 48 && value <= 57)
                    if isDigit || !previousWasWordASCII || (value >= 65 && value <= 90) {
                        initials.unicodeScalars.append(loweredScalar)
                    }
                    previousWasWordASCII = true
                } else {
                    previousWasWordASCII = false
                }
            } else {
                previousWasWordASCII = false
                let syllable = pinyinForScalar(scalar)
                if !syllable.isEmpty {
                    full.append(syllable)
                    if let first = syllable.first {
                        initials.append(first)
                    }
                }
            }
        }

        return PinyinResult(full: full, initials: initials)
    }

    /// Returns character indices in `name` corresponding to a pinyin full or initials match.
    /// Called only on top displayed results for UI highlighting.
    public func highlightIndices(in name: String, queryToken token: String) -> [Int] {
        guard !token.isEmpty else { return [] }
        let chars = Array(name)
        var fullStr = ""
        var fullOwner: [Int] = []
        var initStr = ""
        var initOwner: [Int] = []

        var prevASCIIWord = false
        for (idx, ch) in chars.enumerated() {
            let scalars = ch.unicodeScalars
            if scalars.count == 1, let s = scalars.first, s.isASCII {
                let v = s.value
                let isAlphaNum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
                let lower = (v >= 65 && v <= 90) ? UnicodeScalar(v + 32)! : s
                fullStr.unicodeScalars.append(lower)
                fullOwner.append(idx)
                if isAlphaNum {
                    let isDigit = (v >= 48 && v <= 57)
                    if isDigit || !prevASCIIWord || (v >= 65 && v <= 90) {
                        initStr.unicodeScalars.append(lower)
                        initOwner.append(idx)
                    }
                    prevASCIIWord = true
                } else {
                    prevASCIIWord = false
                }
            } else {
                prevASCIIWord = false
                for s in scalars {
                    let syllable = pinyinForScalar(s)
                    if !syllable.isEmpty {
                        for c in syllable {
                            fullStr.append(c)
                            fullOwner.append(idx)
                        }
                        if let first = syllable.first {
                            initStr.append(first)
                            initOwner.append(idx)
                        }
                    }
                }
            }
        }

        if let range = initStr.range(of: token) {
            let start = initStr.distance(from: initStr.startIndex, to: range.lowerBound)
            let end = initStr.distance(from: initStr.startIndex, to: range.upperBound)
            return Array(Set(initOwner[start..<end])).sorted()
        }

        if let range = fullStr.range(of: token) {
            let start = fullStr.distance(from: fullStr.startIndex, to: range.lowerBound)
            let end = fullStr.distance(from: fullStr.startIndex, to: range.upperBound)
            return Array(Set(fullOwner[start..<end])).sorted()
        }

        return []
    }

    private func pinyinForScalar(_ scalar: UnicodeScalar) -> String {
        let key = scalar.value
        lock.lock()
        if let cached = scalarCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        // Skip common CJK punctuation & symbols quickly.
        let isLikelyCJKOrLetter =
            (key >= 0x3400 && key <= 0x9FFF) ||
            (key >= 0xF900 && key <= 0xFAFF) ||
            (key >= 0x20000 && key <= 0x2FA1F) ||
            CharacterSet.letters.contains(scalar)

        let result: String
        if !isLikelyCJKOrLetter {
            result = ""
        } else {
            let mutable = NSMutableString(string: String(scalar))
            CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
            CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
            let raw = (mutable as String).lowercased()
            var cleaned = ""
            cleaned.reserveCapacity(raw.count)
            for s in raw.unicodeScalars {
                if (s.value >= 97 && s.value <= 122) || (s.value >= 48 && s.value <= 57) {
                    cleaned.unicodeScalars.append(s)
                }
            }
            result = cleaned
        }

        lock.lock()
        scalarCache[key] = result
        lock.unlock()
        return result
    }
}
