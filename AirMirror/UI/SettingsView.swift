import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: ReceiverModel
    @Environment(\.dismiss) private var dismiss

    @AppStorage(SettingsKey.serverName) private var serverName = AppSettings.defaultName
    @AppStorage(SettingsKey.pinEnabled) private var pinEnabled = false
    @AppStorage(SettingsKey.h265Enabled) private var h265Enabled = true
    @AppStorage(SettingsKey.resolution) private var resolution = "1920x1080"
    @AppStorage(SettingsKey.maxFPS) private var maxFPS = 60
    @AppStorage(SettingsKey.fixedPorts) private var fixedPorts = true
    @AppStorage(SettingsKey.raopPort) private var raopPort = 7000
    @AppStorage(SettingsKey.mirrorPort) private var mirrorPort = 7100
    @AppStorage(SettingsKey.timingPort) private var timingPort = 7011
    @AppStorage(SettingsKey.controlPort) private var controlPort = 6001
    @AppStorage(SettingsKey.dataPort) private var dataPort = 6000
    @AppStorage(SettingsKey.debugOverlay) private var debugOverlay = false
    @AppStorage(SettingsKey.debugLog) private var debugLog = false
    @AppStorage(SettingsKey.videoSmoothing) private var videoSmoothing = true
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("서버 이름", text: $serverName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("서버 이름")
                } footer: {
                    Text("iPhone의 화면 미러링 목록에 이 이름으로 표시됩니다.")
                }

                Section {
                    Toggle("PIN 사용", isOn: $pinEnabled)
                    Button("페어링한 기기 모두 잊기", role: .destructive) { confirmForget = true }
                } header: {
                    Text("접근 제어")
                } footer: {
                    Text("켜면 처음 연결하는 iPhone에 4자리 PIN 입력을 요구합니다. 한 번 페어링한 기기는 기억합니다.")
                }

                Section {
                    Picker("최대 해상도", selection: $resolution) {
                        ForEach(AppSettings.resolutions, id: \.value) { Text($0.label).tag($0.value) }
                    }
                    Picker("최대 fps", selection: $maxFPS) {
                        Text("30").tag(30)
                        Text("60").tag(60)
                    }
                    .pickerStyle(.segmented)
                    Toggle("H.265 (HEVC) 허용", isOn: $h265Enabled)
                    Toggle("영상 부드럽게 (지터 버퍼)", isOn: $videoSmoothing)
                } header: {
                    Text("영상")
                } footer: {
                    Text("해상도·fps는 iPhone에 알려 주는 상한값이고, 실제 해상도는 iPhone이 화면 비율에 맞춰 정합니다. 4K는 H.265가 필요합니다. '영상 부드럽게'는 Wi-Fi에서 몰려 오는 프레임을 80~300 ms 늦춰 고르게 보여 줍니다. 끄면 지연은 가장 낮지만 끊겨 보일 수 있습니다.")
                }

                Section {
                    Toggle("고정 포트 사용 (UxPlay 기본값)", isOn: $fixedPorts)
                    if fixedPorts {
                        portField("RAOP / AirPlay (TCP)", $raopPort)
                        portField("미러링 영상 (TCP)", $mirrorPort)
                        portField("오디오 데이터 (UDP)", $dataPort)
                        portField("오디오 제어 (UDP)", $controlPort)
                        portField("시간 동기화 (UDP)", $timingPort)
                        Button("기본값으로 되돌리기") {
                            raopPort = 7000; mirrorPort = 7100; dataPort = 6000; controlPort = 6001; timingPort = 7011
                        }
                    }
                } header: {
                    Text("네트워크 포트")
                } footer: {
                    Text("다른 앱과 포트가 겹칠 때만 바꾸세요. 끄면 OS가 빈 포트를 고릅니다(방화벽이 없는 일반 Wi-Fi에서는 문제없음).")
                }

                Section("디버그") {
                    Toggle("디버그 오버레이 (fps, 비트레이트, 코덱, 해상도)", isOn: $debugOverlay)
                    Toggle("자세한 로그 (UxPlay debug)", isOn: $debugLog)
                    NavigationLink("로그 보기") { LogView(embedded: true) }
                    Button("영상 파이프라인 자체 테스트 (H.264/H.265, 회전)") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.runVideoSelfTest() }
                    }
                    .disabled(model.mirroring || model.selfTestRunning)
                }

                Section("정보") {
                    LabeledContent("버전", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                    LabeledContent("기반", value: "UxPlay lib (GPLv3)")
                    Link("소스 코드 (GitHub)", destination: URL(string: "https://github.com/alexjeon5/ios-airplay-receiver")!)
                }
            }
            .navigationTitle("설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { dismiss() }
                }
            }
            .confirmationDialog("페어링 정보를 모두 지울까요?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("모두 잊기", role: .destructive) { model.server.forgetPairedClients() }
            }
        }
    }

    private func portField(_ title: String, _ value: Binding<Int>) -> some View {
        LabeledContent(title) {
            TextField("", value: value, format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 100)
        }
    }
}
