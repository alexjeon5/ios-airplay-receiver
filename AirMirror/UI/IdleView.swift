import SwiftUI

struct IdleView: View {
    @EnvironmentObject var model: ReceiverModel

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(.secondary)
            Text(model.advertisedName)
                .font(.system(size: 44, weight: .semibold))
            statusLine
            if model.state == .running {
                VStack(spacing: 6) {
                    Text("iPhone에서 제어 센터 → 화면 미러링 → \"\(model.advertisedName)\"")
                    Text("두 기기가 같은 Wi-Fi에 있어야 합니다.")
                        .foregroundStyle(.secondary)
                }
                .font(.title3)
                .multilineTextAlignment(.center)
            }
            if let client = model.clientName, model.connections > 0 {
                Label("\(client) 연결됨", systemImage: "iphone")
                    .font(.headline)
                    .foregroundStyle(.green)
            }
            addressLine
        }
        .padding(40)
    }

    @ViewBuilder private var statusLine: some View {
        switch model.state {
        case .running:
            Label("수신 대기 중", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.green)
        case .starting:
            Label("시작하는 중…", systemImage: "hourglass").foregroundStyle(.yellow)
        case .failed:
            VStack(spacing: 6) {
                Label("시작하지 못했습니다", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                Text(model.statusMessage).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        default:
            Label("중지됨", systemImage: "pause.circle").foregroundStyle(.secondary)
        }
    }

    private var addressLine: some View {
        let ips = AMAirPlayServer.localIPv4Addresses()
        return Text(ips.isEmpty ? "Wi-Fi 연결 없음" : ips.map { "\($0):\(model.port)" }.joined(separator: "  "))
            .font(.footnote.monospaced())
            .foregroundStyle(.tertiary)
    }
}

struct AudioOnlyView: View {
    @EnvironmentObject var model: ReceiverModel
    var body: some View {
        VStack(spacing: 24) {
            if let art = model.coverArt {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 420, maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(radius: 20)
            }
            Label("AirPlay 오디오 재생 중", systemImage: "hifispeaker.fill")
                .font(.title2)
            if let client = model.clientName {
                Text(client).foregroundStyle(.secondary)
            }
        }
        .padding(40)
    }
}
