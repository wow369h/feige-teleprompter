import Foundation
import Compression
import UIKit

// MARK: - 导入结果

struct ImportedScript {
    var runs: [RichRun]?
    var plain: String
}

enum RichImportError: LocalizedError {
    case notDocx
    case oldDoc
    case noDocument
    case empty

    var errorDescription: String? {
        switch self {
        case .notDocx:     return "这个文件不是 .docx，读不出来"
        case .oldDoc:      return "这是老版 .doc 格式，在 Word 里另存为 .docx 再导入"
        case .noDocument:  return "docx 里没找到正文"
        case .empty:       return "文档里没读到文字"
        }
    }
}

// MARK: - 导入入口

enum RichImporter {

    static func importFrom(url: URL) -> Result<ImportedScript, RichImportError> {
        let ext = url.pathExtension.lowercased()

        switch ext {
        case "doc":
            return .failure(.oldDoc)
        case "docx":
            guard let data = try? Data(contentsOf: url) else { return .failure(.notDocx) }
            return importDocx(data: data)
        default:
            return .failure(.notDocx)
        }
    }

    static func importDocx(data: Data) -> Result<ImportedScript, RichImportError> {
        guard let zip = try? MiniZip(data) else { return .failure(.notDocx) }
        guard let entry = zip.entry(named: "word/document.xml") ?? zip.entry(suffix: "document.xml"),
              let xml = zip.data(for: entry) else {
            return .failure(.noDocument)
        }

        let runs = DocxDocumentParser().parse(xml)
        let plain = RichTextBuilder.plainText(runs)
        if plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(.empty)
        }
        return .success(ImportedScript(runs: runs, plain: plain))
    }
}

// MARK: - 极简 ZIP 读取

struct MiniZip {

    struct Entry {
        var name: String
        var method: UInt16
        var compSize: Int
        var uncompSize: Int
        var localOffset: Int
    }

    private let bytes: [UInt8]
    private var entries: [Entry] = []

    init(_ data: Data) throws {
        self.bytes = [UInt8](data)
        try parseDirectory()
    }

    func entry(named name: String) -> Entry? {
        entries.first { $0.name == name }
    }

    func entry(suffix: String) -> Entry? {
        entries.first { $0.name.hasSuffix(suffix) }
    }

    private mutating func parseDirectory() throws {
        let n = bytes.count
        guard n > 22 else { throw RichImportError.notDocx }

        var eocd = -1
        var i = n - 22
        let lower = max(0, n - 66000)
        while i >= lower {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw RichImportError.notDocx }

        let total = readU16(eocd + 10)
        let cdSize = readU32(eocd + 12)
        let cdOffset = readU32(eocd + 16)
        guard cdOffset + cdSize <= n else { throw RichImportError.notDocx }

        var p = cdOffset
        var guardCount = 0
        while guardCount < total && p + 46 <= n && readU32(p) == 0x02014B50 {
            let method = UInt16(readU16(p + 10))
            let compSize = readU32(p + 20)
            let uncompSize = readU32(p + 24)
            let nameLen = readU16(p + 28)
            let extraLen = readU16(p + 30)
            let commentLen = readU16(p + 32)
            let localOffset = readU32(p + 42)
            let nameStart = p + 46
            guard nameStart + nameLen <= n else { break }
            let name = String(decoding: bytes[nameStart..<nameStart + nameLen], as: UTF8.self)
            entries.append(Entry(name: name, method: method,
                                 compSize: compSize, uncompSize: uncompSize,
                                 localOffset: localOffset))
            p = nameStart + nameLen + extraLen + commentLen
            guardCount += 1
        }

        if entries.isEmpty { throw RichImportError.notDocx }
    }

    func data(for entry: Entry) -> Data? {
        let lo = entry.localOffset
        guard lo + 30 <= bytes.count, readU32(lo) == 0x04034B50 else { return nil }
        let nameLen = readU16(lo + 26)
        let extraLen = readU16(lo + 28)
        let start = lo + 30 + nameLen + extraLen
        guard start + entry.compSize <= bytes.count, entry.compSize > 0 else { return nil }

        let raw = Array(bytes[start..<start + entry.compSize])
        switch entry.method {
        case 0:  return Data(raw)
        case 8:  return Inflate.raw(raw, expected: entry.uncompSize)
        default: return nil
        }
    }

    private func readU16(_ o: Int) -> Int {
        Int(bytes[o]) | (Int(bytes[o + 1]) << 8)
    }

    private func readU32(_ o: Int) -> Int {
        Int(bytes[o]) | (Int(bytes[o + 1]) << 8) | (Int(bytes[o + 2]) << 16) | (Int(bytes[o + 3]) << 24)
    }
}

enum Inflate {

    /// ZIP 里 method 8 存的是裸 deflate，没有 zlib 头；
    /// 苹果的 COMPRESSION_ZLIB 是按 zlib 格式解的，所以要么原样能过，要么把 zlib 头补回去。
    static func raw(_ src: [UInt8], expected: Int) -> Data? {
        if src.isEmpty { return Data() }
        let cap = max(expected, 8192)

        if let d = inflate(src, cap: cap) { return d }

        let headers: [[UInt8]] = [[0x78, 0x9C], [0x78, 0x01], [0x78, 0xDA], [0x78, 0x5E]]
        for header in headers {
            if let d = inflate(header + src, cap: cap) { return d }
        }

        // 少数写入器本身带头
        if src.count > 2 {
            if let d = inflate(Array(src[0...]), cap: cap) { return d }
        }
        return nil
    }

    private static func inflate(_ src: [UInt8], cap initialCap: Int) -> Data? {
        var cap = max(initialCap, src.count * 6)
        for _ in 0..<8 {
            var dst = [UInt8](repeating: 0, count: cap)
            let written: Int = dst.withUnsafeMutableBufferPointer { d -> Int in
                guard let dBase = d.baseAddress else { return 0 }
                return src.withUnsafeBufferPointer { s -> Int in
                    guard let sBase = s.baseAddress else { return 0 }
                    return compression_decode_buffer(dBase, cap, sBase, src.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 {
                return Data(dst[0..<written])
            }
            if cap > 400_000_000 { break }
            cap *= 4
        }
        return nil
    }
}

// MARK: - word/document.xml 解析

final class DocxDocumentParser: NSObject, XMLParserDelegate {

    private(set) var runs: [RichRun] = []

    // Word 的正文 XML 里，元素是带前缀的 w:p / w:r，但不同系统版本或解析设置下
    // 回调里可能拿到带前缀名，也可能只拿到本地名，这里统一成不带前缀再判断，
    // 避免"文档读到了却一个字都没解析出来"。
    private func local(_ name: String) -> String {
        if let i = name.lastIndex(of: ":") { return String(name[name.index(after: i)...]) }
        return name
    }

    private func val(_ attrs: [String: String], _ key: String) -> String? {
        if let v = attrs[key] { return v }
        for (k, v) in attrs where k.hasSuffix(":" + key) { return v }
        return nil
    }

    private var buffer = ""
    private var bold = false
    private var italic = false
    private var colorHex: String?
    private var bgHex: String?
    private var sizePt: Double?
    private var paragraphBg: String?
    private var inRun = false
    private var inRunProps = false
    private var inParagraphProps = false
    private var inText = false

    func parse(_ data: Data) -> [RichRun] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.parse()
        flushRun()
        if runs.isEmpty {
            // 兜底：XMLParser 万一没吐出东西（结构怪异 / 带奇怪实体），
            // 直接按标签把文字抓出来，宁可丢格式也不能一个字都读不到。
            runs = DocxDocumentParser.fallbackText(data)
        }
        return runs
    }

    /// 最粗暴的兜底：抓 <w:t> 之间的字，遇到段落结束换行
    static func fallbackText(_ data: Data) -> [RichRun] {
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            return []
        }
        var out: [RichRun] = []
        var current = ""
        let pattern = "<w:t(?:\\s[^>]*)?>([\\s\\S]*?)</w:t>|</w:p>"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = raw as NSString
        re.enumerateMatches(in: raw, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let m = match else { return }
            if m.range(at: 1).location != NSNotFound {
                current += decodeEntities(ns.substring(with: m.range(at: 1)))
            } else if !current.isEmpty {
                out.append(RichRun(text: current + "\n"))
                current = ""
            }
        }
        if !current.isEmpty { out.append(RichRun(text: current)) }
        return out
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
         .replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&apos;", with: "'")
         .replacingOccurrences(of: "&amp;", with: "&")
    }

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attrs: [String: String] = [:]) {

        switch local(elementName) {
        case "p":
            flushRun()
            paragraphBg = nil
        case "pPr":
            inParagraphProps = true
        case "rPr":
            inRunProps = true
        case "r":
            flushRun()
            inRun = true
            bold = false
            italic = false
            colorHex = nil
            bgHex = nil
            sizePt = nil
        case "t":
            inText = true
        case "tab":
            if inRun { buffer += "\t" }
        case "br":
            if inRun { buffer += "\n" }
        case "b":
            if inRunProps { bold = isOn(attrs) }
        case "i":
            if inRunProps { italic = isOn(attrs) }
        case "color":
            if inRunProps, let v = val(attrs, "val"), v.lowercased() != "auto" {
                colorHex = v.uppercased()
            }
        case "sz":
            if inRunProps, let v = val(attrs, "val"), let n = Double(v), n > 0 {
                sizePt = n / 2.0
            }
        case "shd":
            if let fill = val(attrs, "fill")?.uppercased(), fill != "AUTO", fill.count == 6 {
                if inRunProps { bgHex = fill }
                else if inParagraphProps { paragraphBg = fill }
            }
        case "highlight":
            if inRunProps, let v = val(attrs, "val")?.lowercased(), let hex = DocxDocumentParser.highlight[v] {
                bgHex = hex
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {

        switch local(elementName) {
        case "t":
            inText = false
        case "r":
            flushRun()
            inRun = false
            inRunProps = false
        case "rPr":
            inRunProps = false
        case "pPr":
            inParagraphProps = false
        case "p":
            flushRun()
            runs.append(RichRun(text: "\n", bgHex: paragraphBg))
            paragraphBg = nil
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { buffer += string }
    }

    private func flushRun() {
        guard !buffer.isEmpty else { return }
        runs.append(RichRun(text: buffer,
                            colorHex: colorHex,
                            bgHex: bgHex ?? paragraphBg,
                            bold: bold,
                            italic: italic,
                            sizePt: sizePt))
        buffer = ""
    }

    private func isOn(_ attrs: [String: String]) -> Bool {
        guard let v = val(attrs, "val")?.lowercased() else { return true }
        return !(v == "0" || v == "false" || v == "off")
    }

    static let highlight: [String: String] = [
        "yellow": "FFFF00", "green": "00FF00", "cyan": "00FFFF",
        "magenta": "FF00FF", "blue": "0000FF", "red": "FF0000",
        "darkblue": "000080", "darkcyan": "008080", "darkgreen": "008000",
        "darkmagenta": "800080", "darkred": "800000", "darkyellow": "808000",
        "darkgray": "808080", "lightgray": "C0C0C0", "black": "000000",
        "white": "FFFFFF"
    ]
}
