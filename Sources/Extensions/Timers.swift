import AppKit
import Combine
import CoreGraphics
import SwiftUI

/// 倒计时、番茄钟，以及护眼 / 久坐健康提醒管理器。
final class FocusTimerManager: ObservableObject {
    enum Mode: Equatable {
        case countdown(label: String)
        case pomodoroFocus(workMinutes: Int, breakMinutes: Int)
        case pomodoroBreak(workMinutes: Int, breakMinutes: Int)
        case eyeRest

        var title: String {
            switch self {
            case .countdown(let label): return label
            case .pomodoroFocus: return "番茄专注"
            case .pomodoroBreak: return "休息中"
            case .eyeRest: return "护眼远眺"
            }
        }
    }

    enum ReminderAlert: Equatable {
        case countdownDone(label: String)
        case pomodoroFocusDone(breakMinutes: Int)
        case pomodoroBreakDone
        case eyeCare
        case sedentary(minutes: Int)
    }

    static let shared = FocusTimerManager()

    @Published private(set) var mode: Mode?
    @Published private(set) var remainingSeconds: Int = 0
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var eyeCareElapsed: Int = 0
    @Published private(set) var sedentaryElapsed: Int = 0
    @Published private(set) var healthPausedUntil: Date?

    @Published var eyeCareEnabled: Bool {
        didSet {
            UserDefaults.standard.set(eyeCareEnabled, forKey: "healthEyeCareEnabled")
            if !eyeCareEnabled { eyeCareElapsed = 0 }
        }
    }
    @Published var eyeCareIntervalMinutes: Int {
        didSet {
            UserDefaults.standard.set(eyeCareIntervalMinutes, forKey: "healthEyeCareInterval")
            eyeCareElapsed = 0
        }
    }
    @Published var sedentaryEnabled: Bool {
        didSet {
            UserDefaults.standard.set(sedentaryEnabled, forKey: "healthSedentaryEnabled")
            if !sedentaryEnabled { sedentaryElapsed = 0 }
        }
    }
    @Published var sedentaryIntervalMinutes: Int {
        didSet {
            UserDefaults.standard.set(sedentaryIntervalMinutes, forKey: "healthSedentaryInterval")
            sedentaryElapsed = 0
        }
    }
    @Published var pomodoroWorkMinutes: Int {
        didSet { UserDefaults.standard.set(pomodoroWorkMinutes, forKey: "pomodoroWorkMinutes") }
    }
    @Published var pomodoroBreakMinutes: Int {
        didSet { UserDefaults.standard.set(pomodoroBreakMinutes, forKey: "pomodoroBreakMinutes") }
    }
    @Published var soundEnabled: Bool {
        didSet { UserDefaults.standard.set(soundEnabled, forKey: "timerReminderSound") }
    }
    @Published var pomodoroKeepAwake: Bool {
        didSet {
            UserDefaults.standard.set(pomodoroKeepAwake, forKey: "pomodoroKeepAwake")
            syncPomodoroKeepAwake()
        }
    }

    var onAlert: ((ReminderAlert) -> Void)?

    private var tickTimer: Timer?
    private var isAlertShowing = false
    private var started = false

    private init() {
        let d = UserDefaults.standard
        eyeCareEnabled = d.bool(forKey: "healthEyeCareEnabled")
        let eyeMin = d.integer(forKey: "healthEyeCareInterval")
        eyeCareIntervalMinutes = eyeMin > 0 ? eyeMin : 20

        sedentaryEnabled = d.bool(forKey: "healthSedentaryEnabled")
        let sedMin = d.integer(forKey: "healthSedentaryInterval")
        sedentaryIntervalMinutes = sedMin > 0 ? sedMin : 45

        let workMin = d.integer(forKey: "pomodoroWorkMinutes")
        pomodoroWorkMinutes = workMin > 0 ? workMin : 25

        let breakMin = d.integer(forKey: "pomodoroBreakMinutes")
        pomodoroBreakMinutes = breakMin > 0 ? breakMin : 5

        soundEnabled = d.object(forKey: "timerReminderSound") == nil ? true : d.bool(forKey: "timerReminderSound")
        pomodoroKeepAwake = d.bool(forKey: "pomodoroKeepAwake")
    }

    func start() {
        guard !started else { return }
        started = true
        restoreActiveTimer()

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(resetHealthCounters), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(resetHealthCounters), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(resetHealthCounters), name: NSWorkspace.screensDidSleepNotification, object: nil)
    }

    func setAlertShowing(_ showing: Bool) {
        isAlertShowing = showing
    }

    func startCountdown(minutes: Int, label: String = "倒计时") {
        let secs = max(1, minutes) * 60
        mode = .countdown(label: label)
        remainingSeconds = secs
        isPaused = false
        syncPomodoroKeepAwake()
        persistActiveTimer()
    }

    func startPomodoro() {
        let work = max(1, pomodoroWorkMinutes)
        let brk = max(1, pomodoroBreakMinutes)
        mode = .pomodoroFocus(workMinutes: work, breakMinutes: brk)
        remainingSeconds = work * 60
        isPaused = false
        syncPomodoroKeepAwake()
        persistActiveTimer()
    }

    func startPomodoroExtra(minutes: Int, breakMinutes: Int) {
        let work = max(1, pomodoroWorkMinutes)
        mode = .pomodoroFocus(workMinutes: work, breakMinutes: max(1, breakMinutes))
        remainingSeconds = max(1, minutes) * 60
        isPaused = false
        syncPomodoroKeepAwake()
        persistActiveTimer()
    }

    func startPomodoroBreak() {
        let work = max(1, pomodoroWorkMinutes)
        let brk = max(1, pomodoroBreakMinutes)
        mode = .pomodoroBreak(workMinutes: work, breakMinutes: brk)
        remainingSeconds = brk * 60
        isPaused = false
        syncPomodoroKeepAwake()
        persistActiveTimer()
    }

    func startEyeRest(seconds: Int = 20) {
        mode = .eyeRest
        remainingSeconds = max(1, seconds)
        isPaused = false
        syncPomodoroKeepAwake()
    }

    func extend(minutes: Int) {
        let add = max(1, minutes) * 60
        if mode == nil {
            startCountdown(minutes: minutes)
        } else {
            remainingSeconds += add
            isPaused = false
            syncPomodoroKeepAwake()
            persistActiveTimer()
        }
    }

    func togglePause() {
        guard mode != nil else { return }
        isPaused.toggle()
        syncPomodoroKeepAwake()
        persistActiveTimer()
    }

    func stop() {
        mode = nil
        remainingSeconds = 0
        isPaused = false
        syncPomodoroKeepAwake()
        persistActiveTimer()
    }

    var isHealthPaused: Bool {
        guard let until = healthPausedUntil else { return false }
        return until > Date()
    }

    var healthPauseRemainingMinutes: Int {
        guard let until = healthPausedUntil else { return 0 }
        return max(1, Int(ceil(until.timeIntervalSinceNow / 60.0)))
    }

    func pauseHealthReminders(minutes: Int = 60) {
        healthPausedUntil = Date(timeIntervalSinceNow: TimeInterval(max(1, minutes) * 60))
    }

    func resumeHealthReminders() {
        healthPausedUntil = nil
    }

    func snoozeEyeCare(minutes: Int = 5) {
        let target = eyeCareIntervalMinutes * 60
        eyeCareElapsed = max(0, target - minutes * 60)
    }

    func snoozeSedentary(minutes: Int = 5) {
        let target = sedentaryIntervalMinutes * 60
        sedentaryElapsed = max(0, target - minutes * 60)
    }

    func skipEyeCare() {
        eyeCareElapsed = 0
    }

    func skipSedentary() {
        sedentaryElapsed = 0
    }

    func triggerPreview(_ alert: ReminderAlert) {
        fireAlert(alert)
    }

    var formattedRemaining: String {
        let s = max(0, remainingSeconds)
        let h = s / 3600
        let m = (s / 60) % 60
        let sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    var widestRemaining: String {
        remainingSeconds >= 3600 ? "8:88:88" : "88:88"
    }

    var eyeCareRemainingMinutes: Int {
        max(1, Int(ceil(Double(max(0, eyeCareIntervalMinutes * 60 - eyeCareElapsed)) / 60.0)))
    }

    var sedentaryRemainingMinutes: Int {
        max(1, Int(ceil(Double(max(0, sedentaryIntervalMinutes * 60 - sedentaryElapsed)) / 60.0)))
    }

    @objc private func resetHealthCounters() {
        eyeCareElapsed = 0
        sedentaryElapsed = 0
    }

    private func tick() {
        if let pausedUntil = healthPausedUntil, pausedUntil <= Date() {
            healthPausedUntil = nil
        }

        // 超过 3 分钟无任何键鼠操作，认为人已离开，重置护眼与久坐计时
        let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
        if idleSeconds >= 180 {
            if eyeCareElapsed != 0 { eyeCareElapsed = 0 }
            if sedentaryElapsed != 0 { sedentaryElapsed = 0 }
        } else if !isHealthPaused {
            if eyeCareEnabled && !isAlertShowing && mode != .eyeRest {
                if case .pomodoroBreak = mode {
                    // 番茄钟休息阶段也算放松眼睛，不累计用眼时长
                } else {
                    eyeCareElapsed += 1
                    if eyeCareElapsed >= eyeCareIntervalMinutes * 60 {
                        eyeCareElapsed = 0
                        fireAlert(.eyeCare)
                    }
                }
            }
            if sedentaryEnabled && !isAlertShowing {
                sedentaryElapsed += 1
                if sedentaryElapsed >= sedentaryIntervalMinutes * 60 {
                    sedentaryElapsed = 0
                    fireAlert(.sedentary(minutes: sedentaryIntervalMinutes))
                }
            }
        }

        guard let currentMode = mode, !isPaused else { return }
        if remainingSeconds > 1 {
            remainingSeconds -= 1
        } else {
            remainingSeconds = 0
            mode = nil
            isPaused = false
            syncPomodoroKeepAwake()
            persistActiveTimer()
            switch currentMode {
            case .countdown(let label):
                fireAlert(.countdownDone(label: label))
            case .pomodoroFocus(_, let breakMin):
                fireAlert(.pomodoroFocusDone(breakMinutes: breakMin))
            case .pomodoroBreak:
                fireAlert(.pomodoroBreakDone)
            case .eyeRest:
                eyeCareElapsed = 0
                playChime()
                ReminderOverlayController.shared.dismiss()
            }
        }
    }

    private func syncPomodoroKeepAwake() {
        let focusing: Bool
        if case .pomodoroFocus = mode, !isPaused { focusing = true } else { focusing = false }
        KeepAwake.shared.setPomodoroHold(pomodoroKeepAwake && focusing)
    }

    private func persistActiveTimer() {
        let d = UserDefaults.standard
        guard let current = mode else {
            d.removeObject(forKey: "focusTimerKind")
            d.removeObject(forKey: "focusTimerEndEpoch")
            d.removeObject(forKey: "focusTimerPausedSec")
            return
        }
        switch current {
        case .countdown(let label):
            d.set("countdown", forKey: "focusTimerKind")
            d.set(label, forKey: "focusTimerLabel")
        case .pomodoroFocus(let work, let brk):
            d.set("pomodoroFocus", forKey: "focusTimerKind")
            d.set(work, forKey: "focusTimerWorkMin")
            d.set(brk, forKey: "focusTimerBreakMin")
        case .pomodoroBreak(let work, let brk):
            d.set("pomodoroBreak", forKey: "focusTimerKind")
            d.set(work, forKey: "focusTimerWorkMin")
            d.set(brk, forKey: "focusTimerBreakMin")
        case .eyeRest:
            return
        }
        if isPaused {
            d.set(remainingSeconds, forKey: "focusTimerPausedSec")
            d.removeObject(forKey: "focusTimerEndEpoch")
        } else {
            d.set(Date().timeIntervalSince1970 + TimeInterval(remainingSeconds), forKey: "focusTimerEndEpoch")
            d.removeObject(forKey: "focusTimerPausedSec")
        }
    }

    private func restoreActiveTimer() {
        let d = UserDefaults.standard
        guard let kind = d.string(forKey: "focusTimerKind") else { return }
        let pausedSec = d.integer(forKey: "focusTimerPausedSec")
        let endEpoch = d.double(forKey: "focusTimerEndEpoch")
        let secs: Int
        let paused: Bool
        if pausedSec > 0 {
            secs = pausedSec
            paused = true
        } else if endEpoch > Date().timeIntervalSince1970 {
            secs = max(1, Int((endEpoch - Date().timeIntervalSince1970).rounded(.up)))
            paused = false
        } else {
            d.removeObject(forKey: "focusTimerKind")
            d.removeObject(forKey: "focusTimerEndEpoch")
            d.removeObject(forKey: "focusTimerPausedSec")
            return
        }
        switch kind {
        case "countdown":
            mode = .countdown(label: d.string(forKey: "focusTimerLabel") ?? "倒计时")
        case "pomodoroFocus":
            let w = max(1, d.integer(forKey: "focusTimerWorkMin"))
            let b = max(1, d.integer(forKey: "focusTimerBreakMin"))
            mode = .pomodoroFocus(workMinutes: w, breakMinutes: b)
        case "pomodoroBreak":
            let w = max(1, d.integer(forKey: "focusTimerWorkMin"))
            let b = max(1, d.integer(forKey: "focusTimerBreakMin"))
            mode = .pomodoroBreak(workMinutes: w, breakMinutes: b)
        default:
            return
        }
        remainingSeconds = secs
        isPaused = paused
        syncPomodoroKeepAwake()
    }

    private func fireAlert(_ alert: ReminderAlert) {
        isAlertShowing = true
        playChime()
        onAlert?(alert)
    }

    private func playChime() {
        guard soundEnabled else { return }
        NSSound(named: "Glass")?.play()
    }
}

/// 不抢焦点的灵动岛提醒浮窗：悬在普通窗口之上，低于系统菜单，支持全屏桌面。
final class ReminderOverlayController {
    static let shared = ReminderOverlayController()

    private final class NonActivatingPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    var anchorScreenRect: (() -> NSRect?)?
    var anchorWindowLevel: (() -> Int)?

    private(set) var isShown = false
    private var panel: NonActivatingPanel?
    private var autoDismissTimer: Timer?

    private init() {}

    func show(_ alert: FocusTimerManager.ReminderAlert) {
        DispatchQueue.main.async {
            self.present(alert)
        }
    }

    func dismiss() {
        DispatchQueue.main.async {
            self.autoDismissTimer?.invalidate()
            self.autoDismissTimer = nil
            self.panel?.orderOut(nil)
            self.isShown = false
            FocusTimerManager.shared.setAlertShowing(false)
        }
    }

    private func present(_ alert: FocusTimerManager.ReminderAlert) {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil

        let rootView = ReminderCardView(
            alert: alert,
            onCancelAutoDismiss: { [weak self] in
                self?.autoDismissTimer?.invalidate()
                self?.autoDismissTimer = nil
            },
            onDismiss: { [weak self] in
                self?.dismiss()
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.appearance = NSAppearance(named: .aqua)
        let size = hosting.fittingSize

        let win: NonActivatingPanel
        if let existing = panel {
            win = existing
        } else {
            let p = NonActivatingPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.becomesKeyOnlyIfNeeded = true
            p.hidesOnDeactivate = false
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.appearance = NSAppearance(named: .aqua)
            panel = p
            win = p
        }

        win.contentView = hosting
        let level = max(anchorWindowLevel?() ?? 0, NSWindow.Level.statusBar.rawValue)
        win.level = NSWindow.Level(rawValue: level)

        let origin = targetOrigin(for: size)
        win.setFrame(NSRect(origin: origin, size: size), display: true)
        win.orderFrontRegardless()
        isShown = true

        let timer = Timer(timeInterval: 45, repeats: false) { [weak self] _ in
            self?.dismiss()
        }
        RunLoop.main.add(timer, forMode: .common)
        autoDismissTimer = timer
    }

    private func targetOrigin(for size: NSSize) -> NSPoint {
        if let anchor = anchorScreenRect?() {
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var x = anchor.midX - size.width / 2
            x = max(visible.minX + 10, min(x, visible.maxX - size.width - 10))
            let y = max(visible.minY + 10, anchor.minY - size.height - 8)
            return NSPoint(x: round(x), y: round(y))
        }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 12)
    }
}

private struct ReminderCardView: View {
    let alert: FocusTimerManager.ReminderAlert
    let onCancelAutoDismiss: () -> Void
    let onDismiss: () -> Void

    @ObservedObject private var timers = FocusTimerManager.shared
    @State private var eyeResting = false

    var body: some View {
        Themed { p in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: iconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(iconColor(p))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(iconColor(p).opacity(0.14)))
                    Text(title)
                        .font(Typo.title)
                        .foregroundStyle(p.text)
                    Spacer()
                    if eyeResting {
                        Text(timers.formattedRemaining)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x30D158))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(hex: 0x30D158).opacity(0.14)))
                    }
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(p.text3)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Text(subtitle)
                    .font(Typo.caption)
                    .foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)

                actions(p)
            }
            .padding(12)
            .frame(width: 292)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(p.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(p.cardStroke, lineWidth: 1)
            )
        }
    }

    private var iconName: String {
        switch alert {
        case .eyeCare: return "eye.fill"
        case .sedentary: return "figure.walk"
        case .pomodoroFocusDone: return "leaf.fill"
        case .pomodoroBreakDone: return "timer"
        case .countdownDone: return "bell.fill"
        }
    }

    private func iconColor(_ p: Palette) -> Color {
        switch alert {
        case .eyeCare: return Color(hex: 0x30D158)
        case .sedentary: return Color(hex: 0x0A84FF)
        case .pomodoroFocusDone: return Color(hex: 0x30D158)
        case .pomodoroBreakDone: return Color(hex: 0xFF9F0A)
        case .countdownDone: return Color(hex: 0xFF9F0A)
        }
    }

    private var title: String {
        switch alert {
        case .eyeCare: return eyeResting ? "正在远眺放松…" : "护眼提醒 · 20-20-20"
        case .sedentary(let mins): return "已连续坐 \(mins) 分钟"
        case .pomodoroFocusDone: return "番茄专注完成"
        case .pomodoroBreakDone: return "休息结束"
        case .countdownDone(let label): return "\(label)已到点"
        }
    }

    private var subtitle: String {
        switch alert {
        case .eyeCare:
            return eyeResting
                ? "请望向 6 米外远方，倒数结束后将自动关闭并重置下一轮。"
                : "已连续看屏幕 \(timers.eyeCareIntervalMinutes) 分钟，向 6 米外远眺 20 秒让眼睛休息。"
        case .sedentary:
            return "起来接杯水、伸展一下肩颈，走动 1 分钟再继续吧。"
        case .pomodoroFocusDone(let breakMin):
            return "辛苦了！接下来休息 \(breakMin) 分钟吗？"
        case .pomodoroBreakDone:
            return "休息完毕，可以开始新一轮专注了。"
        case .countdownDone:
            return "设定的倒计时已结束。"
        }
    }

    @ViewBuilder
    private func actions(_ p: Palette) -> some View {
        switch alert {
        case .eyeCare:
            if eyeResting {
                HStack(spacing: 8) {
                    Spacer()
                    PlainButton(title: "提前结束") {
                        timers.stop()
                        timers.skipEyeCare()
                        onDismiss()
                    }
                }
            } else {
                HStack(spacing: 8) {
                    primaryButton("开始远眺 (20s)", tint: Color(hex: 0x0A84FF)) {
                        onCancelAutoDismiss()
                        eyeResting = true
                        timers.startEyeRest(seconds: 20)
                    }
                    PlainButton(title: "推迟 5 分") {
                        timers.snoozeEyeCare(minutes: 5)
                        onDismiss()
                    }
                    PlainButton(title: "跳过") {
                        timers.skipEyeCare()
                        onDismiss()
                    }
                }
            }
        case .sedentary:
            HStack(spacing: 8) {
                primaryButton("活动一下", tint: Color(hex: 0x0A84FF)) {
                    timers.skipSedentary()
                    onDismiss()
                }
                PlainButton(title: "推迟 5 分") {
                    timers.snoozeSedentary(minutes: 5)
                    onDismiss()
                }
                PlainButton(title: "跳过") {
                    timers.skipSedentary()
                    onDismiss()
                }
            }
        case .pomodoroFocusDone(let breakMin):
            HStack(spacing: 8) {
                primaryButton("休息 \(breakMin) 分钟", tint: Color(hex: 0x30D158)) {
                    timers.startPomodoroBreak()
                    onDismiss()
                }
                PlainButton(title: "+5 分") {
                    timers.startPomodoroExtra(minutes: 5, breakMinutes: breakMin)
                    onDismiss()
                }
                PlainButton(title: "结束") {
                    onDismiss()
                }
            }
        case .pomodoroBreakDone:
            HStack(spacing: 8) {
                primaryButton("开始下一轮", tint: Color(hex: 0x0A84FF)) {
                    timers.startPomodoro()
                    onDismiss()
                }
                PlainButton(title: "结束") {
                    onDismiss()
                }
            }
        case .countdownDone:
            HStack(spacing: 8) {
                primaryButton("再加 5 分", tint: Color(hex: 0xFF9F0A)) {
                    timers.startCountdown(minutes: 5)
                    onDismiss()
                }
                PlainButton(title: "知道了") {
                    onDismiss()
                }
            }
        }
    }

    private func primaryButton(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint))
        }
        .buttonStyle(.plain)
    }
}
