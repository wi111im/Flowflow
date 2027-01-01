import Foundation

enum FloatingLyricsBackgroundStyle: String {
    case transparent
    case material
    case light
    case dark
    case blurredArtwork

    var usesLightForeground: Bool {
        self == .dark || self == .blurredArtwork
    }
}
