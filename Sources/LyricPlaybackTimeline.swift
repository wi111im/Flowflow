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

    init(_ lines: [LyricLine]) {
        self.lines = lines
        var indices = [LyricLine.ID: Int](minimumCapacity: lines.count)
        var ends = [TimeInterval]()
        ends.reserveCapacity(lines.count)
        var latestEnd = -TimeInterval.infinity
        for (index, line) in lines.enumerated() {
            if indices[line.id] == nil { indices[line.id] = index }
            if let duration = line.duration, duration > 0 {
                latestEnd = max(latestEnd, line.time + duration)
            }
            ends.append(latestEnd)
        }
        self.indices = indices
        latestEnds = ends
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
        let id = focus.agent?.alignment == .flipped
            ? inheritedFocusLyricID(for: focus, in: lines[..<start]) : focus.id
        return LyricPlaybackPosition(highlightedLyricID: id, nextTransitionTime: boundary)
    }

    /// Overlapping independent agents join the current Apple Music focus
    /// group. They inherit its scroll owner instead of being promoted when
    /// the line that opened the group finishes.
    private func inheritedFocusLyricID(
        for target: LyricLine,
        in startedLyrics: ArraySlice<LyricLine>
    ) -> LyricLine.ID {
        typealias FocusEntry = (
            endTime: TimeInterval,
            ownerID: LyricLine.ID,
            isPrimary: Bool
        )
        var overlappingEntries: [FocusEntry] = []

        for line in startedLyrics {
            overlappingEntries.removeAll {
                $0.endTime <= line.time
            }

            let isPrimary = line.agent?.alignment != .flipped
            let ownerID: LyricLine.ID
            if isPrimary {
                ownerID = line.id
            } else if let primaryEntry = overlappingEntries.last(where: {
                $0.isPrimary
            }) {
                ownerID = primaryEntry.ownerID
            } else {
                ownerID = overlappingEntries.last?.ownerID ?? line.id
            }

            if line.id == target.id {
                return ownerID
            }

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

        return target.id
    }
}
