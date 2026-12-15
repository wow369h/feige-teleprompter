import Foundation
import UIKit

/// Word 文档里一段"同样式"的文字
struct RichRun: Codable, Equatable {
    var text: String
    var colorHex: String?      // 文字颜色，如 "FF0000"
    var bgHex: String?         // 背景底纹颜色
    var bold: Bool = false
    var italic: Bool = false
    var sizePt: Double?        // Word 里的字号（磅）
}

enum RichTextBuilder {

    /// 文档正文基准字号：取字数最多的那个字号
    static func basePointSize(_ runs: [RichRun]) -> CGFloat {
        var weight: [Int: Int] = [:]
        for r in runs {
            guard let s = r.sizePt, s > 0 else { continue }
            weight[Int(s.rounded()), default: 0] += max(1, r.text.count)
        }
        if let best = weight.max(by: { $0.value < $1.value })?.key {
            return CGFloat(min(48, max(6, best)))
        }
        return 12
    }

    static func plainText(_ runs: [RichRun]) -> String {
        runs.map { $0.text }.joined()
    }

    /// 按当前提词设置生成富文本
    static func build(runs: [RichRun],
                      fontSize: CGFloat,
                      lineSpacing: CGFloat,
                      invertDark: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let base = basePointSize(runs)

        let para = NSMutableParagraphStyle()
        para.lineSpacing = max(0, lineSpacing * 0.4)

        for run in runs where !run.text.isEmpty {
            var scale: CGFloat = 1
            if let s = run.sizePt, s > 0 {
                scale = min(2.2, max(0.55, CGFloat(s) / base))
            }
            let size = max(8, (fontSize * scale).rounded())
            let font = UIFont.systemFont(ofSize: size, weight: run.bold ? .bold : .regular)

            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .paragraphStyle: para
            ]

            if let hex = run.colorHex, let color = UIColor(hexString: hex) {
                if invertDark && color.isTooDark {
                    attrs[.foregroundColor] = UIColor.white          // 黑底：黑字反白
                } else if !invertDark && color.isTooLight {
                    attrs[.foregroundColor] = UIColor.black          // 白底/绿幕：近白字压黑
                } else {
                    attrs[.foregroundColor] = color
                }
            } else {
                attrs[.foregroundColor] = invertDark ? UIColor.white : UIColor.black
            }

            if let hex = run.bgHex, let bg = UIColor(hexString: hex) {
                attrs[.backgroundColor] = bg
            }

            result.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        return result
    }
}

extension UIColor {

    convenience init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 {   // F00 -> FF0000
            s = s.map { "\($0)\($0)" }.joined()
        }
        guard s.count == 6, s.allSatisfy({ $0.isHexDigit }) else { return nil }
        let v = UInt32(s, radix: 16) ?? 0
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }

    /// 亮度太低（黑底提词器上会看不见）
    var isTooDark: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return false }
        return (0.299 * r + 0.587 * g + 0.114 * b) < 0.32
    }

    /// 亮度太高（白底/绿幕上会看不清）
    var isTooLight: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return false }
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.86
    }
}
