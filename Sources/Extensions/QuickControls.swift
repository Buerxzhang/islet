import AppKit
import Combine
import SwiftUI

/// 灵动岛「快捷控制」模块：
/// 平时显示纯白镂空 islet Logo；保持唤醒或有副屏关闭时各自独立亮起纯白状态图标（可组合并排显示）。
final class QuickControlsController: NSObject, NSPopoverDelegate {
    static let shared = QuickControlsController()
    static let defaultsKey = "showQuickControls"

    static var isEnabled: Bool { true }

    var onIconChange: (NSImage?) -> Void = { _ in }
    var onPopoverToggle: (Bool) -> Void = { _ in }
    var onOpenExtensionsSettings: () -> Void = {}
    var onSetFloating: (Bool) -> Void = { _ in }
    var onSetSplit: (Bool) -> Void = { _ in }
    var onStyleChange: () -> Void = {}
    var onQuit: () -> Void = {}

    private let panelModel = QuickControlsPanelModel()
    private var clickMonitor: Any?
    private lazy var popover: NSPopover = {
        let p = NSPopover()
        let hosting = NSHostingController(rootView: QuickControlsPanelView(model: panelModel))
        hosting.sizingOptions = [.preferredContentSize]
        p.contentViewController = hosting
        p.behavior = .transient
        p.animates = false
        p.delegate = self
        p.appearance = NSAppearance(named: .aqua)
        return p
    }()
    private var cancellables: Set<AnyCancellable> = []
    private(set) var currentImage: NSImage?

    private override init() {
        super.init()
        panelModel.onOpenSettings = { [weak self] in
            self?.closePanel()
            self?.onOpenExtensionsSettings()
        }
        panelModel.onSetFloating = { [weak self] on in
            self?.onSetFloating(on)
        }
        panelModel.onSetSplit = { [weak self] on in
            self?.onSetSplit(on)
        }
        panelModel.onStyleChange = { [weak self] in
            self?.onStyleChange()
        }
        panelModel.onQuit = { [weak self] in
            self?.closePanel()
            self?.onQuit()
        }
        KeepAwake.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshIcon() }
            .store(in: &cancellables)
        DisplayManager.shared.$displays
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshIcon() }
            .store(in: &cancellables)
        FocusTimerManager.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshIcon() }
            .store(in: &cancellables)
        refreshIcon()
    }

    func setEnabled(_ enabled: Bool) {
        refreshIcon()
    }

    private struct StatusEntry {
        let symbol: String
        let size: CGFloat
        let text: String?
        let widest: String?
        let color: NSColor
        let lightColor: NSColor
    }

    func refreshIcon() {
        let awake = KeepAwake.shared.isActive
        let hasDisabledDisplay = DisplayManager.shared.displays.contains { !$0.active }
        let timers = FocusTimerManager.shared
        let orange = NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1)
        let lightOrange = NSColor(srgbRed: 0.85, green: 0.43, blue: 0, alpha: 1)

        var entries: [StatusEntry] = []

        if awake {
            var text: String?
            var widest: String?
            if let until = KeepAwake.shared.until, let total = KeepAwake.shared.duration.seconds, total > 0 {
                let remaining = max(0, Int(until.timeIntervalSinceNow.rounded(.up)))
                let h = remaining / 3600
                let m = (remaining / 60) % 60
                let s = remaining % 60
                text = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
                widest = h > 0 ? "8:88:88" : "88:88"
            }
            entries.append(StatusEntry(symbol: "cup.and.saucer.fill", size: 9.0, text: text, widest: widest, color: orange, lightColor: lightOrange))
        }

        if let mode = timers.mode {
            let symbol: String = {
                switch mode {
                case .eyeRest: return "eye.fill"
                case .pomodoroBreak: return "leaf.fill"
                case .countdown, .pomodoroFocus: return "timer"
                }
            }()
            let (color, lightColor): (NSColor, NSColor) = {
                if timers.isPaused { return (NSColor(white: 1, alpha: 0.55), NSColor(white: 0, alpha: 0.45)) }
                switch mode {
                case .eyeRest, .pomodoroBreak:
                    return (NSColor(srgbRed: 0.20, green: 0.82, blue: 0.45, alpha: 1),
                            NSColor(srgbRed: 0.08, green: 0.58, blue: 0.26, alpha: 1))
                case .countdown, .pomodoroFocus:
                    return (orange, lightOrange)
                }
            }()
            entries.append(StatusEntry(symbol: symbol, size: 9.5, text: timers.formattedRemaining, widest: timers.widestRemaining, color: color, lightColor: lightColor))
        }

        if hasDisabledDisplay {
            entries.append(StatusEntry(symbol: "display", size: 9.5, text: nil, widest: nil, color: .white, lightColor: NSColor(white: 0, alpha: 0.85)))
        }

        let image = Self.drawStatus(entries: entries)
        currentImage = image
        onIconChange(image)
    }

    func togglePanel(from view: NSView, anchor: NSRect) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        panelModel.revision += 1
        panelModel.refreshVolumes()
        popover.appearance = NSAppearance(named: .aqua)
        popover.showAboveApps(relativeTo: anchor, of: view, preferredEdge: .minY)
        onPopoverToggle(true)
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.popover.performClose(nil)
        }
    }

    func closePanel() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverDidClose(_ notification: Notification) {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        onPopoverToggle(false)
    }

    /// 绘制纯白镂空 islet Logo；有激活状态时：Logo | 各自成对的图标+倒计时。
    private static func drawStatus(entries: [StatusEntry]) -> NSImage {
        let logoW: CGFloat = 16
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let measureAttrs: [NSAttributedString.Key: Any] = [.font: font]

        let hasStatus = !entries.isEmpty
        var totalW = logoW
        let dividerSpan: CGFloat = 11 // 5pt + 1pt + 5pt
        let iconW: CGFloat = 11.5
        if hasStatus {
            totalW += dividerSpan
        }

        var widestWidths: [CGFloat] = []
        for (index, entry) in entries.enumerated() {
            if index > 0 {
                totalW += entries[index - 1].text != nil ? 6 : 3
            }
            totalW += iconW
            if let widest = entry.widest {
                let tw = ceil((widest as NSString).size(withAttributes: measureAttrs).width)
                widestWidths.append(tw)
                totalW += 3.5 + tw
            } else {
                widestWidths.append(0)
            }
        }
        if let last = entries.last {
            totalW += last.text != nil ? 4 : 1
        }

        let image = NSImage(size: NSSize(width: totalW, height: 16), flipped: false) { _ in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let fg: NSColor = dark ? .white : NSColor(white: 0, alpha: 0.92)

            // 1. 1:1 镂空圆角方 islet Logo
            let badge = NSRect(x: 0.25, y: 0.25, width: 15.5, height: 15.5)
            fg.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 4.0, yRadius: 4.0).fill()

            let ctx = NSGraphicsContext.current?.cgContext
            ctx?.saveGState()
            ctx?.setBlendMode(.clear)
            NSBezierPath(ovalIn: NSRect(x: 2.15, y: 6.45, width: 3.1, height: 3.1)).fill()

            let line = NSBezierPath()
            line.lineWidth = 1.45
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            line.move(to: NSPoint(x: 6.5, y: 8.0))
            line.line(to: NSPoint(x: 8.1, y: 8.0))
            line.line(to: NSPoint(x: 9.3, y: 10.5))
            line.line(to: NSPoint(x: 10.7, y: 5.4))
            line.line(to: NSPoint(x: 11.9, y: 8.0))
            line.line(to: NSPoint(x: 13.6, y: 8.0))
            line.stroke()
            ctx?.restoreGState()

            guard hasStatus else { return true }
            var x = logoW

            // 2. 极细分隔线
            NSColor(white: dark ? 1 : 0, alpha: 0.22).setFill()
            NSRect(x: x + 5, y: 3, width: 1, height: 10).fill()
            x += dividerSpan

            // 3. 逐项绘制「图标 + 对应倒计时」
            for (index, entry) in entries.enumerated() {
                if index > 0 {
                    x += entries[index - 1].text != nil ? 6 : 3
                }
                drawTinySymbol(entry.symbol, pointSize: entry.size, color: fg, in: NSRect(x: x, y: 0, width: iconW, height: 16))
                x += iconW
                if let text = entry.text {
                    x += 3.5
                    let tw = widestWidths[index]
                    let drawColor = dark ? entry.color : entry.lightColor
                    let drawAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: drawColor]
                    let textSize = (text as NSString).size(withAttributes: drawAttrs)
                    let tx = x + max(0, tw - textSize.width)
                    (text as NSString).draw(at: NSPoint(x: tx, y: (16 - textSize.height) / 2), withAttributes: drawAttrs)
                    x += tw
                }
            }
            return true
        }
        image.cacheMode = .never
        return image
    }

    private static func drawTinySymbol(_ name: String, pointSize: CGFloat, color: NSColor, in rect: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        guard let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let s = sym.size
        let tinted = NSImage(size: s, flipped: false) { bounds in
            sym.draw(in: bounds)
            color.set()
            bounds.fill(using: .sourceIn)
            return true
        }
        tinted.draw(in: NSRect(x: rect.minX + (rect.width - s.width) / 2, y: rect.minY + (rect.height - s.height) / 2, width: s.width, height: s.height))
    }
}

private final class QuickControlsPanelModel: ObservableObject {
    @Published var volumes: [ExternalVolume] = []
    @Published var ejectMessage: String?
    @Published var revision = 0

    var onOpenSettings: () -> Void = {}
    var onSetFloating: (Bool) -> Void = { _ in }
    var onSetSplit: (Bool) -> Void = { _ in }
    var onStyleChange: () -> Void = {}
    var onQuit: () -> Void = {}

    func refreshVolumes() {
        volumes = ExternalVolumes.list()
    }

    func eject(_ volume: ExternalVolume) {
        ejectMessage = nil
        ExternalVolumes.eject(volume) { [weak self] error in
            self?.ejectMessage = error
            self?.refreshVolumes()
        }
    }
}

private struct QuickControlsPanelView: View {
    @ObservedObject var model: QuickControlsPanelModel
    @ObservedObject var scroll = SmoothScrollController.shared
    @ObservedObject var timers = FocusTimerManager.shared
    @State private var showCustomPicker = false
    @State private var customMinutes = 10

    var body: some View {
        let _ = model.revision
        Themed { p in
            VStack(alignment: .leading, spacing: 12) {
                header(p)
                islandStyleCard(p)
                KeepAwakeCard()
                timerCard(p)
                mouseCard(p)
                if !model.volumes.isEmpty {
                    volumesCard(p)
                }
                footer(p)
            }
            .padding(14)
            .frame(width: 320)
            .background(p.panel)
        }
    }

    private func header(_ p: Palette) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            Text("快捷控制").font(Typo.title).foregroundStyle(p.text)
            Spacer()
            Button(action: model.onOpenSettings) {
                Image(systemName: "gearshape").font(.system(size: 13)).foregroundStyle(p.text2)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开设置")
        }
    }

    private func islandStyleCard(_ p: Palette) -> some View {
        let floats = AppDelegate.floatsIsland
        let storedBackdrop = SpectrumLook.current.backdrop
        let shownBackdrop = storedBackdrop.effective(floating: floats)

        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "灵动岛样式")
            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("显示位置").font(Typo.body).foregroundStyle(p.text)
                        Spacer()
                        Segmented(options: [(true, "悬浮"), (false, "菜单栏")], selection: floats) { on in
                            model.onSetFloating(on)
                            model.revision += 1
                        }
                        .frame(width: 148)
                    }
                    Rectangle().fill(p.cardStroke).frame(height: 1)
                    HStack {
                        Text("胶囊形态").font(Typo.body).foregroundStyle(p.text)
                        Spacer()
                        Segmented(options: [(true, "分体"), (false, "合并")], selection: MetricsIslandView.splits) { on in
                            model.onSetSplit(on)
                            model.revision += 1
                        }
                        .frame(width: 148)
                    }
                    Rectangle().fill(p.cardStroke).frame(height: 1)
                    HStack {
                        Text("底色").font(Typo.body).foregroundStyle(p.text)
                        Spacer()
                        let available = SpectrumLook.Backdrop.available(floating: floats)
                        Segmented(options: available.map { ($0, $0.label) },
                                  selection: shownBackdrop) { value in
                            var look = SpectrumLook.current
                            look.backdrop = value
                            SpectrumController.shared.setLook(look)
                            model.onStyleChange()
                            model.revision += 1
                        }
                        .frame(width: 156)
                    }
                }
            }
        }
    }

    private func timerCard(_ p: Palette) -> some View {
        let healthParts: [String] = [
            timers.eyeCareEnabled ? "护眼 \(timers.eyeCareRemainingMinutes)分后" : nil,
            timers.sedentaryEnabled ? "久坐 \(timers.sedentaryRemainingMinutes)分后" : nil
        ].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                title: "倒计时与番茄钟",
                trailing: timers.mode.map { "\($0.title) · \(timers.formattedRemaining)" }
            )
            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    if timers.mode != nil {
                        HStack(spacing: 8) {
                            Text(timers.formattedRemaining)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(timers.isPaused ? p.text3 : p.accentFill)
                            Spacer()
                            PlainButton(title: timers.isPaused ? "继续" : "暂停") { timers.togglePause() }
                                .fixedSize()
                            PlainButton(title: "+5分") { timers.extend(minutes: 5) }
                                .fixedSize()
                            PlainButton(title: "停止") { timers.stop() }
                                .fixedSize()
                        }
                    } else {
                        HStack(spacing: 6) {
                            quickTimerButton("5 分", p: p) { timers.startCountdown(minutes: 5) }
                            quickTimerButton("15 分", p: p) { timers.startCountdown(minutes: 15) }
                            quickTimerButton("番茄 \(timers.pomodoroWorkMinutes)分", p: p) { timers.startPomodoro() }
                            quickTimerButton("自定义", active: showCustomPicker, p: p) {
                                withAnimation(.easeInOut(duration: 0.15)) { showCustomPicker.toggle() }
                            }
                        }
                        if showCustomPicker {
                            Rectangle().fill(p.cardStroke).frame(height: 1)
                            HStack(spacing: 6) {
                                PlainButton(title: "-5") { customMinutes = max(1, customMinutes - 5) }
                                PlainButton(title: "-1") { customMinutes = max(1, customMinutes - 1) }
                                Spacer()
                                Text("\(customMinutes) 分钟")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(p.text)
                                Spacer()
                                PlainButton(title: "+1") { customMinutes = min(180, customMinutes + 1) }
                                PlainButton(title: "+5") { customMinutes = min(180, customMinutes + 5) }
                                PlainButton(title: "开始") {
                                    timers.startCountdown(minutes: customMinutes)
                                    showCustomPicker = false
                                }
                            }
                        }
                    }

                    if !healthParts.isEmpty {
                        Rectangle().fill(p.cardStroke).frame(height: 1)
                        HStack(spacing: 8) {
                            if timers.isHealthPaused {
                                Text("提醒已暂停 · \(timers.healthPauseRemainingMinutes)分后恢复")
                                    .font(Typo.caption)
                                    .foregroundStyle(p.text3)
                                Spacer()
                                PlainButton(title: "恢复") { timers.resumeHealthReminders() }
                                    .fixedSize()
                            } else {
                                Text(healthParts.joined(separator: " · "))
                                    .font(Typo.caption)
                                    .foregroundStyle(p.text3)
                                Spacer()
                                PlainButton(title: "暂停1h") { timers.pauseHealthReminders(minutes: 60) }
                                    .fixedSize()
                            }
                        }
                    }
                }
            }
        }
    }

    private func quickTimerButton(_ title: String, active: Bool = false, p: Palette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(active ? p.accentFill : p.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? p.accentFill.opacity(0.14) : p.text.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
    }

    private func mouseCard(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "鼠标")
            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("平滑滚动").font(Typo.body).foregroundStyle(p.text)
                        Spacer()
                        Toggle2(isOn: scroll.enabled) { scroll.setEnabled($0) }
                    }
                    Rectangle().fill(p.cardStroke).frame(height: 1)
                    HStack {
                        Text("反转滚动方向").font(Typo.body).foregroundStyle(p.text)
                        Spacer()
                        Toggle2(isOn: scroll.options.reverse) { scroll.setReverse($0) }
                    }
                    if !scroll.state.description.isEmpty {
                        HStack {
                            Text(scroll.state.description).font(Typo.caption).foregroundStyle(p.hot)
                            Spacer()
                            PlainButton(title: "打开权限设置") { scroll.openPermissionSettings() }
                        }
                    }
                }
            }
        }
    }

    private func volumesCard(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "外接磁盘")
            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(model.volumes.enumerated()), id: \.element.id) { index, volume in
                        if index > 0 {
                            Rectangle().fill(p.cardStroke).frame(height: 1)
                        }
                        HStack(spacing: 8) {
                            Image(nsImage: volume.icon).resizable().frame(width: 16, height: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(volume.name).font(Typo.body).foregroundStyle(p.text).lineLimit(1)
                                if let avail = volume.available {
                                    Text("可用 \(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file))")
                                        .font(Typo.caption).foregroundStyle(p.text3)
                                }
                            }
                            Spacer()
                            PlainButton(title: "推出") { model.eject(volume) }
                        }
                    }
                    if let error = model.ejectMessage {
                        Text(error).font(Typo.caption).foregroundStyle(p.hot)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func footer(_ p: Palette) -> some View {
        HStack(spacing: 14) {
            LinkButton(title: "全部设置", muted: true, action: model.onOpenSettings)
            Spacer()
            LinkButton(title: "退出", muted: true, action: model.onQuit)
        }
        .padding(.top, 2)
    }
}
