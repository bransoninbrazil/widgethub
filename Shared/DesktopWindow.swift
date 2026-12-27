// 三个桌面组件共用的窗口：贴在桌面层；长按“拿起”后拖动，松手吸附到与系统小组件相同的网格
import AppKit
import QuartzCore

/// 系统桌面小组件网格：每格 180pt，组件四周各留 8pt（小组件 164×164，中号 344×164，间距 16pt）
enum WidgetGrid {
    static let cell: CGFloat = 180
    static let inset: CGFloat = 8
}

extension NSWindow {
    /// 设置这类窗口跟着人走：在哪个桌面点的就出现在哪个桌面，不把人切回它原来所在的桌面
    func showOnCurrentSpace() {
        collectionBehavior.insert(.moveToActiveSpace)
        if isVisible && !isOnActiveSpace { orderOut(nil) }
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }
}

final class DesktopWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    // 长按与拖动状态
    private var pressed = false
    private var lifted = false
    private var downMouse = NSPoint.zero
    private var downOrigin = NSPoint.zero
    private var pressTimer: Timer?
    private let longPress: TimeInterval = 0.45

    // 拖动期间缓存
    private var occupied: [CGRect] = []        // 其他组件（CG 坐标，左上原点）
    private var gridOrigin = CGPoint.zero      // CG 坐标
    private var target: CGRect?
    private var placeholder: NSWindow?

    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown:
            pressed = true
            lifted = false
            downMouse = NSEvent.mouseLocation
            downOrigin = frame.origin
            pressTimer?.invalidate()
            pressTimer = Timer.scheduledTimer(withTimeInterval: longPress, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.lift(e) }
            }
            super.sendEvent(e)

        case .leftMouseDragged where pressed:
            let p = NSEvent.mouseLocation
            if lifted {
                setFrameOrigin(NSPoint(x: downOrigin.x + p.x - downMouse.x, y: downOrigin.y + p.y - downMouse.y))
                updateTarget()
            } else {
                // 还没长按够就移动了：当作普通操作，不进入移动
                if hypot(p.x - downMouse.x, p.y - downMouse.y) > 5 { pressTimer?.invalidate() }
                super.sendEvent(e)
            }

        case .leftMouseUp where pressed:
            pressed = false
            pressTimer?.invalidate()
            if lifted { drop() } else { super.sendEvent(e) }

        default:
            super.sendEvent(e)
        }
    }

    // MARK: 拿起

    private func lift(_ down: NSEvent) {
        guard pressed, !lifted else { return }
        lifted = true
        // 让界面收到一个“在外面松手”，取消这次点击
        if let cancel = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                                           modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 0) {
            super.sendEvent(cancel)
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        NSCursor.closedHand.push()
        collectOccupied()
        showPlaceholder()
        updateTarget()
        setLifted(true)
    }

    /// 拿起时的质感：略微缩小、变透明一点
    private func setLifted(_ on: Bool) {
        guard let v = contentView else { return }
        v.wantsLayer = true
        guard let layer = v.layer else { return }
        let w = v.bounds.width, h = v.bounds.height
        let s: CGFloat = on ? 0.95 : 1
        var t = CATransform3DMakeTranslation(w / 2, h / 2, 0)
        t = CATransform3DScale(t, s, s, 1)
        t = CATransform3DTranslate(t, -w / 2, -h / 2, 0)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        layer.transform = on ? t : CATransform3DIdentity
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            animator().alphaValue = on ? 0.88 : 1
        }
    }

    // MARK: 放下并吸附

    private func drop() {
        lifted = false
        NSCursor.pop()
        let dest = target.map { nsRect(fromCG: $0) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.1)
            ctx.allowsImplicitAnimation = true
            if let d = dest { animator().setFrame(d, display: true) }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.frameAutosaveName.isEmpty { self.saveFrame(usingName: self.frameAutosaveName) }
            }
        })
        setLifted(false)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        placeholder?.orderOut(nil)
        placeholder = nil
    }

    // MARK: 网格与占位

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private func cgRect(fromNS r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    private func nsRect(fromCG r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// 读取桌面上其他小组件（系统的和我们自己的）的位置，并据此对齐网格
    private func collectOccupied() {
        occupied = []
        var sysFrame: CGRect?
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        let screenW = NSScreen.screens.map(\.frame.width).max() ?? 10_000
        let widgetLevels = Int(CGWindowLevelForKey(.desktopIconWindow))...Int(CGWindowLevelForKey(.desktopIconWindow)) + 3
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, widgetLevels.contains(layer),
                  let num = w[kCGWindowNumber as String] as? Int, num != windowNumber, num != placeholder?.windowNumber,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let wd = b["Width"], let ht = b["Height"],
                  wd < screenW * 0.9, wd > 60 else { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let pid = w[kCGWindowOwnerPID as String] as? Int32 ?? 0
            let isSystem = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.notificationcenterui"
                || owner == "通知中心" || owner == "Notification Center"
            var r = CGRect(x: x, y: y, width: wd, height: ht)
            if isSystem {
                if sysFrame == nil { sysFrame = r }
                r = r.insetBy(dx: WidgetGrid.inset, dy: WidgetGrid.inset)
            } else if !(owner.hasSuffix("Widget") || owner == "WidgetHub") {
                continue
            }
            occupied.append(r)
        }
        let c = WidgetGrid.cell
        if let s = sysFrame {
            gridOrigin = CGPoint(x: s.minX.truncatingRemainder(dividingBy: c), y: s.minY.truncatingRemainder(dividingBy: c))
        } else if let scr = screen ?? NSScreen.main {
            let vis = cgRect(fromNS: scr.visibleFrame)
            gridOrigin = CGPoint(x: (vis.minX + WidgetGrid.inset).truncatingRemainder(dividingBy: c),
                                 y: (vis.minY + WidgetGrid.inset).truncatingRemainder(dividingBy: c))
        }
    }

    /// 找离当前位置最近、且没被占用的格子
    private func updateTarget() {
        let c = WidgetGrid.cell, ins = WidgetGrid.inset
        let me = cgRect(fromNS: frame)
        // 半格高的细条可以停在半格上
        let half = me.height <= c / 2
        let step = half ? c / 2 : c, reach = half ? 12 : 6
        let bounds = cgRect(fromNS: (screen ?? NSScreen.main)?.visibleFrame ?? .zero)
        let col0 = ((me.minX - ins - gridOrigin.x) / c).rounded()
        let row0 = ((me.minY - ins - gridOrigin.y) / step).rounded()
        var best: (CGRect, CGFloat)?
        for dr in -reach...reach {
            for dc in -6...6 {
                let x = gridOrigin.x + (col0 + CGFloat(dc)) * c + ins
                let y = gridOrigin.y + (row0 + CGFloat(dr)) * step + ins
                let r = CGRect(x: x, y: y, width: me.width, height: me.height)
                guard bounds.insetBy(dx: -1, dy: -1).contains(r),
                      !occupied.contains(where: { $0.insetBy(dx: 2, dy: 2).intersects(r) }) else { continue }
                let dist = hypot(r.minX - me.minX, r.minY - me.minY)
                if best == nil || dist < best!.1 { best = (r, dist) }
            }
        }
        guard let t = best?.0 else { return }
        if t != target {
            target = t
            placeholder?.setFrame(nsRect(fromCG: t), display: true, animate: false)
        }
    }

    /// 目标格子的半透明轮廓，像系统编辑小组件时那样
    private func showPlaceholder() {
        let p = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = level
        p.collectionBehavior = collectionBehavior
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
        v.autoresizingMask = [.width, .height]
        v.wantsLayer = true
        v.layer?.cornerRadius = 26
        v.layer?.cornerCurve = .continuous
        v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        v.layer?.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor
        v.layer?.borderWidth = 1.5
        p.contentView = v
        p.order(.below, relativeTo: windowNumber)
        placeholder = p
    }

    /// 启动时把窗口放回网格上（防止旧位置没对齐）
    func snapToGridNow() {
        collectOccupied()
        updateTarget()
        if let t = target { setFrame(nsRect(fromCG: t), display: true) }
        target = nil
    }
}
