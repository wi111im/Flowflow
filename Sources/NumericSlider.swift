import SwiftUI

/// Keeps the slider and editable value in the same units, clamping typed values.
struct NumericSlider: View {
    @Binding var value: Double
    @Environment(\.settingsAccent) private var accent
    let range: ClosedRange<Double>
    var step: Double? = nil
    var scale: Double = 1
    var suffix: String = ""
    let label: String
    var aligned: Bool = false

    private var displayedValue: Binding<Double> {
        Binding(get: { value * scale }, set: { input in
            guard input.isFinite else { return }
            value = min(range.upperBound, max(range.lowerBound, input / scale))
        })
    }
    var body: some View {
        HStack(spacing: 6) {
            Slider(value: Binding(get: { value }, set: { input in
                let rounded = step.map { range.lowerBound + ((input - range.lowerBound) / $0).rounded() * $0 } ?? input
                value = min(range.upperBound, max(range.lowerBound, rounded))
            }), in: range)
            .accessibilityLabel(label)
            .overlay {
                // macOS mutes a black tint on the filled portion of a native slider.
                if accent == .black {
                    GeometryReader { geometry in
                        let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                        let width = max(0, geometry.size.width - 20) * CGFloat(min(1, max(0, fraction)))
                        Capsule()
                            .fill(accent)
                            .frame(width: width, height: 6)
                            .frame(maxHeight: .infinity)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            TextField(label, value: displayedValue, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
                .frame(width: 58).accessibilityLabel("\(label)数值")
            if aligned {
                Text(suffix)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .leading)
            } else if !suffix.isEmpty {
                Text(suffix).foregroundStyle(.secondary)
            }
        }
    }
}
