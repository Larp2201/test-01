import SwiftUI

enum Theme {
    static let background = Color(red: 0.05, green: 0.05, blue: 0.065)
    static let panel = Color(red: 0.085, green: 0.088, blue: 0.105)
    static let raised = Color(red: 0.14, green: 0.145, blue: 0.17)
    static let accent = Color(red: 1.0, green: 0.42, blue: 0.21)
}

extension LayerKind {
    var icon: String {
        switch self {
        case .video: return "film"
        case .image: return "photo"
        case .text: return "textformat"
        case .shape: return "square.on.circle"
        }
    }

    var tint: Color {
        switch self {
        case .video: return Color(red: 0.27, green: 0.52, blue: 0.95)
        case .image: return Color(red: 0.2, green: 0.68, blue: 0.5)
        case .text: return Color(red: 0.6, green: 0.42, blue: 0.95)
        case .shape: return Color(red: 0.92, green: 0.38, blue: 0.6)
        }
    }
}

extension RGBA {
    var swiftUIColor: Color { Color(uiColor: uiColor) }
}

enum Timecode {
    /// mm:ss.ff where ff is the frame number within the second.
    static func string(_ seconds: Double, fps: Int) -> String {
        let total = max(0, seconds.isFinite ? seconds : 0)
        let minutes = Int(total) / 60
        let secs = Int(total) % 60
        let frame = Int(((total - floor(total)) * Double(fps)).rounded(.down))
        return String(format: "%02d:%02d.%02d", minutes, secs, frame)
    }
}
