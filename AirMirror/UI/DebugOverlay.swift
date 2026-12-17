import SwiftUI

/// fps / bitrate / codec / resolution (P5), refreshed once per second.
struct DebugOverlay: View {
    @EnvironmentObject var model: ReceiverModel
    @State private var video = AMVideoStats()
    @State private var audio = AMAudioStats()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("VIDEO \(video.codec)  \(video.width)×\(video.height)")
            Text(String(format: "%.1f fps  %.0f kbps", video.fps, video.bitrateKbps))
            Text("frames \(video.frames)  dropped \(video.dropped)  late \(video.late)\(video.paused ? "  PAUSED" : "")")
            Text(String(format: "smooth %.0f ms  max gap %.0f ms  gaps>100ms %lu", video.latencyMs, video.maxGapMs, video.longGaps))
            Text("AUDIO \(audio.codec)  " + String(format: "buf %.0f / target %.0f ms  vol %.0f dB", audio.bufferedMs, audio.targetMs, audio.volumeDB))
            Text("packets \(audio.packets)  err \(audio.decodeErrors)  underrun \(audio.underruns)  drop \(audio.dropped)")
            Text("conn \(model.connections)  \(model.mirroring ? "mirroring" : "idle")  port \(String(model.port))")
        }
        .font(.system(size: 13, design: .monospaced))
        .foregroundStyle(.green)
        .padding(8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .onReceive(timer) { _ in
            video = model.video.stats()
            audio = model.audio.stats()
        }
        .onAppear {
            video = model.video.stats()
            audio = model.audio.stats()
        }
    }
}
