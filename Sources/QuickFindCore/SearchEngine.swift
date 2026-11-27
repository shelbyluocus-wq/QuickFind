import Foundation

public struct SearchEngine: Sendable {
    public init() {}

    public func search(
        entries: [IndexedEntry],
        query rawQuery: String,
        category: SearchCategory = .all,
        frecencyScores: [String: Int] = [:],
        limit: Int = 80,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [SearchResult] {
        let parsed = QueryParser.parse(rawQuery, category: category)
        let now = Date().timeIntervalSince1970

        // Empty query with no filter: surface frecency history (most frequently / recently used items)
        if parsed.tokens.isEmpty && parsed.requiredExtensions.isEmpty && !parsed.onlyFolders && !parsed.onlyApps && parsed.category == .all {
            if frecencyScores.isEmpty {
                return []
            }
            var ranked: [(IndexedEntry, Int)] = []
            ranked.reserveCapacity(min(limit, frecencyScores.count))
            for entry in entries {
                if let fScore = frecencyScores[entry.path], fScore > 0 {
                    ranked.append((entry, fScore))
                }
            }
            ranked.sort { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.nameLower < rhs.0.nameLower
            }
            return ranked.prefix(limit).map { SearchResult(entry: $0.0, score: $0.1, matchedNameIndices: []) }
        }

        let count = entries.count
        guard count > 0 else { return [] }

        let scored: [(IndexedEntry, Int)]
        if count >= 24_000 {
            scored = parallelScore(
                entries: entries,
                parsed: parsed,
                frecencyScores: frecencyScores,
                now: now,
                perChunkLimit: max(limit * 2, 120),
                isCancelled: isCancelled
            )
        } else {
            scored = scoreSlice(
                entries: entries,
                range: 0..<count,
                parsed: parsed,
                frecencyScores: frecencyScores,
                now: now,
                isCancelled: isCancelled
            )
        }

        if isCancelled() { return [] }

        let top = topK(scored, limit: limit)
        return top.map { (entry, score) in
            let highlights = computeHighlightIndices(entry: entry, parsed: parsed)
            return SearchResult(entry: entry, score: score, matchedNameIndices: highlights)
        }
    }

    private func parallelScore(
        entries: [IndexedEntry],
        parsed: ParsedQuery,
        frecencyScores: [String: Int],
        now: TimeInterval,
        perChunkLimit: Int,
        isCancelled: @Sendable () -> Bool
    ) -> [(IndexedEntry, Int)] {
        let workerCount = max(2, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let chunkSize = (entries.count + workerCount - 1) / workerCount
        var chunkBuckets = Array<[(IndexedEntry, Int)]>(repeating: [], count: workerCount)

        chunkBuckets.withUnsafeMutableBufferPointer { buffer in
            DispatchQueue.concurrentPerform(iterations: workerCount) { idx in
                if isCancelled() { return }
                let start = idx * chunkSize
                let end = min(start + chunkSize, entries.count)
                guard start < end else { return }
                let local = scoreSlice(
                    entries: entries,
                    range: start..<end,
                    parsed: parsed,
                    frecencyScores: frecencyScores,
                    now: now,
                    isCancelled: isCancelled
                )
                buffer[idx] = topK(local, limit: perChunkLimit)
            }
        }

        var merged: [(IndexedEntry, Int)] = []
        merged.reserveCapacity(workerCount * perChunkLimit)
        for bucket in chunkBuckets {
            merged.append(contentsOf: bucket)
        }
        return merged
    }

    private func scoreSlice(
        entries: [IndexedEntry],
        range: Range<Int>,
        parsed: ParsedQuery,
        frecencyScores: [String: Int],
        now: TimeInterval,
        isCancelled: @Sendable () -> Bool
    ) -> [(IndexedEntry, Int)] {
        var matches: [(IndexedEntry, Int)] = []
        matches.reserveCapacity(128)

        var step = 0
        for idx in range {
            step += 1
            if (step & 2047) == 0 && isCancelled() {
                return []
            }
            let entry = entries[idx]
            if let score = evaluate(entry: entry, parsed: parsed, frecencyScores: frecencyScores, now: now) {
                matches.append((entry, score))
            }
        }
        return matches
    }

    private func evaluate(
        entry: IndexedEntry,
        parsed: ParsedQuery,
        frecencyScores: [String: Int],
        now: TimeInterval
    ) -> Int? {
        if parsed.onlyApps && !entry.isApplication { return nil }
        if parsed.onlyFolders && (!entry.isDirectory || entry.isApplication) { return nil }
        if parsed.category != .all && !parsed.category.matches(entry) { return nil }

        if !parsed.requiredExtensions.isEmpty {
            if entry.isDirectory { return nil }
            var extMatched = false
            for ext in parsed.requiredExtensions {
                if entry.extLower == ext || entry.extLower.hasPrefix(ext) {
                    extMatched = true
                    break
                }
            }
            if !extMatched { return nil }
        }

        // Category or extension only query (no text tokens)
        if parsed.tokens.isEmpty {
            var base = 200
            if entry.isApplication { base += 180 }
            if let f = frecencyScores[entry.path] { base += min(500, f) }
            base += recencyBonus(modifiedAt: entry.modifiedAt, now: now)
            base -= min(60, entry.pathDepth * 4)
            return base
        }

        var totalScore = 0
        var matchedNameAtLeastOnce = false

        for token in parsed.tokens {
            switch token {
            case .pathFragment(let fragment):
                // Match against full lowercase path (parent + "/" + name)
                if entry.parentLower.contains(fragment) || entry.nameLower.contains(fragment) {
                    totalScore += 420
                } else {
                    let fullPathLower = entry.parentLower + "/" + entry.nameLower
                    if fullPathLower.contains(fragment) {
                        totalScore += 460
                        matchedNameAtLeastOnce = true
                    } else {
                        return nil
                    }
                }

            case .text(let term):
                guard let (tokenScore, hitName) = scoreTextToken(term, entry: entry) else {
                    return nil
                }
                totalScore += tokenScore
                if hitName {
                    matchedNameAtLeastOnce = true
                }
            }
        }

        if matchedNameAtLeastOnce {
            if entry.isApplication {
                totalScore += 260
            } else if entry.isDirectory {
                totalScore += 55
            }
            // Prefer concise filenames when scores tie
            totalScore -= min(80, entry.nameLower.count * 2)
        } else {
            // Only matched parent path -> demote clearly below filename matches
            totalScore -= 120
        }

        // Prefer shallower directories slightly
        totalScore -= min(70, entry.pathDepth * 5)

        // Frecency learning bonus
        if let f = frecencyScores[entry.path], f > 0 {
            totalScore += min(520, f)
        }

        // Gentle recency boost
        totalScore += recencyBonus(modifiedAt: entry.modifiedAt, now: now)

        return totalScore
    }

    private func scoreTextToken(_ term: String, entry: IndexedEntry) -> (Int, Bool)? {
        let nameLower = entry.nameLower
        let locLower = entry.localizedNameLower

        // 1. Exact filename, stem, or localized app name match
        if nameLower == term || (!locLower.isEmpty && locLower == term) {
            return (1300, true)
        }
        if entry.stemLower == term {
            return (1240, true)
        }

        // 2. Prefix match in filename or localized app name
        if nameLower.hasPrefix(term) || (!locLower.isEmpty && locLower.hasPrefix(term)) {
            return (960, true)
        }

        // 3. Substring match in filename or localized app name (with word boundary bonus)
        if !locLower.isEmpty && locLower.contains(term) {
            return (800, true)
        }
        if let range = nameLower.range(of: term) {
            let isBoundary: Bool
            if range.lowerBound == nameLower.startIndex {
                isBoundary = true
            } else {
                let prev = nameLower[nameLower.index(before: range.lowerBound)]
                isBoundary = prev == " " || prev == "_" || prev == "-" || prev == "." || prev == "(" || prev == "["
            }
            return (isBoundary ? 790 : 660, true)
        }

        // 4. Pinyin matching (only when non-ASCII filename produced pinyin)
        if !entry.pinyinInitials.isEmpty {
            if entry.pinyinInitials == term {
                return (1080, true)
            }
            if entry.pinyinInitials.hasPrefix(term) {
                return (840, true)
            }
            if entry.pinyinFull == term {
                return (1040, true)
            }
            if entry.pinyinFull.hasPrefix(term) {
                return (790, true)
            }
            if entry.pinyinInitials.contains(term) {
                return (650, true)
            }
            if entry.pinyinFull.contains(term) {
                return (590, true)
            }
        }

        // 5. Fuzzy subsequence match in filename (for terms >= 2 chars)
        if term.count >= 2 && term.count <= 24 {
            if let fuzzyScore = fuzzySubsequenceScore(query: term, target: nameLower) {
                return (fuzzyScore, true)
            }
            if !entry.pinyinInitials.isEmpty,
               let pyFuzzy = fuzzySubsequenceScore(query: term, target: entry.pinyinInitials) {
                return (pyFuzzy - 40, true)
            }
        }

        // 6. Parent path substring match (e.g., typing "github readme" finds README inside GitHub)
        if entry.parentLower.contains(term) {
            return (220, false)
        }

        return nil
    }

    /// Fast UTF-8 subsequence fuzzy scorer. Returns nil if not a subsequence.
    private func fuzzySubsequenceScore(query: String, target: String) -> Int? {
        let qBytes = Array(query.utf8)
        let tBytes = Array(target.utf8)
        guard qBytes.count <= tBytes.count else { return nil }

        var qIdx = 0
        var lastMatchPos = -2
        var consecutiveRuns = 0
        var boundaryHits = 0
        var firstMatchPos = -1

        for tIdx in 0..<tBytes.count {
            if tBytes[tIdx] == qBytes[qIdx] {
                if firstMatchPos == -1 { firstMatchPos = tIdx }
                if tIdx == lastMatchPos + 1 {
                    consecutiveRuns += 1
                }
                if tIdx == 0 || isWordSeparator(tBytes[tIdx - 1]) {
                    boundaryHits += 1
                }
                lastMatchPos = tIdx
                qIdx += 1
                if qIdx == qBytes.count {
                    break
                }
            }
        }

        guard qIdx == qBytes.count else { return nil }

        let span = max(1, lastMatchPos - firstMatchPos + 1)
        let tightnessPenalty = min(140, (span - qBytes.count) * 4)
        let score = 340 + consecutiveRuns * 28 + boundaryHits * 35 - tightnessPenalty - min(40, firstMatchPos * 2)
        return max(180, min(560, score))
    }

    @inline(__always)
    private func isWordSeparator(_ byte: UInt8) -> Bool {
        // space, '_', '-', '.', '/', '(', '['
        byte == 32 || byte == 95 || byte == 45 || byte == 46 || byte == 47 || byte == 40 || byte == 91
    }

    @inline(__always)
    private func recencyBonus(modifiedAt: TimeInterval, now: TimeInterval) -> Int {
        let age = max(0, now - modifiedAt)
        if age < 3_600 { return 45 }          // within 1 hour
        if age < 86_400 { return 32 }         // within 1 day
        if age < 86_400 * 7 { return 20 }     // within 1 week
        if age < 86_400 * 30 { return 10 }    // within 1 month
        return 0
    }

    private func topK(_ items: [(IndexedEntry, Int)], limit: Int) -> [(IndexedEntry, Int)] {
        guard items.count > limit else {
            return items.sorted(by: compareScored)
        }
        return Array(items.sorted(by: compareScored).prefix(limit))
    }

    private func compareScored(_ lhs: (IndexedEntry, Int), _ rhs: (IndexedEntry, Int)) -> Bool {
        if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
        if lhs.0.nameLower.count != rhs.0.nameLower.count {
            return lhs.0.nameLower.count < rhs.0.nameLower.count
        }
        return lhs.0.nameLower < rhs.0.nameLower
    }

    private func computeHighlightIndices(entry: IndexedEntry, parsed: ParsedQuery) -> [Int] {
        var matched = Set<Int>()
        let shownName = entry.displayName
        let shownLower = shownName.lowercased()
        let nameChars = Array(shownLower)

        for token in parsed.tokens {
            let term: String
            switch token {
            case .text(let t): term = t
            case .pathFragment(let p):
                term = p.split(separator: "/").last.map(String.init) ?? p
            }
            guard !term.isEmpty else { continue }

            // Direct substring highlight
            if let range = shownLower.range(of: term) {
                let start = shownLower.distance(from: shownLower.startIndex, to: range.lowerBound)
                let end = shownLower.distance(from: shownLower.startIndex, to: range.upperBound)
                for i in start..<end where i < nameChars.count {
                    matched.insert(i)
                }
                continue
            }

            // Pinyin highlight
            if !entry.pinyinInitials.isEmpty {
                let pyIndices = PinyinConverter.shared.highlightIndices(in: shownName, queryToken: term)
                if !pyIndices.isEmpty {
                    matched.formUnion(pyIndices)
                    continue
                }
            }

            // Fuzzy subsequence highlight
            let termChars = Array(term)
            var tIdx = 0
            var candidate: [Int] = []
            for (idx, ch) in nameChars.enumerated() {
                if ch == termChars[tIdx] {
                    candidate.append(idx)
                    tIdx += 1
                    if tIdx == termChars.count { break }
                }
            }
            if tIdx == termChars.count {
                matched.formUnion(candidate)
            }
        }

        return matched.sorted()
    }
}
