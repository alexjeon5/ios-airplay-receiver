import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: ReceiverModel
    @AppStorage(SettingsKey.debugOverlay) private var debugOverlay = false
    @State private var showSettings = false
    @State private var showLog = false
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(renderer: model.video)
                .ignoresSafeArea()
                .opacity(model.mirroring || model.selfTestRunning ? 1 : 0)

            if !model.mirroring && !model.selfTestRunning {
                if model.connections > 0 && model.coverArt != nil {
                    AudioOnlyView()
                } else {
                    IdleView()
                }
            }

            if debugOverlay {
                DebugOverlay()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(12)
                    .allowsHitTesting(false)
            }

            if let pin = model.pin {
                PinOverlay(pin: pin, clientName: model.clientName)
            }

            if controlsVisible || !model.mirroring {
                controls
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(16)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { revealControls() }
        .onChange(of: model.mirroring) { _, mirroring in
            if mirroring { scheduleHide(after: 2) } else { controlsVisible = true }
        }
        .sheet(isPresented: $showSettings, onDismiss: { model.restart() }) {
            SettingsView()
        }
        .sheet(isPresented: $showLog) {
            LogView()
        }
        .alert("영상 파이프라인 자체 테스트", isPresented: Binding(
            get: { model.selfTestResult != nil },
            set: { if !$0 { model.selfTestResult = nil } })) {
            Button("확인") { model.selfTestResult = nil }
        } message: {
            Text(model.selfTestResult ?? "")
        }
        .task {
            // automated check: launch with -AMVideoSelfTest YES
            if UserDefaults.standard.bool(forKey: "AMVideoSelfTest") {
                try? await Task.sleep(for: .seconds(1))
                model.runVideoSelfTest()
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button { debugOverlay.toggle() } label: {
                Image(systemName: debugOverlay ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.0percent")
            }
            .accessibilityLabel("디버그 오버레이")
            Button { showLog = true } label: { Image(systemName: "doc.text.magnifyingglass") }
                .accessibilityLabel("로그")
            Button { showSettings = true } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("설정")
        }
        .font(.title2)
        .buttonStyle(.bordered)
        .tint(.white)
    }

    private func revealControls() {
        withAnimation { controlsVisible = true }
        if model.mirroring { scheduleHide(after: 3) }
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, model.mirroring else { return }
            withAnimation { controlsVisible = false }
        }
    }
}
