import SwiftUI

struct PinOverlay: View {
    let pin: String
    let clientName: String?

    var body: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("iPhone에 아래 코드를 입력하세요")
                    .font(.title2)
                if let clientName { Text(clientName).foregroundStyle(.secondary) }
                Text(pin)
                    .font(.system(size: 96, weight: .bold, design: .monospaced))
                    .kerning(12)
            }
            .padding(48)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
    }
}
