import SwiftUI
import UIKit
import QuartzCore

/// 提词主界面里真正滚字的那一层。
///
/// 为什么不用 SwiftUI 的 Text / VStack：二十万字级别的稿子交给 SwiftUI 排版会直接爆掉
/// （进页面就闪退），而且 offset 由定时器写、手势又被 Text 抢走，拖了会弹回原位。
/// 这里换成 UITextView（TextKit 自己排版，几十万字也扛得住、自带可拖动滚动），
/// 自动滚动只是每帧改 contentOffset，用户一按屏幕就让出控制权，松手停在原地不弹回。
struct PrompterScroll: UIViewRepresentable {

    var attributed: NSAttributedString
    var signature: String
    var speed: Double
    var playing: Bool
    var isAI: Bool
    var progress: Double
    var loop: Bool
    var topInset: CGFloat
    var inset: CGFloat
    var resetToken: Int
    var onSingleTap: () -> Void
    var onDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = true
        tv.backgroundColor = .clear
        tv.showsVerticalScrollIndicator = false
        tv.showsHorizontalScrollIndicator = false
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = .zero
        tv.textContainer.widthTracksTextView = true
        tv.contentInsetAdjustmentBehavior = .never
        tv.alwaysBounceVertical = true

        let double = UITapGestureRecognizer(target: context.coordinator,
                                           action: #selector(Coordinator.handleDouble(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: context.coordinator,
                                           action: #selector(Coordinator.handleSingle(_:)))
        single.require(toFail: double)
        tv.addGestureRecognizer(double)
        tv.addGestureRecognizer(single)

        context.coordinator.attach(tv)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(attributed: attributed,
                                  signature: signature,
                                  topInset: topInset,
                                  inset: inset,
                                  resetToken: resetToken)
        context.coordinator.startIfNeeded()
    }

    static func dismantleUIView(_ tv: UITextView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PrompterScroll
        private weak var tv: UITextView?
        private var link: CADisplayLink?
        private var lastStamp: CFTimeInterval = 0
        private var lastTouch: CFTimeInterval = 0
        private var appliedSignature = ""
        private var appliedReset = -1
        private var appliedTopInset: CGFloat = -1

        init(_ parent: PrompterScroll) {
            self.parent = parent
        }

        func attach(_ tv: UITextView) {
            self.tv = tv
            tv.delegate = self
        }

        func startIfNeeded() {
            guard link == nil else { return }
            let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
            l.preferredFramesPerSecond = 24
            l.add(to: .main, forMode: .common)
            link = l
            lastStamp = CACurrentMediaTime()
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        func apply(attributed: NSAttributedString,
                   signature: String,
                   topInset: CGFloat,
                   inset: CGFloat,
                   resetToken: Int) {

            guard let tv else { return }
            let insetChanged = abs(appliedTopInset - topInset) > 0.5
            // 内容也要算进 key：只比设置的话，首次（正文还没建好）那次 apply 之后
            // 正文到了 key 却没变，文字永远不显示——之前整屏全黑就是这个原因
            let contentKey = "\(signature)#\(attributed.length)#\(attributed.string.hashValue)"

            if contentKey != appliedSignature || insetChanged {
                appliedSignature = contentKey
                appliedTopInset = topInset
                let keep = tv.contentOffset.y
                let t0 = CACurrentMediaTime()
                RunLog.mark("开始排版 \(attributed.length) 字，inset=\(Int(inset))")
                tv.textContainerInset = UIEdgeInsets(top: topInset,
                                                     left: inset,
                                                     bottom: 0,
                                                     right: inset)
                tv.attributedText = attributed
                tv.layoutIfNeeded()
                RunLog.mark("排版完成 contentSize=\(Int(tv.contentSize.height)) 屏高=\(Int(tv.bounds.height)) 耗时\(Int((CACurrentMediaTime() - t0) * 1000))ms")
                // 换字号/换色以后位置尽量留住，别跳回开头
                let maxY = max(0, tv.contentSize.height - tv.bounds.height + tv.contentInset.bottom)
                tv.contentOffset = CGPoint(x: 0, y: min(max(0, keep), maxY))
            }

            if resetToken != appliedReset {
                appliedReset = resetToken
                tv.setContentOffset(.zero, animated: false)
            }
        }

        @objc func handleSingle(_ g: UITapGestureRecognizer) {
            parent.onSingleTap()
        }

        @objc func handleDouble(_ g: UITapGestureRecognizer) {
            parent.onDoubleTap()
        }

        // 手指一碰就记下来，松手后 1.2 秒再恢复自动滚动
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            lastTouch = CACurrentMediaTime()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView.isTracking || scrollView.isDragging { lastTouch = CACurrentMediaTime() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            lastTouch = CACurrentMediaTime()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            lastTouch = CACurrentMediaTime()
        }

        @objc private func frame(_ l: CADisplayLink) {
            guard let tv else { return }
            let now = CACurrentMediaTime()
            let dt = now - lastStamp
            lastStamp = now
            guard dt > 0, dt < 0.5 else { return }

            let maxY = max(0, tv.contentSize.height - tv.bounds.height + tv.textContainerInset.bottom)
            guard maxY > 1 else { return }

            // 手在屏幕上，或者刚放手：这块时间归用户，程序不动
            if tv.isTracking || tv.isDragging || tv.isDecelerating { return }
            if now - lastTouch < 1.2 { return }

            var y = tv.contentOffset.y

            if parent.isAI {
                let aim = CGFloat(parent.progress) * tv.contentSize.height
                          - tv.bounds.height * 0.30
                let target = min(max(0, aim), maxY)
                let diff = target - y
                // 限速：一秒最多走 1.2 屏。识别偶尔跳一个错位置时，不至于整屏文字瞬间跑空
                let maxStep = max(40, tv.bounds.height * 1.2 * CGFloat(dt))
                if abs(diff) > 0.8 {
                    let step = min(abs(diff), maxStep)
                    y = min(maxY, max(0, y + (diff > 0 ? step : -step)))
                    tv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                }
                return
            }

            guard parent.playing else { return }
            y += CGFloat(parent.speed) * CGFloat(dt)
            if y >= maxY {
                if parent.loop {
                    y = 0
                } else {
                    y = maxY
                }
            }
            tv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        }
    }
}
