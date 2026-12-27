// 桌面组件统一样式：新组件一律用这里的窗口、玻璃底和小控件，不要各写各的
// 完整标准见同目录的「组件标准.md」
import AppKit
import SwiftUI

enum WidgetSize {
    /// 小号 1×1、中号 2×1、大号 2×2，对应 180pt 网格、四周各留 8pt
    static let small = NSSize(width: 164, height: 164)
    static let medium = NSSize(width: 344, height: 164)
    static let large = NSSize(width: 344, height: 344)
    /// 细条 1×½：上下叠两条正好占一格，中间同样隔 16pt
    static let strip = NSSize(width: 164, height: 74)
}

extension View {
    /// 白字 + 轻微提亮 + 顶部亮边。内边距由各组件在外面先加好
    func widgetSurface(_ size: NSSize) -> some View {
        foregroundStyle(.white)
            .frame(width: size.width, height: size.height)
            .background(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    )
            )
    }
}

/// 胶囊按钮（和「完成」同款）
struct WidgetPill: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button { withAnimation(.snappy) { action() } } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(.white.opacity(0.25)))
        }
        .buttonStyle(.plain)
    }
}

/// 勾选圆圈（和组件开关的设置页同款，不用系统开关）
struct WidgetCheck: View {
    let on: Bool
    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 14))
            .foregroundStyle(on ? Color.white : Color.white.opacity(0.5))
    }
}

extension DesktopWindow {
    /// 按统一标准建好窗口：桌面层、深色外观、透明玻璃、圆角 26、记住位置并吸附网格
    static func standard<V: View>(name: String, size: NSSize, view: V, origin: (NSRect) -> NSPoint) -> DesktopWindow {
        let window = DesktopWindow(contentRect: NSRect(origin: .zero, size: size),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)

        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = 26
        glass.style = .clear
        glass.contentView = hosting
        window.contentView = glass

        if !window.setFrameUsingName(name), let f = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(origin(f))
        }
        window.setFrameAutosaveName(name)
        window.orderFront(nil)
        // 稍等系统小组件和其他组件就位后，吸附到网格空位
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak window] in window?.snapToGridNow() }
        return window
    }
}
