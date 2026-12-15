import SwiftUI
import AVKit

/// 画中画的显示层必须挂在界面层级里，这里给一个 2×2 的宿主视图（几乎看不见）
struct PiPHostView: UIViewRepresentable {

    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        view.backgroundColor = .black
        view.clipsToBounds = true
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        layer.frame = uiView.bounds
    }
}
