import SwiftUI
import UIKit

/// App state; bridges AMAirPlayServer (Objective-C) to SwiftUI. Main thread only.
final class ReceiverModel: NSObject, ObservableObject, AMAirPlayServerDelegate {
    let video = AMVideoRenderer()
    let audio = AMAudioRenderer()
    private(set) lazy var server: AMAirPlayServer = {
        let s = AMAirPlayServer(video: video, audio: audio)
        s.delegate = self
        return s
    }()

    @Published var state: AMServerState = .stopped
    @Published var statusMessage = ""
    @Published var connections = 0
    @Published var clientName: String?
    @Published var mirroring = false
    @Published var pin: String?
    @Published var coverArt: UIImage?
    @Published var advertisedName = AppSettings.defaultName
    @Published var port: UInt16 = 0
    @Published var selfTestRunning = false
    @Published var selfTestResult: String?

    private var selfTest: AMVideoSelfTest?

    private var wantsRunning = false
    private var runningConfigKey = ""

    /// Called on every `.active` scene phase. Control Center / Notification Center /
    /// call banners only go active -> inactive -> active, so an already running server
    /// is left alone (a restart would drop the mirroring session).
    func start() {
        if wantsRunning && (state == .running || state == .starting) { return }
        wantsRunning = true
        startServer()
    }

    private func startServer() {
        applyRendererSettings()
        let config = AppSettings.makeConfig()
        advertisedName = config.name
        runningConfigKey = AppSettings.key(for: config)
        server.start(with: config)
    }

    func stop() {
        wantsRunning = false
        server.stop()
    }

    /// Applies changed settings.
    /// Applies changed settings; does nothing (keeps a live session) if nothing changed.
    func restart() {
        applyRendererSettings()
        guard wantsRunning else { return }
        if AppSettings.key(for: AppSettings.makeConfig()) != runningConfigKey || state == .failed {
            startServer()
        }
    }

    /// Feeds the renderer a VideoToolbox-encoded H.264 / H.265 stream in UxPlay's
    /// Annex-B form, rotating landscape <-> portrait (no AirPlay client needed).
    func runVideoSelfTest() {
        guard !selfTestRunning, !mirroring else { return }
        selfTestRunning = true
        selfTestResult = nil
        let test = AMVideoSelfTest(renderer: video)
        selfTest = test
        test.run { [weak self] ok, summary in
            guard let self else { return }
            self.selfTestRunning = false
            self.selfTest = nil
            self.video.reset()
            self.selfTestResult = (ok ? "통과\n" : "실패\n") + summary
        }
    }

    /// Settings that apply to the renderers live, without restarting the server.
    private func applyRendererSettings() {
        video.smoothing = UserDefaults.standard.bool(forKey: SettingsKey.videoSmoothing)
    }

    private func updateIdleTimer() {
        // keep the screen on while a client is connected / mirroring
        UIApplication.shared.isIdleTimerDisabled = connections > 0 || mirroring
    }

    // MARK: AMAirPlayServerDelegate (main thread)

    func server(_ server: AMAirPlayServer, stateChanged state: AMServerState, message: String?) {
        self.state = state
        if let message { statusMessage = message }
        port = server.boundPort
    }

    func server(_ server: AMAirPlayServer, connectionsChanged count: Int) {
        connections = count
        if count == 0 {
            clientName = nil
            coverArt = nil
            pin = nil
        }
        updateIdleTimer()
    }

    func server(_ server: AMAirPlayServer, clientConnected name: String, model: String) {
        clientName = name.isEmpty ? model : name
    }

    func server(_ server: AMAirPlayServer, mirroringActive active: Bool) {
        mirroring = active
        if active { pin = nil }
        updateIdleTimer()
    }

    func server(_ server: AMAirPlayServer, showPIN pin: String?) {
        self.pin = pin
    }

    func server(_ server: AMAirPlayServer, coverArt image: UIImage?) {
        coverArt = image
    }
}
