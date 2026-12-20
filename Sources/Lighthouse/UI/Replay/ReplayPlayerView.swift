import SwiftUI
import LighthouseReplayKit

/// Plays a recording inside the Lighthouse window (`MediaPlayerOverlay`), with an "Edit" button for the editor.
struct ReplayPlayerOverlay: View {
    private var app: AppModel { AppModel.shared }
    var rec: ReplayRecording

    var body: some View {
        MediaPlayerOverlay(url: rec.url, name: rec.name, edit: {
            let r = rec
            app.replay.playing = nil
            app.replay.open(r)
        }, close: { app.replay.playing = nil })
    }
}
