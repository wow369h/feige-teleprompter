import Foundation
import SwiftUI
import UIKit

/// 提词模式：和开拍一样两档
enum ScrollMode: String, CaseIterable, Identifiable {
    case ai
    case uniform
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ai: return "AI语速"
        case .uniform: return "匀速"
        }
    }
    var hint: String {
        switch self {
        case .ai: return "台词将根据你的语速滚动"
        case .uniform: return "按固定速度匀速滚动"
        }
    }
}

/// 识别语言：和开拍一样普通话 / 英语
enum SpeechLanguage: String, CaseIterable, Identifiable {
    case chinese
    case english
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chinese: return "普通话"
        case .english: return "英语"
        }
    }
    var locale: String {
        switch self {
        case .chinese: return "zh-CN"
        case .english: return "en-US"
        }
    }
}

/// 提词底色
enum BackdropStyle: String, CaseIterable, Identifiable {
    case black
    case white
    case green
    var id: String { rawValue }
    var title: String {
        switch self {
        case .black: return "黑"
        case .white: return "白"
        case .green: return "绿幕"
        }
    }
    /// 绿幕是标准抠像色，后期能直接抠掉
    var color: UIColor {
        switch self {
        case .black: return UIColor(white: 0, alpha: 1)
        case .white: return UIColor(white: 1, alpha: 1)
        case .green: return UIColor(red: 0.0, green: 0.70, blue: 0.24, alpha: 1)
        }
    }
    /// 深色底要把黑字反成白字
    var prefersLightText: Bool { self == .black }
}

struct PaletteColor: Identifiable, Equatable {
    let id: String
    let title: String
    var uiColor: UIColor { UIColor(hexString: id) ?? .white }
}

enum PrompterPalette {
    /// 和开拍一样九个色块
    static let colors: [PaletteColor] = [
        PaletteColor(id: "FFFFFF", title: "白"),
        PaletteColor(id: "FFB86B", title: "橙"),
        PaletteColor(id: "F7F05C", title: "黄"),
        PaletteColor(id: "B4F08A", title: "浅绿"),
        PaletteColor(id: "7DE87F", title: "绿"),
        PaletteColor(id: "6FE8DF", title: "青"),
        PaletteColor(id: "6FA8F2", title: "蓝"),
        PaletteColor(id: "F58AE8", title: "粉"),
        PaletteColor(id: "F5787C", title: "红")
    ]
}

/// 悬浮窗要浮在哪个 App 上（和开拍一样是个选择条，用来提醒自己切过去）
enum FloatingTarget {
    static let all: [String] = ["不限", "抖音", "快手", "视频号", "小红书", "剪映"]
}

/// 提词设置：全部落 UserDefaults，主界面和悬浮窗读同一份
final class PrompterSettings: ObservableObject {

    static let shared = PrompterSettings()

    private enum K {
        static let fontSize = "tp.fontSize"
        static let speed = "tp.speed"
        static let lineSpace = "tp.lineSpace"
        static let margin = "tp.margin"
        static let textColor = "tp.textColor"
        static let overrideColor = "tp.overrideColor"
        static let mirror = "tp.mirror"
        static let loop = "tp.loop"
        static let rotation = "tp.rotation"
        static let style = "tp.backdropStyle"
        static let opacity = "tp.backdropOpacity"
        static let mode = "tp.scrollMode"
        static let language = "tp.language"
        static let targetApp = "tp.targetApp"
    }

    private let store = UserDefaults.standard

    @Published var fontSize: Double = 46 {
        didSet { store.set(fontSize, forKey: K.fontSize) }
    }
    @Published var speed: Double = 26 {
        didSet { store.set(speed, forKey: K.speed) }
    }
    @Published var lineSpace: Double = 18 {
        didSet { store.set(lineSpace, forKey: K.lineSpace) }
    }
    @Published var margin: Double = 22 {
        didSet { store.set(margin, forKey: K.margin) }
    }
    /// 九色块里选的那个
    @Published var textColorHex: String = "FFFFFF" {
        didSet { store.set(textColorHex, forKey: K.textColor) }
    }
    /// Word 稿默认按文档原色走；打开这个是强行统一成上面选的颜色
    @Published var overrideColor: Bool = false {
        didSet { store.set(overrideColor, forKey: K.overrideColor) }
    }
    @Published var mirror: Bool = false {
        didSet { store.set(mirror, forKey: K.mirror) }
    }
    @Published var loop: Bool = false {
        didSet { store.set(loop, forKey: K.loop) }
    }
    /// 0 / 90 / 180 / 270
    @Published var rotation: Int = 0 {
        didSet { store.set(rotation, forKey: K.rotation) }
    }
    @Published var styleRaw: String = BackdropStyle.black.rawValue {
        didSet { store.set(styleRaw, forKey: K.style) }
    }
    /// 背景不透明度 0…100，0 就是全透明
    @Published var bgOpacity: Double = 100 {
        didSet { store.set(bgOpacity, forKey: K.opacity) }
    }
    @Published var modeRaw: String = ScrollMode.ai.rawValue {
        didSet { store.set(modeRaw, forKey: K.mode) }
    }
    @Published var languageRaw: String = SpeechLanguage.chinese.rawValue {
        didSet { store.set(languageRaw, forKey: K.language) }
    }
    @Published var targetApp: String = "不限" {
        didSet { store.set(targetApp, forKey: K.targetApp) }
    }

    init() {
        let d = UserDefaults.standard
        if let v = d.object(forKey: K.fontSize) as? Double { fontSize = v }
        if let v = d.object(forKey: K.speed) as? Double { speed = v }
        if let v = d.object(forKey: K.lineSpace) as? Double { lineSpace = v }
        if let v = d.object(forKey: K.margin) as? Double { margin = v }
        if let v = d.string(forKey: K.textColor) { textColorHex = v }
        overrideColor = d.bool(forKey: K.overrideColor)
        mirror = d.bool(forKey: K.mirror)
        loop = d.bool(forKey: K.loop)
        rotation = d.integer(forKey: K.rotation)
        if let v = d.string(forKey: K.style) { styleRaw = v }
        if let v = d.object(forKey: K.opacity) as? Double { bgOpacity = v }
        if let v = d.string(forKey: K.mode) { modeRaw = v }
        if let v = d.string(forKey: K.language) { languageRaw = v }
        if let v = d.string(forKey: K.targetApp) { targetApp = v }
    }

    var style: BackdropStyle {
        BackdropStyle(rawValue: styleRaw) ?? .black
    }
    var mode: ScrollMode {
        ScrollMode(rawValue: modeRaw) ?? .ai
    }
    var language: SpeechLanguage {
        SpeechLanguage(rawValue: languageRaw) ?? .chinese
    }
    var isTransparent: Bool { bgOpacity <= 1 }
}
