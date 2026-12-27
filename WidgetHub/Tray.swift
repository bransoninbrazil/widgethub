// 气泡框：像手机控制中心的 WiFi 按钮，一个组件一个，点一下决定它在桌面上显示还是不显示
// 里面放哪些组件，在设置里决定。样子和设置窗口是一套：跟随系统浅色深色，组件图标点亮用原色，没点亮去色变淡
import AppKit
import SwiftUI

/// 设置和气泡框共用的圆图标。组件用 Icons 里的图；没有图的（如开机自动打开）用系统符号，点亮是绿底，不跟随系统强调色
struct WidgetBadge: View {
    /// gitmefive 的绿 #00C78B
    static let green = Color(red: 0, green: 199 / 255, blue: 139 / 255)
    let symbol: String
    var file: URL?
    let on: Bool
    let size: CGFloat
    var app: String? = nil

    // 内置 PNG 不预裁圆。缓存解码后的图，避免滚动、切换时重复读取大图。
    private static let images = NSCache<NSString, NSImage>()
    private static func asset(_ key: String) -> NSImage? {
        if let cached = images.object(forKey: key as NSString) { return cached }
        guard let url = Bundle.main.url(forResource: key, withExtension: "png", subdirectory: "Icons"),
              let image = NSImage(contentsOf: url) else { return nil }
        images.setObject(image, forKey: key as NSString)
        return image
    }

    // 没有声明图标的外装组件不能直接用系统返回的默认 App 图标。
    private var artwork: NSImage? {
        if let file {
            if let bundle = Bundle(url: file) {
                if let raw = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
                   !raw.isEmpty, raw == (raw as NSString).lastPathComponent,
                   let url = bundle.url(forResource: raw, withExtension: raw.contains(".") ? nil : "icns"),
                   let image = NSImage(contentsOf: url) { return image }
                if let name = bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String,
                   !name.isEmpty, bundle.url(forResource: "Assets", withExtension: "car") != nil {
                    return NSWorkspace.shared.icon(forFile: file.path)
                }
            }
            return Self.asset("_default")
        }
        guard let app else { return nil }
        return Self.asset(app) ?? Self.asset("_default")
    }

    // 先缩到实际显示的像素再交给界面：直接缩 1024 的大图，在屏幕上边缘会有锯齿。没点亮时同时去色
    private func displayImage(_ image: NSImage) -> NSImage {
        let key = "\(on ? "color" : "gray")-\(app ?? "_default")-\(Int(size))" as NSString
        if file == nil, let cached = Self.images.object(forKey: key) { return cached }
        let n = Int(size * 2)
        var large = NSRect(x: 0, y: 0, width: 512, height: 512)
        guard let original = image.cgImage(forProposedRect: &large, context: nil, hints: nil),
              let space = CGColorSpace(name: on ? CGColorSpace.sRGB : CGColorSpace.genericGrayGamma2_2),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(original, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let small = ctx.makeImage() else { return image }
        let result = NSImage(cgImage: small, size: NSSize(width: size, height: size))
        if file == nil { Self.images.setObject(result, forKey: key) }
        return result
    }

    var body: some View {
        ZStack {
            if let artwork {
                Image(nsImage: displayImage(artwork))
                    .resizable().interpolation(.high).scaledToFill()
                    .frame(width: size, height: size)
                    .opacity(on ? 1 : 0.56)
                    .background(Color.primary.opacity(on ? 0 : 0.09))
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
            } else {
                Circle().fill(on ? AnyShapeStyle(Self.green) : AnyShapeStyle(.quaternary))
                Image(systemName: symbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct TrayView: View {
    @ObservedObject var hub: Hub
    static let width: CGFloat = 320
    private static let cell = CGSize(width: 96, height: 88)
    private static let columns = 3

    private var rows: Int { (hub.tray.count + Self.columns - 1) / Self.columns }
    /// 最多露出两排六个，再多就往下滑，第三排露一点边
    static func height(_ rows: Int) -> CGFloat {
        rows == 0 ? 96 : 32 + cell.height * (rows > 2 ? 2.35 : CGFloat(rows))
    }
    var size: NSSize { NSSize(width: Self.width, height: Self.height(rows)) }

    var body: some View {
        VStack(spacing: 0) {
            if hub.tray.isEmpty {
                Text("还没有组件\n在设置中打开组件后，就能在这里选择显示或隐藏")
                    .font(.system(size: 11, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell.width), spacing: 0), count: Self.columns), spacing: 0) {
                        ForEach(hub.tray) { button($0) }
                    }
                    .padding(.top, hub.masterOn ? 16 : 12)
                    .padding(.bottom, rows > 2 ? 8 : 0)
                }
                .opacity(hub.masterOn ? 1 : 0.5)
                // 平时不占位置，超过六个时列表一直露到底边
                if !hub.masterOn {
                    Text("已全部收起，点圆环恢复显示")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(height: 18, alignment: .top)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func button(_ w: WidgetApp) -> some View {
        let on = hub.enabled.contains(w.id)
        return Button { withAnimation(.snappy) { hub.toggle(w) } } label: {
            VStack(spacing: 5) {
                WidgetBadge(symbol: w.symbol, file: w.external, on: on, size: 50, app: w.app)
                Text(w.name)
                    .font(.system(size: 11, weight: on ? .medium : .regular))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 4)
                    .foregroundStyle(on ? .primary : .secondary)
                    .frame(height: 30, alignment: .top)
            }
            .frame(width: Self.cell.width, height: Self.cell.height, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "点一下隐藏" : "点一下显示")
        .accessibilityValue(on ? "显示" : "隐藏")
    }
}

/// 浮在最前面，点别处或按 Esc 就关
final class TrayPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class TrayWindow {
    private var panel: TrayPanel?
    private var monitors: [Any] = []

    func toggle(_ hub: Hub, near tile: NSRect) {
        if panel != nil { close(); return }
        let view = TrayView(hub: hub)
        let size = view.size
        let p = TrayPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        p.onCancel = { [weak self] in self?.close() }

        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = 26
        glass.style = .regular      // 会盖在别的组件上面，用不那么透的玻璃才看得清
        glass.contentView = hosting
        p.contentView = glass

        // 贴着开关右边、顶端对齐；右边放不下就放左边
        let area = (NSScreen.screens.first { $0.frame.intersects(tile) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var x = tile.maxX + 16
        if x + size.width > area.maxX { x = tile.minX - 16 - size.width }
        x = min(max(x, area.minX + 8), area.maxX - size.width - 8)
        let y = min(max(tile.maxY - size.height, area.minY + 8), area.maxY - size.height - 8)
        p.setFrameOrigin(NSPoint(x: x, y: y))
        p.makeKeyAndOrderFront(nil)
        panel = p

        // 只收到别的软件里的点击；点开关本身由开关决定
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(m) }
    }

    func close() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        panel?.orderOut(nil)
        panel = nil
    }
}
