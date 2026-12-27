// 一键配置：把还没登录的网页一个个打开，登录好一个自动开下一个
// 全程不用 AI，不扣用量；账号和密码只输在各家自己的网页里
import AppKit
import SwiftUI

@MainActor
final class SetupModel: ObservableObject {
    struct Step: Identifiable {
        let id: String
        let name: String
        var done: Bool
        var skipped = false
    }
    @Published private(set) var steps: [Step] = []
    @Published private(set) var current: String?
    private var active = false
    private let open: (String) -> Void
    private let close: (String) -> Void

    init(open: @escaping (String) -> Void, close: @escaping (String) -> Void) {
        self.open = open
        self.close = close
    }

    var finished: Bool { steps.allSatisfy { $0.done || $0.skipped } }

    func begin(_ list: [Step]) {
        steps = list
        active = true
        next()
    }

    /// 读到数字才算登录好
    func update(done: Set<String>) {
        guard active else { return }
        for i in steps.indices where done.contains(steps[i].id) { steps[i].done = true }
        guard let id = current, done.contains(id) else { return }
        current = nil
        // 让人看清上一个已经好了，再开下一个
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.active else { return }
            self.close(id)
            self.next()
        }
    }

    func skip() {
        guard let id = current, let i = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[i].skipped = true
        close(id)
        next()
    }

    func reopen() { if let current { open(current) } }

    func stop() { active = false; current = nil }

    private func next() {
        current = steps.first { !$0.done && !$0.skipped }?.id
        if let current { open(current) }
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    let finish: () -> Void
    private static let green = Color(red: 0, green: 199 / 255, blue: 139 / 255)   // gitmefive 的绿 #00C78B

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                badge(model.finished ? "checkmark" : "sparkles", on: true, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            Divider().padding(.horizontal, 16)
            VStack(spacing: 0) { ForEach(model.steps) { row($0) } }
                .padding(.vertical, 6)
            Divider().padding(.horizontal, 16)
            VStack(alignment: .leading, spacing: 7) {
                Label("由你本人登录，密码不会交给 AI", systemImage: "lock")
                Label("全程不用 AI，不扣用量", systemImage: "checkmark.circle")
                Label("Codex 和 Grok Bot 自动读取，不用登录", systemImage: "desktopcomputer")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 13)
            if model.finished {
                Divider().padding(.horizontal, 16)
                HStack {
                    Spacer()
                    Button("完成", action: finish).keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .controlSize(.small)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String { model.finished ? "「AI 用量」配置好了" : "配置「AI 用量」" }
    private var subtitle: String {
        if !model.finished { return "依次打开登录页，你只管登录" }
        return model.steps.contains { $0.skipped && !$0.done } ? "跳过的以后可以再配置" : "都已登录，用量会自动更新"
    }

    private func row(_ s: SetupModel.Step) -> some View {
        let now = s.id == model.current
        let note = s.done ? "已登录" : s.skipped ? "已跳过" : now ? "登录页已打开，请你登录" : "上一步完成后自动打开"
        return HStack(spacing: 10) {
            badge(s.done ? "checkmark" : s.skipped ? "minus" : now ? "person.fill" : "ellipsis", on: s.done || now, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.name).font(.system(size: 13, weight: now ? .semibold : .regular))
                Text(note).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            if now {
                Button("重新打开") { model.reopen() }.buttonStyle(.link)
                Button("跳过") { model.skip() }.buttonStyle(.link)
            }
        }
        .padding(.horizontal, 8).frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Self.green.opacity(now ? 0.09 : 0)))
        .padding(.horizontal, 8)
    }

    private func badge(_ symbol: String, on: Bool, size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .frame(width: size, height: size)
            .background(Circle().fill(on ? AnyShapeStyle(Self.green) : AnyShapeStyle(.quaternary)))
            .accessibilityHidden(true)
    }
}

/// 浮在登录页旁边，不挡住登录页
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    let model: SetupModel
    private var window: NSWindow?

    init(model: SetupModel) { self.model = model }

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SetupView(model: model) { [weak self] in self?.window?.close() }))
            w.title = "一键配置"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            window = w
        }
        if let w = window, let area = (w.screen ?? NSScreen.main)?.visibleFrame {
            w.setFrameTopLeftPoint(NSPoint(x: area.maxX - w.frame.width - 24, y: area.maxY - 24))
        }
        window?.showOnCurrentSpace()
    }

    func windowWillClose(_ notification: Notification) { model.stop() }
}
