import SwiftUI
import AVFoundation

@main
struct DavinchiMotionApp: App {
    init() {
        // Lets video audio play even when the silent switch is on.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            EditorView()
                .preferredColorScheme(.dark)
        }
    }
}
