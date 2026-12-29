import AppKit
import SwiftUI
import UDesignKit

@MainActor
func render<V: View>(_ name: String, width: CGFloat, dark: Bool = false, _ view: V) {
    let content = view
        .padding(28)
        .frame(width: width, alignment: .topLeading)
        .background(UD.bg)
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.locale, Locale(identifier: "zh-Hans"))
    NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    guard let image = renderer.cgImage else { fatalError("没画出来：\(name)") }
    let rep = NSBitmapImageRep(cgImage: image)
    let url = URL(filePath: "Tools/typography-specimen/out/\(name).png")
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
    print(name, image.width / 2, "x", image.height / 2)
}

/// 不开窗口：全部离屏渲染。
@MainActor
func run() {
    if CommandLine.arguments.contains("measure") { return Measure.run() }
    render("settings-before", width: 500, SettingsBefore())
    render("settings-after", width: 500, SettingsAfter())
    render("settings-after-narrow", width: 340, SettingsAfter())
    render("settings-before-dark", width: 500, dark: true, SettingsBefore())
    render("settings-after-dark", width: 500, dark: true, SettingsAfter())
    render("reading-before", width: 760, ReadingBefore())
    render("reading-after", width: 760, ReadingAfter())
    render("reading-after-narrow", width: 340, ReadingAfter())
    render("dense-before", width: 540, DenseBefore())
    render("dense-after", width: 540, DenseAfter())
    render("agent-before", width: 380, AgentBefore())
    render("agent-after", width: 380, AgentAfter())
}

MainActor.assumeIsolated { run() }
