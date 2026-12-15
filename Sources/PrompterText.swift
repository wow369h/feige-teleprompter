import Foundation
import UIKit

/// 提词正文的富文本：Word 稿按文档原样（颜色、加粗、底色），纯文本稿按设置里的颜色
enum PrompterText {

    static func attributed(script: Script,
                           settings: PrompterSettings,
                           fontSize: CGFloat) -> NSAttributedString {
        let light = settings.style.prefersLightText
        let spacing = CGFloat(settings.lineSpace)
        let picked = UIColor(hexString: settings.textColorHex) ?? .white

        if let runs = script.runs, !runs.isEmpty {
            if settings.overrideColor {
                var use = picked
                if light && use.isTooDark { use = .white }
                if !light && use.isTooLight { use = .black }
                return overridden(runs: runs, fontSize: fontSize, lineSpacing: spacing, color: use)
            }
            return RichTextBuilder.build(runs: runs,
                                         fontSize: fontSize,
                                         lineSpacing: spacing,
                                         invertDark: light)
        }

        var use = picked
        if light && use.isTooDark { use = .white }
        if !light && use.isTooLight { use = .black }

        let para = NSMutableParagraphStyle()
        para.lineSpacing = max(0, spacing * 0.4)
        return NSAttributedString(string: script.text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: use,
            .paragraphStyle: para
        ])
    }

    /// 只换字色，字号比例 / 加粗 / 底色照旧
    private static func overridden(runs: [RichRun],
                                   fontSize: CGFloat,
                                   lineSpacing: CGFloat,
                                   color: UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let base = RichTextBuilder.basePointSize(runs)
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
                .foregroundColor: color,
                .paragraphStyle: para
            ]
            if let hex = run.bgHex, let bg = UIColor(hexString: hex) {
                attrs[.backgroundColor] = bg
            }
            result.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        return result
    }
}
