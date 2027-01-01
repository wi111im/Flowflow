import Foundation

struct LyricPlaybackPosition: Equatable {
    let highlightedLyricID: LyricLine.ID?
    let nextTransitionTime: TimeInterval?
}

/// Rebuilt when the lyrics change. Retain the first match for duplicate IDs,
/// as in the original linear lookup.
struct LyricPlaybackTimeline {
    private let lines: [LyricLine]
    private let indices: [LyricLine.ID: Int]
    private let latestEnds: [TimeInterval]
    private let inheritedOwners: [LyricLine.ID: LyricLine.ID]

    init(_ lines: [LyricLine]) {
        self.lines = lines
        var indices = [LyricLine.ID: Int](minimumCapacity: lines.count)
        var ends = [TimeInterval]()
        ends.reserveCapacity(lines.count)
        var latestEnd = -TimeInterval.infinity
        var hasSecondaryVoice = false
        for (index, line) in lines.enumerated() {
            let id = line.id
            if indices[id] == nil { indices[id] = index }
            if line.agent?.alignment == .flipped { hasSecondaryVoice = true }
            if let duration = line.duration, duration > 0 {
                latestEnd = max(latestEnd, line.time + duration)
            }
            ends.append(latestEnd)
        }
        self.indices = indices
        latestEnds = ends
        inheritedOwners = hasSecondaryVoice ? Self.focusOwners(in: lines) : [:]
    }

    func index(for id: LyricLine.ID?) -> Int? {
        guard let id else { return nil }
        return indices[id]
    }

    func position(at time: TimeInterval) -> LyricPlaybackPosition {
        var start = 0
        var end = lines.count
        while start < end {
            let middle = start + (end - start) / 2
            if lines[middle].time <= time { start = middle + 1 }
            else { end = middle }
        }
        var boundary = start < lines.count ? lines[start].time : nil
        guard start > 0 else {
            return LyricPlaybackPosition(highlightedLyricID: nil, nextTransitionTime: boundary)
        }

        let latest = lines[start - 1]
        var primary: LyricLine?
        var secondary: LyricLine?
        // Equal-time lines can share an ID even when only one has a duration.
        // Keep that whole group, then stop once no earlier line can overlap.
        for i in (0..<start).reversed() {
            let line = lines[i]
            if line.time < latest.time && latestEnds[i] <= time { break }
            if let duration = line.duration, duration > 0 {
                let endTime = line.time + duration
                guard endTime > time else { continue }
                if endTime < (boundary ?? .infinity) { boundary = endTime }
            } else if line.id != latest.id {
                continue
            }
            if line.agent?.alignment != .flipped {
                if primary == nil { primary = line }
            } else if secondary == nil {
                secondary = line
            }
        }
        let focus = primary ?? secondary ?? latest
        let focusID = focus.id
        let id = focus.agent?.alignment == .flipped ? inheritedOwners[focusID] ?? focusID : focusID
        return LyricPlaybackPosition(highlightedLyricID: id, nextTransitionTime: boundary)
    }

    /// A secondary voice keeps the scroll owner of its overlapping group.
    /// Resolve each ID once in playback order, including duplicate IDs.
    private static func focusOwners(in lines: [LyricLine]) -> [LyricLine.ID: LyricLine.ID] {
        typealias FocusEntry = (
            endTime: TimeInterval,
            ownerID: LyricLine.ID,
            isPrimary: Bool
        )
        var overlappingEntries: [FocusEntry] = []

        var owners = [LyricLine.ID: LyricLine.ID]()
        for line in lines {
            overlappingEntries.removeAll {
                $0.endTime <= line.time
            }

            let id = line.id
            let isPrimary = line.agent?.alignment != .flipped
            let ownerID: LyricLine.ID
            if isPrimary {
                ownerID = id
            } else if let primaryEntry = overlappingEntries.last(where: {
                $0.isPrimary
            }) {
                ownerID = primaryEntry.ownerID
            } else {
                ownerID = overlappingEntries.last?.ownerID ?? id
            }

            if owners[id] == nil { owners[id] = ownerID }

            guard let duration = line.duration,
                  duration > 0 else {
                continue
            }
            overlappingEntries.append(
                (
                    endTime: line.time + duration,
                    ownerID: ownerID,
                    isPrimary: isPrimary
                )
            )
        }

        return owners
    }
}
