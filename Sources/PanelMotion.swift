import SwiftUI

// Integrate a smoothstep velocity curve so reversing a drag preserves the current phase.
@Observable final class PanelMotion {
    private(set) var stopped = false
    private var start = Date()
    private var phase = Date()
    private var initial = 1.0
    private var target = 1.0
    private var pauseTask: Task<Void, Never>?

    func speed(at date: Date) -> Double {
        let t = min(1, max(0, date.timeIntervalSince(start) / 0.25))
        return initial + (target - initial) * t * t * (3 - 2 * t)
    }

    func time(_ date: Date) -> Date {
        let elapsed = max(0, date.timeIntervalSince(start))
        let t = min(1, elapsed / 0.25)
        let distance = 0.25 * (initial * t + (target - initial) * t * t * t * (1 - t / 2))
        return phase.addingTimeInterval(distance + max(0, elapsed - 0.25) * target)
    }

    @MainActor func setPaused(_ paused: Bool, immediate: Bool = false) {
        let next = paused ? 0.0 : 1.0
        guard immediate || next != target else { return }
        pauseTask?.cancel()
        let now = Date()
        let current = time(now)
        initial = immediate ? next : speed(at: now)
        phase = current
        start = now
        target = next
        stopped = paused && immediate
        if paused && !immediate {
            pauseTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { self?.stopped = true }
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var panelMotion: PanelMotion? = nil
    @Entry var panelContentVisible = true
}
