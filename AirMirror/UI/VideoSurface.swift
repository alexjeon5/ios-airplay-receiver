import SwiftUI

/// Hosts AMVideoRenderer's AVSampleBufferDisplayLayer view.
struct VideoSurface: UIViewRepresentable {
    let renderer: AMVideoRenderer
    func makeUIView(context: Context) -> UIView { renderer.view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
