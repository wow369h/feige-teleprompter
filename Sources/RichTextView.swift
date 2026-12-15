import SwiftUI
import UIKit

/// 用 UITextView 渲染富文本（保留颜色 / 加粗 / 底色），高度自适应、不滚动
struct RichTextRender: UIViewRepresentable {

    let attributed: NSAttributedString

    final class Coordinator {
        var lastIdentity: ObjectIdentifier?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        let id = ObjectIdentifier(attributed)
        if context.coordinator.lastIdentity != id {
            uiView.attributedText = attributed
            context.coordinator.lastIdentity = id
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width
        guard width > 1 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }
}
