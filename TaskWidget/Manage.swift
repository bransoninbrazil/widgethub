// 管理要监控的 AI：自动列出这台电脑上找到的，勾选要不要提醒
import AppKit
import SwiftUI

/// 找到了，但它在本机没留下能判断进度的记录
struct SilentAI: Identifiable {
    let name: String
    let url: URL
    let running: Bool
    var id: String { url.path }
}

@MainActor
final class AIList: ObservableObject {
    @Published private(set) var tracked: [Source] = []
    @Published private(set) var silent: [SilentAI] = []

    /// 只看「应用程序」文件夹里的名字，不扫描整台电脑
    private static let names: Set<String> = [
        "豆包", "doubao", "grok bot", "grok", "everyai", "claude duet", "cursor", "trae", "trae cn", "windsurf", "codebuddy", "codebuddy cn",
        "kimi", "千问", "通义千问", "通义", "qwen", "qoder", "元宝", "腾讯元宝", "yuanbao", "gemini", "antigravity", "智谱清言", "chatglm", "文心一言",
        "deepseek", "perplexity", "comet", "copilot", "microsoft copilot", "lm studio", "ollama", "cherry studio", "chatbox", "poe", "manus", "minimax", "zed", "warp",
    ]

    func reload() {
        let fm = FileManager.default
        tracked = Source.allCases.filter { s in
            fm.fileExists(atPath: s.root.path) || s.apps.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        }
        let known = Set(tracked.flatMap(\.apps))
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        silent = [URL(fileURLWithPath: "/Applications"), homeDir.appendingPathComponent("Applications")]
            .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" && Self.names.contains($0.deletingPathExtension().lastPathComponent.lowercased()) }
            .filter { u in Bundle(url: u)?.bundleIdentifier.map { !known.contains($0) } ?? true }
            .map { SilentAI(name: fm.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: ""), url: $0,
                            running: running.contains($0.resolvingSymlinksInPath().path)) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }
}

struct ManageView: View {
    @ObservedObject var m: Monitor
    @ObservedObject var list: AIList
    let finish: () -> Void
    private static let green = Color(red: 0, green: 199 / 255, blue: 139 / 255)   // gitmefive 的绿 #00C78B

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("做完会提醒", "勾选要监控的")
            if list.tracked.isEmpty {
                Text("还没找到能监控的 AI").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 40)
            }
            ForEach(list.tracked, id: \.rawValue) { s in
                row(s.label, s.note, icon: { SourceIcon(source: s, size: 26) }) {
                    let on = !m.sourcesOff.contains(s.rawValue)
                    Toggle(s.label, isOn: Binding(get: { on }, set: { m.setSource(s, $0) }))
                        .labelsHidden().toggleStyle(.checkbox).tint(Self.green)
                }
            }
            if !list.silent.isEmpty {
                Divider().padding(.horizontal, 16).padding(.top, 8)
                header("只能看到开没开着", "它们没留下能读的进度")
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(list.silent) { a in
                            row(a.name, nil, icon: { Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 26, height: 26) }) {
                                Text(a.running ? "开着" : "没打开").font(.system(size: 11)).foregroundStyle(a.running ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            }
                        }
                    }
                }
                .frame(height: 40 * min(CGFloat(list.silent.count), 4.5))
            }
            Divider().padding(.horizontal, 16).padding(.top, 8)
            HStack {
                Text("只在本机读取，不联网").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("完成", action: finish).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .controlSize(.small)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func header(_ title: String, _ note: String) -> some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
            Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
    }

    private func row<I: View, T: View>(_ name: String, _ note: String?, @ViewBuilder icon: () -> I, @ViewBuilder _ trailing: () -> T) -> some View {
        HStack(spacing: 10) {
            icon()
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.system(size: 13)).lineLimit(1)
                if let note { Text(note).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 16).frame(height: 40)
    }
}
