import SwiftUI

/// In-app log (the test iPad runs a newer iPadOS than this Xcode can debug).
struct LogView: View {
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [String] = []
    @State private var generation: UInt = .max
    @State private var follow = true
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack {
                content.toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                }
            }
        }
    }

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(color(for: line))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .padding(8)
            }
            .onChange(of: lines.count) { _, count in
                if follow, count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
            .onAppear { refresh(); if !lines.isEmpty { proxy.scrollTo(lines.count - 1, anchor: .bottom) } }
        }
        .onReceive(timer) { _ in refresh() }
        .navigationTitle("로그")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $follow) { Image(systemName: "arrow.down.to.line") }
                ShareLink(item: AMLog.shared.exportText()) { Image(systemName: "square.and.arrow.up") }
                Button { AMLog.shared.clear(); refresh() } label: { Image(systemName: "trash") }
            }
        }
    }

    private func refresh() {
        let g = AMLog.shared.generation
        guard g != generation else { return }
        generation = g
        lines = AMLog.shared.snapshot()
    }

    private func color(for line: String) -> Color {
        if line.contains(" E ") { return .red }
        if line.contains(" W ") { return .orange }
        if line.contains(" D ") { return .gray }
        return .primary
    }
}
