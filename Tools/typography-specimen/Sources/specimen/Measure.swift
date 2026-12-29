import AppKit

/// 量系统字体在中英文混排下的真实表现。不开窗口。
@MainActor
enum Measure {
    static func run() {
        print("macOS", ProcessInfo.processInfo.operatingSystemVersionString)
        lineHeights()
        glyphs()
        autospace()
        kernOnHan()
        lineBreaks()
        fixedLineHeight()
    }

    static func label(_ s: String, _ size: CGFloat, _ attrs: [NSAttributedString.Key: Any] = [:]) -> NSTextField {
        var a = attrs
        a[.font] = a[.font] ?? NSFont.systemFont(ofSize: size)
        return NSTextField(labelWithAttributedString: NSAttributedString(string: s, attributes: a))
    }

    static func lineHeights() {
        print("\n# 单行 NSTextField 高度：纯英文 / 中文 / 混排 / 日文 / 韩文")
        for size: CGFloat in [10, 10.5, 11, 11.5, 12, 12.5, 13, 14, 15, 20, 28] {
            let row = ["Branch", "分支", "合并 main", "ブランチ", "브랜치"].map { f(label($0, size).fittingSize.height) }
            print(size, row.joined(separator: " / "))
        }
        print("# 等宽")
        for size: CGFloat in [11, 12, 12.5, 13] {
            let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            print(size, ["Branch", "分支"].map { f(label($0, size, [.font: font]).fittingSize.height) }.joined(separator: " / "))
        }
    }

    static func ctLine(_ s: String, _ attrs: [NSAttributedString.Key: Any]) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    static func width(_ s: String, _ attrs: [NSAttributedString.Key: Any]) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(ctLine(s, attrs), nil, nil, nil))
    }

    static func glyphs() {
        print("\n# 回退字体与字面大小（13pt）：实际字体、x 高 / 大写高 / 汉字墨迹高")
        for (name, font) in [("SF", NSFont.systemFont(ofSize: 13)),
                             ("SF Mono", NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)),
                             ("SF 500", NSFont.systemFont(ofSize: 13, weight: .medium)),
                             ("SF 600", NSFont.systemFont(ofSize: 13, weight: .semibold))] {
            let run = (CTLineGetGlyphRuns(ctLine("国", [.font: font])) as! [CTRun])[0]
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            let ink = CTLineGetBoundsWithOptions(ctLine("国", [.font: font]), .useGlyphPathBounds)
            print(name, CTFontCopyPostScriptName(used), "size", f(CTFontGetSize(used)), "x", f(font.xHeight),
                  "cap", f(font.capHeight), "国 ink", f(ink.height), "y", f(ink.minY), "advance", f(width("国", [.font: font])),
                  "0 advance", f(width("0", [.font: font])))
        }
    }

    static func autospace() {
        print("\n# 系统会不会自动给中英文之间留缝（13pt）")
        let font = NSFont.systemFont(ofSize: 13)
        let a: [NSAttributedString.Key: Any] = [.font: font]
        let parts = width("导出", a) + width("PNG", a) + width("文件", a)
        print("分开量之和", f(parts), "无空格整行", f(width("导出PNG文件", a)), "手敲空格", f(width("导出 PNG 文件", a)),
              "空格宽", f(width(" ", a)), "= 汉字宽的", f(width(" ", a) / width("国", a)))
        print("NSTextField 无空格", f(label("导出PNG文件", 13).fittingSize.width), "有空格", f(label("导出 PNG 文件", 13).fittingSize.width))
        print("全角标点连排 」。", f(width("」。", a)), "单个", f(width("」", a)), f(width("。", a)))
    }

    static func kernOnHan() {
        print("\n# kern 会不会落到汉字上；系统字体自带字距")
        for size: CGFloat in [11, 13, 20, 28] {
            let font = NSFont.systemFont(ofSize: size)
            print(size, "中文 kern 0 / -0.02em", f(width("分支合并", [.font: font])), f(width("分支合并", [.font: font, .kern: -0.02 * size])),
                  "英文", f(width("Branches", [.font: font])), f(width("Branches", [.font: font, .kern: -0.02 * size])),
                  "英文每 em", f(width("Branches", [.font: font]) / size))
        }
    }

    static func lines(_ s: String, width: CGFloat, size: CGFloat, strategy: NSParagraphStyle.LineBreakStrategy, lang: String? = nil) -> [String] {
        let p = NSMutableParagraphStyle()
        p.lineBreakStrategy = strategy
        var a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .paragraphStyle: p]
        if let lang { a[.languageIdentifier] = lang }
        let storage = NSTextContentStorage()
        storage.attributedString = NSAttributedString(string: s, attributes: a)
        let layout = NSTextLayoutManager()
        storage.addTextLayoutManager(layout)
        let box = NSTextContainer(size: CGSize(width: width, height: 10_000))
        box.lineFragmentPadding = 0
        layout.textContainer = box
        layout.ensureLayout(for: layout.documentRange)
        var out: [String] = []
        layout.enumerateTextLayoutFragments(from: nil) { frag in
            for l in frag.textLineFragments {
                out.append((l.attributedString.string as NSString).substring(with: l.characterRange))
            }
            return true
        }
        return out
    }

    static func lineBreaks() {
        print("\n# 断行策略")
        let samples = ["关闭后台服务以后，正在运行的终端会话会继续保留，直到你手动结束它们。",
                       "已导出 3 个 PNG 文件，共占用 128 GB。",
                       "Changes will sync automatically when you go online again."]
        for s in samples {
            for w: CGFloat in [150, 190, 230] {
                let none = lines(s, width: w, size: 13, strategy: [])
                let push = lines(s, width: w, size: 13, strategy: .pushOut)
                let std = lines(s, width: w, size: 13, strategy: .standard)
                let zh = lines(s, width: w, size: 13, strategy: .standard, lang: "zh-Hans")
                print("w=\(Int(w))\n  []      ", none.joined(separator: " | "), "\n  pushOut ", push == none ? "同上" : push.joined(separator: " | "),
                      "\n  standard", std == none ? "同 []" : std.joined(separator: " | "), "\n  std+zh  ", zh == std ? "同 standard" : zh.joined(separator: " | "))
            }
        }
    }

    static func fixedLineHeight() {
        print("\n# min=max 行高：NSTextField 高度，以及文字在行内的位置（墨迹上下留白，1x）")
        for (size, line): (CGFloat, CGFloat) in [(11, 16), (12, 17), (13, 18), (13, 20), (14, 22)] {
            for s in ["Hxg", "国国"] {
                for centered in [false, true] {
                    let p = NSMutableParagraphStyle()
                    p.minimumLineHeight = line; p.maximumLineHeight = line
                    let font = NSFont.systemFont(ofSize: size)
                    var a: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: p, .foregroundColor: NSColor.black]
                    if centered { a[.baselineOffset] = (line - (font.ascender - font.descender)) / 2 }
                    let str = NSAttributedString(string: s, attributes: a)
                    let r = inkInsets(str, size: CGSize(width: 60, height: line))
                    print(size, line, s, centered ? "居中" : "默认", "高", f(label(s, size, a).fittingSize.height), "上留白", f(r.0), "下留白", f(r.1))
                }
            }
        }
    }

    static func inkInsets(_ s: NSAttributedString, size: CGSize) -> (CGFloat, CGFloat) {
        let k: CGFloat = 4
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * k), pixelsHigh: Int(size.height * k), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        s.draw(with: CGRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin])
        NSGraphicsContext.restoreGraphicsState()
        var top = rep.pixelsHigh, bottom = -1
        for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
            top = min(top, y); bottom = max(bottom, y)
        } }
        return (CGFloat(top) / k, CGFloat(rep.pixelsHigh - 1 - bottom) / k)
    }

    static func f(_ v: CGFloat) -> String { String(format: "%.2f", v) }
}
