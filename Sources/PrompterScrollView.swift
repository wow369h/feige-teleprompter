import SwiftUI
import UIKit
import QuartzCore

/// 提词主界面里真正滚字的那一层。
///
/// 为什么不再用一个 UITextView 装全文：二十万字一次性排版，主线程几百毫秒到几秒起不来，
/// 之后每帧滚动还要重排整段文本，表现就是「点不动、卡死、滑了又弹回去」。
/// 这里改成 UITableView 分段：正文先切成小段，表格只排可见的那几屏，
/// 滚动交给系统自己的 scrollView（惯性、拖动、触摸全部原生），
/// 程序只在用户没碰屏幕的时候改 contentOffset。
struct PrompterScroll: UIViewRepresentable {

    var paragraphs: [NSAttributedString]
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
    /// 用户手动拖走以后把新位置告诉外面，跟读从这儿继续，别再拉回原处
    var onUserSeek: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITableView {
        let table = UITableView(frame: .zero, style: .plain)
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.showsVerticalScrollIndicator = false
        table.contentInsetAdjustmentBehavior = .never
        table.allowsSelection = false
        table.estimatedRowHeight = 60
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.register(ParaCell.self, forCellReuseIdentifier: "para")

        let double = UITapGestureRecognizer(target: context.coordinator,
                                            action: #selector(Coordinator.handleDouble(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: context.coordinator,
                                            action: #selector(Coordinator.handleSingle(_:)))
        single.require(toFail: double)
        table.addGestureRecognizer(double)
        table.addGestureRecognizer(single)

        context.coordinator.attach(table)
        return table
    }

    func updateUIView(_ table: UITableView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync(paragraphs: paragraphs,
                                 signature: signature,
                                 topInset: topInset,
                                 inset: inset,
                                 resetToken: resetToken)
        context.coordinator.startIfNeeded()
    }

    static func dismantleUIView(_ table: UITableView, coordinator: Coordinator) {
        coordinator.stop()
    }

    /// 把整篇富文本切成小段：优先按换行，超长的段再按标点断，保留每段的字色/加粗/底色
    static func splitParagraphs(_ attr: NSAttributedString, maxLen: Int = 220) -> [NSAttributedString] {
        let text = attr.string as NSString
        let total = text.length
        guard total > 0 else { return [] }

        let puncts: Set<unichar> = [0x3002, 0xFF0C, 0xFF1B, 0xFF01, 0xFF1F,
                                    0x002E, 0x002C, 0x003B, 0x0021, 0x003F, 0x000A]
        var out: [NSAttributedString] = []
        var start = 0

        while start < total && out.count < 30000 {
            var end = start
            var lineBreak = -1
            while end < total && (end - start) < maxLen {
                if text.character(at: end) == 0x000A {
                    lineBreak = end
                    break
                }
                end += 1
            }

            if lineBreak >= 0 {
                if lineBreak > start {
                    out.append(attr.attributedSubstring(from: NSRange(location: start, length: lineBreak - start)))
                }
                start = lineBreak + 1
            } else if end >= total {
                out.append(attr.attributedSubstring(from: NSRange(location: start, length: total - start)))
                start = total
            } else {
                var cut = end
                var k = end - 1
                while k > start + maxLen / 3 {
                    if puncts.contains(text.character(at: k)) {
                        cut = k + 1
                        break
                    }
                    k -= 1
                }
                out.append(attr.attributedSubstring(from: NSRange(location: start, length: cut - start)))
                start = cut
            }
        }
        return out
    }

    // MARK: - 表格单元

    final class ParaCell: UITableViewCell {
        let label = UILabel()
        var insetLeft: CGFloat = 0
        var insetRight: CGFloat = 0
        var verticalPad: CGFloat = 6

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear
            contentView.backgroundColor = .clear
            selectionStyle = .none
            label.numberOfLines = 0
            label.backgroundColor = .clear
            contentView.addSubview(label)
        }

        required init?(coder: NSCoder) { fatalError("不支持 storyboard") }

        override func layoutSubviews() {
            super.layoutSubviews()
            let width = max(20, contentView.bounds.width - (insetLeft + insetRight))
            label.frame = CGRect(x: insetLeft, y: verticalPad,
                                 width: width,
                                 height: max(10, contentView.bounds.height - verticalPad * 2))
        }
    }

    // MARK: - 驱动

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var parent: PrompterScroll
        private weak var table: UITableView?
        private var link: CADisplayLink?
        private var lastStamp: CFTimeInterval = 0
        private var lastTouch: CFTimeInterval = 0
        private var appliedSignature = ""
        private var appliedReset = -1
        private var appliedInset: CGFloat = -1
        private var appliedTop: CGFloat = -1
        private var heights: [CGFloat] = []
        private var totalHeight: CGFloat = 0
        private var measuredWidth: CGFloat = 0

        init(_ parent: PrompterScroll) {
            self.parent = parent
        }

        func attach(_ table: UITableView) {
            self.table = table
        }

        func startIfNeeded() {
            guard link == nil else { return }
            let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
            l.preferredFramesPerSecond = 30
            l.add(to: .main, forMode: .common)
            link = l
            lastStamp = CACurrentMediaTime()
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        // MARK: 同步内容

        func sync(paragraphs: [NSAttributedString],
                  signature: String,
                  topInset: CGFloat,
                  inset: CGFloat,
                  resetToken: Int) {

            guard let table else { return }
            // 内容指纹也算进去：只比设置的话，正文后到也不会刷新（上一版整屏全黑就是这个）
            let key = "\(signature)#\(paragraphs.count)#\(paragraphs.first?.length ?? 0)#\(paragraphs.last?.length ?? 0)"

            if key != appliedSignature {
                appliedSignature = key
                heights = []
                measuredWidth = 0
                RunLog.mark("分段排版 \(paragraphs.count) 段")
                table.reloadData()
                measureIfNeeded()
                let maxY = max(0, totalHeight - table.bounds.height + table.contentInset.top + table.contentInset.bottom)
                table.contentOffset = CGPoint(x: 0, y: min(table.contentOffset.y, maxY))
            }

            if abs(appliedTop - topInset) > 0.5 || abs(appliedInset - inset) > 0.5 {
                appliedTop = topInset
                appliedInset = inset
                table.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: topInset, right: 0)
                heights = []
                measuredWidth = 0
                measureIfNeeded()
                table.reloadData()
            }

            if resetToken != appliedReset {
                appliedReset = resetToken
                table.setContentOffset(CGPoint(x: 0, y: -topInset), animated: false)
            }
        }

        /// 量一遍每段高度（只在内容/宽度变化时做，段落都很短，很快）
        private func measureIfNeeded() {
            guard let table else { return }
            let width = table.bounds.width
            guard width > 10 else { return }
            if abs(width - measuredWidth) < 0.5 && heights.count == parent.paragraphs.count { return }

            let t0 = CACurrentMediaTime()
            let textW = max(20, width - parent.inset * 2)
            var sum: CGFloat = 0
            var result: [CGFloat] = []
            result.reserveCapacity(parent.paragraphs.count)
            for para in parent.paragraphs {
                let box = para.boundingRect(with: CGSize(width: textW, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading],
                                            context: nil)
                let h = ceil(box.height) + 12
                result.append(h)
                sum += h
            }
            heights = result
            totalHeight = sum
            measuredWidth = width
            RunLog.log("分段高度 \(result.count) 段，总高 \(Int(sum))，耗时 \(Int((CACurrentMediaTime() - t0) * 1000))ms")
        }

        // MARK: 数据源

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            parent.paragraphs.count
        }

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            if heights.count != parent.paragraphs.count {
                measureIfNeeded()
            }
            if indexPath.row < heights.count { return heights[indexPath.row] }
            return 60
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "para", for: indexPath) as? ParaCell ?? ParaCell()
            cell.insetLeft = parent.inset
            cell.insetRight = parent.inset
            if indexPath.row < parent.paragraphs.count {
                cell.label.attributedText = parent.paragraphs[indexPath.row]
            }
            cell.setNeedsLayout()
            return cell
        }

        // MARK: 手势

        @objc func handleSingle(_ g: UITapGestureRecognizer) {
            parent.onSingleTap()
        }

        @objc func handleDouble(_ g: UITapGestureRecognizer) {
            parent.onDoubleTap()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            lastTouch = CACurrentMediaTime()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView.isTracking || scrollView.isDragging {
                lastTouch = CACurrentMediaTime()
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            lastTouch = CACurrentMediaTime()
            if !decelerate { reportSeek(scrollView) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            lastTouch = CACurrentMediaTime()
            reportSeek(scrollView)
        }

        /// 用户拖到哪，就把跟读基准挪到哪：不然松手一会儿又被拉回原来的位置
        private func reportSeek(_ scrollView: UIScrollView) {
            guard totalHeight > 1 else { return }
            let y = scrollView.contentOffset.y + scrollView.contentInset.top
            let p = min(1, max(0, y / totalHeight))
            parent.onUserSeek(Double(p))
        }

        // MARK: 自动滚动

        @objc private func frame(_ l: CADisplayLink) {
            guard let table else { return }
            let now = CACurrentMediaTime()
            let dt = now - lastStamp
            lastStamp = now
            guard dt > 0, dt < 0.5 else { return }

            let top = table.contentInset.top
            let maxY = max(0, totalHeight - table.bounds.height + top)
            guard maxY > 1 else { return }

            // 手在屏幕上、或者刚松手：这段时间完全归用户
            if table.isTracking || table.isDragging || table.isDecelerating { return }
            if now - lastTouch < 2.5 { return }

            var y = table.contentOffset.y

            if parent.isAI {
                let aim = CGFloat(parent.progress) * totalHeight
                          - table.bounds.height * 0.30
                          - top
                let target = min(max(-top, aim), maxY)
                let diff = target - y
                let maxStep = max(40, table.bounds.height * 1.2 * CGFloat(dt))
                if abs(diff) > 0.8 {
                    let step = min(abs(diff), maxStep)
                    y += diff > 0 ? step : -step
                    table.contentOffset = CGPoint(x: 0, y: y)
                }
                return
            }

            guard parent.playing else { return }
            y += CGFloat(parent.speed) * CGFloat(dt)
            if y >= maxY {
                y = parent.loop ? -top : maxY
            }
            table.contentOffset = CGPoint(x: 0, y: y)
        }
    }
}
