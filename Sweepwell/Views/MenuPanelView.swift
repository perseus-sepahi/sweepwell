import SwiftUI
import AppKit
import SweepwellKit

/// The panel behind the menu bar broom, in the language of Control Center: no container,
/// just separate pieces of Liquid Glass on a four-column grid. A load strip whose CPU, GPU
/// and Temp readings each drop down into their details, capsules for the other vitals,
/// circles for one-tap chores, and full-width modules for the status, the glass dial and
/// anything that opens up.
struct MenuPanelView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    /// Closes the panel; every action that leaves for a window calls it first.
    var dismiss: () -> Void = {}
    /// The content changed size; the hosting panel resizes itself to match.
    var sizeChanged: (CGSize) -> Void = { _ in }

    /// Which chore has its row open under the grid.
    @State private var tray: Tray?
    enum Tray { case awake, trash }
    @Namespace private var glassSpace

    var body: some View {
        let alerts = app.alerts
        // The container lets modules morph as they open and close. Its spacing is smaller than
        // the gaps, so neighbouring modules stay visibly separate instead of melting together.
        GlassEffectContainer(spacing: PanelGrid.gap / 3) {
            VStack(spacing: PanelGrid.gap) {
                statusModule(alerts)
                LoadModule(expanded: app.expandedVital) { toggle($0) }
                detailIfExpanded(in: LoadModule.vitals)
                HStack(spacing: PanelGrid.gap) {
                    vitalCapsule(.disk)
                    vitalCapsule(.memory)
                }
                detailIfExpanded(in: [.disk, .memory])
                HStack(spacing: PanelGrid.gap) {
                    vitalCapsule(.network)
                    awakeCircle
                    CircleModule(symbol: "eject.fill", help: app.volumes.isEmpty ? "Nothing to eject" : "Eject all \(app.volumes.count) mounted volumes",
                                 caption: app.volumes.isEmpty ? "None" : "\(app.volumes.count) mounted",
                                 disabled: app.volumes.isEmpty) { tray = nil; app.ejectAll() }
                }
                if tray == .awake { awakeTray.morphing("tray-awake", in: glassSpace) }
                detailIfExpanded(in: [.network])
                HStack(spacing: PanelGrid.gap) {
                    CircleModule(symbol: "trash.fill", help: trashHelp, caption: trashCaption, active: tray == .trash, tint: Color.danger,
                                 disabled: app.trash.size == 0 || app.trash.phase == .emptying) {
                        tray = tray == .trash ? nil : .trash
                    }
                    CircleModule(symbol: "sparkles", help: "Smart Scan: opens Sweepwell and looks for junk", caption: "Scan") {
                        show(.overview, scan: true)
                    }
                    if app.snapshot.batteryLevel != nil { vitalCapsule(.battery) } else { uptimeCapsule }
                }
                if tray == .trash { trashTray.morphing("tray-trash", in: glassSpace) }
                detailIfExpanded(in: [.battery])
                // A setting, not a reading: it steps aside while a detail is open, which keeps
                // the tallest panel on screen at larger scales.
                if app.expandedVital == nil { GlassDialModule() }
                if let message = app.panelMessage {
                    WideModule {
                        Label(message, systemImage: "info.circle").font(.panel(size: 11))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack(spacing: PanelGrid.gap) {
                    CircleModule(symbol: "gearshape.fill", help: "Settings", caption: "Settings") { registerOpeners(); dismiss(); AppDelegate.showSettings() }
                    CircleModule(symbol: "power", help: "Quit Sweepwell", caption: "Quit") { NSApp.terminate(nil) }
                    ledgerModule
                }
            }
            .animation(.spring(duration: 0.35), value: app.expandedVital)
            .animation(.spring(duration: 0.35), value: tray)
        }
        .frame(width: PanelGrid.width)
        .padding(pt(14))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sizeChanged($0) }
        .onChange(of: app.panelVisible) { _, visible in
            if !visible { tray = nil; return }
            registerOpeners()
            // UI check: open a chore's row as the panel appears.
            switch ProcessInfo.processInfo.environment["SWEEPWELL_PANEL_TRAY"] {
            case "trash": tray = .trash
            case "awake": tray = .awake
            default: break
            }
        }
    }

    // MARK: Status

    /// The one full-width module up top: how things are, in words, and anything worth a look.
    private func statusModule(_ alerts: [PanelAlert]) -> some View {
        let s = app.snapshot
        let worst = alerts.first?.severity
        let headline = switch worst {
        case nil: "All clear"
        case .urgent?: "Needs a look"
        default: "Worth a glance"
        }
        // The model name is long ("MacBook Pro (16-inch, 2024)") and never changes, so it
        // lives in the tooltip and the line keeps what moves.
        var facts = ["Up \(Format.uptime(s.uptime))"]
        if let watts = s.power.systemWatts { facts.append("drawing \(Int(watts.rounded())) W") }
        if s.thermalState == .serious || s.thermalState == .critical { facts.append("throttling") }

        let shownAlerts = app.expandedVital == nil ? 3 : 1
        return WideModule {
            VStack(alignment: .leading, spacing: pt(10)) {
                HStack(spacing: pt(10)) {
                    IconDisc(symbol: worst == nil ? "checkmark" : "exclamationmark",
                             color: worst?.color ?? Module.overview.accent, on: true, size: pt(38))
                    VStack(alignment: .leading, spacing: pt(1)) {
                        Text(headline).font(.panel(size: 15, weight: .semibold))
                        Text(facts.joined(separator: " · "))
                            .font(.panel(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .help(([MacModel.name] + facts).joined(separator: " · "))
                ForEach(alerts.prefix(shownAlerts)) { alert in
                    HStack(alignment: .center, spacing: pt(8)) {
                        Image(systemName: alert.symbol).font(.panel(size: 11, weight: .semibold))
                            .foregroundStyle(alert.severity.color).frame(width: pt(18))
                        VStack(alignment: .leading, spacing: pt(1)) {
                            Text(alert.title).font(.panel(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                            Text(alert.detail).font(.panel(size: 10.5)).foregroundStyle(.secondary)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: pt(4))
                        if let action = alert.action {
                            Button(action.title) { perform(action) }
                                .buttonStyle(.plain).focusable(false)
                                .font(.panel(size: 11, weight: .semibold))
                                .padding(.horizontal, pt(10)).padding(.vertical, pt(4))
                                .background(Color.quietButton, in: Capsule())
                                .fixedSize()
                        }
                    }
                    .help(alert.title + "\n" + alert.detail)
                }
                if alerts.count > shownAlerts {
                    Text("+\(alerts.count - shownAlerts) more").font(.panel(size: 11)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private func perform(_ action: PanelAlert.Action) {
        switch action {
        case .quit(let running): running.terminate()
        case .expand(let vital): app.expandedVital = vital
        case .open(let module, let scan): show(module, scan: scan)
        }
    }

    // MARK: Vitals

    private func vitalCapsule(_ vital: Vital) -> some View {
        let s = app.snapshot
        let (title, subtitle) = Self.summary(vital, s, top: vital.top(app.appUsage, limit: 1).first)
        return CapsuleModule(symbol: vital.symbol, color: vital.module.accent, title: title, subtitle: subtitle,
                             expanded: app.expandedVital == vital, graph: graph(vital, s)) { toggle(vital) }
            .help(fullCaption(vital, s) + "\nClick to see what is using it.")
    }

    /// The vital's live graph or bar, as in the vitals list.
    private func graph(_ vital: Vital, _ s: SystemSnapshot) -> AnyView {
        switch vital {
        // A level, not a history: the line needs a minute of samples before it says anything,
        // and the panel is usually open for seconds.
        // Filled by RAM in use, colored by pressure: full RAM is normal, high pressure is not.
        case .memory: AnyView(LevelBar(value: s.memoryFraction, color: LoadLevel.memory(s.memoryPressure).color).frame(maxHeight: .infinity))
        case .network: AnyView(Sparkline(values: app.networkHistory.map(\.down), color: Module.overview.accent, ceiling: nil))
        case .disk: AnyView(DiskBar(snapshot: s).frame(height: pt(5)).frame(maxHeight: .infinity))
        case .battery: AnyView(MeterBar(value: s.batteryLevel ?? 0, colors: vital.module.colors).frame(maxHeight: .infinity))
        case .processor: AnyView(Sparkline(values: app.cpuHistory, color: vital.module.colors[1], ceiling: 1))
        case .graphics: AnyView(Sparkline(values: app.gpuHistory, color: vital.module.colors[1], ceiling: 1))
        case .temperature: AnyView(Sparkline(values: app.temperatureHistory, color: vital.module.colors[1], ceiling: 1))
        case .fans: AnyView(Sparkline(values: app.fanHistory, color: vital.module.colors[1], ceiling: 1))
        }
    }

    /// Everything the vital's row used to say on one line, led by its biggest consumer.
    private func fullCaption(_ vital: Vital, _ s: SystemSnapshot) -> String {
        let top = vital.top(app.appUsage, limit: 1).first
        func lead(_ tail: [String]) -> String {
            ((top.map { ["\($0.name) \(vital.describe($0))"] } ?? []) + tail).joined(separator: " · ")
        }
        switch vital {
        case .processor:
            return lead([s.cpuTemperature.map { "\(Int($0.rounded())) °C" }, s.loadAverage.first.map { String(format: "load %.1f", $0) }].compactMap { $0 })
        case .graphics:
            return lead([s.gpuUsage.map { "\(Int(($0 * 100).rounded()))% busy" } ?? "Not reported"])
        case .temperature:
            return s.cpuTemperature.map { "Chip \(Int($0.rounded())) °C" } ?? "Not reported"
        case .fans:
            return s.fans.isEmpty ? "No fans" : s.fans.map { "\(FanText.rpm($0.rpm)) of \(FanText.rpm($0.maximum)) rpm" }.joined(separator: " · ")
        case .memory:
            var tail = ["\(Format.memory(s.memoryUsed)) of \(Format.memory(s.memoryTotal)) in use"]
            if let swap = s.swap, swap.used > 256 << 20 { tail.append("\(Format.memory(swap.used)) swap") }
            return lead(tail)
        case .disk:
            var parts = ["\(Format.bytes(s.diskAvailable)) free of \(Format.bytes(s.diskTotal))"]
            if s.diskPurgeable > 256 << 20 { parts.append("\(Format.bytes(s.diskPurgeable)) purgeable") }
            if !app.volumes.isEmpty { parts.append("\(app.volumes.count) mounted") }
            return parts.joined(separator: " · ")
        case .battery:
            let p = s.power
            var parts: [String] = []
            if p.charging { parts.append(p.minutesRemaining.map { "full in \(VitalDuration.text($0))" } ?? "Charging") }
            else if p.onAdapter { parts.append("On power adapter") }
            else { parts.append(p.minutesRemaining.map { "\(VitalDuration.text($0)) left" } ?? "On battery") }
            if let watts = p.systemWatts { parts.append(String(format: "Mac draws %.1f W", watts)) }
            return parts.joined(separator: " · ")
        case .network:
            var parts = ["↓ \(Vital.rate(s.networkIn))", "↑ \(Vital.rate(s.networkOut))"]
            if let link = s.link { parts.insert(link.kind.rawValue, at: 0); if link.vpnActive { parts.insert("VPN on", at: 1) } }
            else { parts.insert("Offline", at: 0) }
            return parts.joined(separator: " · ")
        }
    }

    private var uptimeCapsule: some View {
        CapsuleModule(symbol: "clock.fill", color: Module.maintenance.accent, title: "Uptime",
                      subtitle: Format.uptime(app.snapshot.uptime), expanded: false) {}
    }

    /// The two lines a vital shows in its capsule.
    static func summary(_ vital: Vital, _ s: SystemSnapshot, top: AppUsage?) -> (String, String) {
        switch vital {
        case .disk:
            var tail = "of \(Format.bytes(s.diskTotal))"
            if s.diskPurgeable > 1 << 30 { tail = "\(Format.bytes(s.diskPurgeable)) purgeable" }
            return ("\(Format.bytes(s.diskAvailable)) free", tail)
        case .memory:
            let detail = top.map { "\($0.name) \(Format.memory($0.memory))" }
                ?? "\(Format.memory(s.memoryUsed)) of \(Format.memory(s.memoryTotal))"
            return ("Memory \(Int((s.memoryFraction * 100).rounded()))%", detail)
        case .network:
            let link = s.link.map { $0.vpnActive ? "VPN" : $0.kind.rawValue } ?? "Offline"
            return ("↓ \(Vital.rate(s.networkIn))", "↑ \(Vital.rate(s.networkOut)) · \(link)")
        case .battery:
            let p = s.power
            let level = s.batteryLevel.map { "\(Int(($0 * 100).rounded()))%" } ?? "–"
            var detail = p.charging ? "Charging" : (p.onAdapter ? "Adapter" : (p.minutesRemaining.map { "\(VitalDuration.text($0)) left" } ?? "Battery"))
            if let watts = p.systemWatts { detail += String(format: " · %.0f W", watts) }
            return ("Power \(level)", detail)
        case .processor:
            return ("\(Int((s.cpuUsage * 100).rounded()))%", top.map { "\($0.name) \(vital.describe($0))" } ?? "")
        case .graphics:
            return (s.gpuUsage.map { "\(Int(($0 * 100).rounded()))%" } ?? "–", top.map { "\($0.name) \(vital.describe($0))" } ?? "")
        case .temperature:
            return (s.cpuTemperature.map { "\(Int($0.rounded()))°" } ?? "–", "")
        case .fans:
            return (s.busiestFan.map { FanText.rpm($0.rpm) } ?? "–", s.busiestFan.map { "of \(FanText.rpm($0.maximum)) rpm" } ?? "")
        }
    }

    private func toggle(_ vital: Vital) {
        app.expandedVital = app.expandedVital == vital ? nil : vital
    }

    /// The opened-up vital, as a full-width module right under its row.
    @ViewBuilder private func detailIfExpanded(in row: [Vital]) -> some View {
        if let vital = app.expandedVital, row.contains(vital) {
            WideModule {
                VStack(alignment: .leading, spacing: pt(8)) {
                    HStack {
                        Image(systemName: vital.symbol).foregroundStyle(vital.module.gradient)
                        Text(vital.title).font(.panel(size: 13, weight: .semibold))
                        Spacer()
                        Button { app.expandedVital = nil } label: {
                            Image(systemName: "xmark").font(.panel(size: 9, weight: .bold))
                                .frame(width: pt(20), height: pt(20)).background(Color.quietButton, in: Circle())
                        }
                        .buttonStyle(.plain).focusable(false).help("Close")
                    }
                    VitalDetail(vital: vital) { show($0, scan: false) }
                }
            }
            .morphing("detail-\(vital.rawValue)", in: glassSpace)
        }
    }

    // MARK: Chores

    private var awakeCircle: some View {
        let awake = app.keepAwake
        _ = app.keepAwakeRevision
        let help: String = {
            guard awake.isActive else { return "Keep Awake: stop this Mac from sleeping" }
            guard let end = awake.endsAt else { return "Awake until you turn it off. Click to stop." }
            return "Awake for \(VitalDuration.text(max(1, Int(end.timeIntervalSinceNow / 60)))) more. Click to stop."
        }()
        let caption: String = {
            guard awake.isActive else { return "No sleep" }
            guard let end = awake.endsAt else { return "Awake ∞" }
            return VitalDuration.text(max(1, Int(end.timeIntervalSinceNow / 60)))
        }()
        return CircleModule(symbol: awake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer", help: help, caption: caption,
                            active: awake.isActive || tray == .awake, tint: Module.startup.colors[0]) {
            if awake.isActive { app.toggleKeepAwake(for: nil); tray = nil } else { tray = tray == .awake ? nil : .awake }
        }
    }

    private var awakeTray: some View {
        WideModule(shape: .capsule) {
            HStack(spacing: pt(6)) {
                Text("Stay awake for").font(.panel(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                ForEach([("30 m", 1800.0), ("1 h", 3600.0), ("3 h", 10_800.0)], id: \.0) { label, seconds in
                    trayButton(label) { app.toggleKeepAwake(for: seconds); tray = nil }
                }
                trayButton("∞") { app.toggleKeepAwake(for: nil); tray = nil }.help("Until you turn it off or quit Sweepwell")
            }
        }
    }

    private var trashTray: some View {
        WideModule {
            HStack(spacing: pt(8)) {
                VStack(alignment: .leading, spacing: pt(0)) {
                    Text(trashQuestion).font(.panel(size: 12, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("This can't be undone").font(.panel(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                trayButton("Cancel") { tray = nil }
                trayButton("Empty", prominent: true) { app.emptyTrash(); tray = nil }
            }
        }
    }

    private var trashCaption: String {
        if let size = app.trash.size { return size == 0 ? "Empty" : Format.bytes(size) }
        return "Trash"
    }

    private var trashHelp: String {
        if let size = app.trash.size { return size == 0 ? "The Trash is empty" : "Empty Trash (\(Format.bytes(size)))" }
        return "Empty Trash"
    }

    private var trashQuestion: String {
        if let size = app.trash.size, let items = app.trash.items {
            return "Delete \(items) item\(items == 1 ? "" : "s") (\(Format.bytes(size))) for good?"
        }
        return "Delete everything in the Trash for good?"
    }

    private func trayButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain).focusable(false)
            .font(.panel(size: 12, weight: .semibold))
            .padding(.horizontal, pt(12)).padding(.vertical, pt(6))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(prominent ? AnyShapeStyle(Color.danger) : AnyShapeStyle(Color.quietButton), in: Capsule())
    }

    // MARK: Ledger

    private var ledgerModule: some View {
        let ledger = app.ledger
        let since = ledger.since.map { $0.formatted(.dateTime.month(.abbreviated).day()) }
        // Opens the main window; doubles as the running total of what has been swept.
        return CapsuleModule(symbol: "BroomGlyph", isAsset: true, color: Module.overview.accent,
                             title: "Open Sweepwell",
                             subtitle: ledger.sweeps == 0 ? "Nothing swept yet"
                                : "\(Format.bytes(ledger.bytes)) since \(since ?? "")" + (ledger.last.map { ", last \($0.formatted(.relative(presentation: .named)))" } ?? ""),
                             expanded: false) { show(app.selection, scan: false) }
            .help(ledger.last.map { "Last sweep \($0.formatted(.relative(presentation: .named)))" } ?? "Open the Sweepwell window")
    }

    // MARK: Helpers

    /// The panel always exists, unlike the main window (which macOS may never build when it
    /// starts Sweepwell at login), so its own window actions are the reliable ones.
    private func registerOpeners() {
        AppDelegate.panelOpenMainWindow = { openWindow(id: "main") }
        AppDelegate.panelOpenSettings = { openSettings() }
    }

    private func show(_ module: Module, scan: Bool) {
        app.selection = module
        registerOpeners()
        dismiss()
        AppDelegate.showMainWindow()
        if scan { app.startScan(for: module) }
    }
}

// MARK: - Grid and modules

/// Control Center's grid: square units with even gaps. Every size in the panel is multiplied
/// by `scale`, which grows when the display is set to a "More Space" resolution, so the panel
/// keeps the physical size it has at the display's default resolution.
enum PanelGrid {
    /// Set by the status item before the panel is built; the panel is rebuilt when it changes.
    nonisolated(unsafe) static var scale: CGFloat = 1
    static var unit: CGFloat { 74 * scale }
    static var gap: CGFloat { 12 * scale }
    static var width: CGFloat { unit * 4 + gap * 3 }
    static var double: CGFloat { unit * 2 + gap }
}

/// A length in the panel, scaled with it.
private func pt(_ value: CGFloat) -> CGFloat { value * PanelGrid.scale }

extension Font {
    /// The panel's type: a fixed point size, scaled with the panel.
    static func panel(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * PanelGrid.scale, weight: weight, design: design)
    }
}

/// How much bigger the panel draws on a display set above its default resolution.
enum PanelScale {
    /// 1 at the default resolution; 2056 points on a 16-inch MacBook Pro (default 1728) is 1.19.
    @MainActor static func factor(for screen: NSScreen?) -> CGFloat {
        if let forced = ProcessInfo.processInfo.environment["SWEEPWELL_PANEL_SCALE"].flatMap(Double.init) { return CGFloat(forced) }
        guard let screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return 1 }
        let points = screen.frame.width
        var reference: CGFloat?
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        if let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode],
           // kDisplayModeDefaultFlag: the mode macOS calls "Default" in Displays settings.
           let standard = modes.first(where: { $0.ioFlags & 0x4 != 0 }), standard.width > 0 {
            reference = CGFloat(standard.width)
        } else {
            // No default reported: aim for about 110 points per physical inch.
            let millimetres = CGDisplayScreenSize(id).width
            if millimetres > 0 { reference = millimetres / 25.4 * 110 }
        }
        guard let reference else { return 1 }
        // The tallest panel (Memory open, with its confirmation row) is about 1080 points at
        // scale 1; it has to fit under the menu bar whatever the scale.
        // The panel floats above the Dock, so only the menu bar takes away from the height.
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let fitsScreen = (screen.frame.height - menuBar - 16) / 1080
        let factor = max(1, min(1.4, points / reference, fitsScreen))
        return (factor * 100).rounded(.down) / 100
    }
}

enum VitalDuration {
    static func text(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) m" : "\(minutes) m"
    }
}

/// One piece of panel glass. The dial lays a thin tint inside it: more glass, less tint.
private struct GlassModule<S: Shape>: ViewModifier {
    @AppStorage(Preferences.glassKey) private var dial = Glassiness.default
    let shape: S
    var interactive = false
    var tint: Color?

    func body(content: Content) -> some View {
        content
            .background(Color.panelSolid.opacity(max(0, 1 - dial * 1.25) * 0.7), in: shape)
            .glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
    }
}

private extension View {
    func glassModule<S: Shape>(_ shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassModule(shape: shape, interactive: interactive, tint: tint))
    }

    func morphing(_ id: String, in space: Namespace.ID) -> some View {
        glassEffectID(id, in: space).glassEffectTransition(.matchedGeometry)
    }
}

/// A two-unit capsule: badge, title, one line of detail. Tapping it opens the vital.
private struct CapsuleModule: View {
    let symbol: String
    var isAsset = false
    let color: Color
    let title: String
    let subtitle: String
    let expanded: Bool
    var compact = false
    /// The vital's graph or bar, under its two lines of text.
    var graph: AnyView? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: pt(8)) {
                IconDisc(symbol: symbol, isAsset: isAsset, color: color, size: pt(compact ? 32 : 36))
                VStack(alignment: .leading, spacing: pt(1)) {
                    Text(title).font(.panel(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    Text(subtitle).font(.panel(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    if let graph { graph.frame(height: pt(10)).padding(.top, pt(3)) }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, pt(11)).padding(.trailing, pt(10))
            .frame(width: PanelGrid.double, height: PanelGrid.unit)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false)
        .glassModule(Capsule(), interactive: true, tint: expanded ? color.opacity(0.35) : nil)
    }
}

/// A one-unit circle: a single chore. Filled white while it is on, like a Control Center toggle.
private struct CircleModule: View {
    let symbol: String
    let help: String
    /// A word or two under the icon: what the chore does, or its state.
    var caption: String? = nil
    var active = false
    var tint: Color = .primary
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: pt(3)) {
                Image(systemName: symbol).font(.panel(size: caption == nil ? 20 : 17, weight: .medium))
                if let caption {
                    Text(caption).font(.panel(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, pt(8))
                }
            }
                .foregroundStyle(active ? AnyShapeStyle(tint == .primary ? Color.black : tint) : AnyShapeStyle(.primary))
                .frame(width: PanelGrid.unit, height: PanelGrid.unit)
                .background(active ? AnyShapeStyle(.white) : AnyShapeStyle(.clear), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain).focusable(false)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .glassModule(Circle(), interactive: !disabled)
        .help(help)
    }
}

/// A four-unit-wide module: status, trays, details, the glass dial.
private struct WideModule<Content: View>: View {
    enum Shape { case rounded, capsule }
    var shape: Shape = .rounded
    @ViewBuilder var content: Content

    var body: some View {
        let padded = content
            .padding(.horizontal, pt(shape == .capsule ? 18 : 16))
            .padding(.vertical, pt(shape == .capsule ? 10 : 14))
            .frame(width: PanelGrid.width, alignment: .leading)
        switch shape {
        case .rounded: padded.glassModule(RoundedRectangle(cornerRadius: pt(30), style: .continuous))
        case .capsule: padded.glassModule(Capsule())
        }
    }
}

/// Processor, graphics and temperature side by side, each coloured by how hard it is working
/// (green, yellow, orange, red). Each one drops down into its details below the strip. Memory
/// has its own capsule, with its own drop-down, so it is not repeated here.
private struct LoadModule: View {
    @Environment(AppModel.self) private var app
    static let vitals: [Vital] = [.processor, .graphics, .temperature, .fans]
    let expanded: Vital?
    let toggle: (Vital) -> Void

    var body: some View {
        let s = app.snapshot
        // The fan reads "5,210 / 5,777", twice as long as "34%", so it gets a wider slot. The
        // strip's inner width is the module's less its padding (16 a side, reclaimed by 6) and gaps.
        let slot = (PanelGrid.width - pt(20) - pt(6) * CGFloat(s.busiestFan == nil ? 2 : 3)) / (s.busiestFan == nil ? 3 : 4.6)
        WideModule {
            HStack(spacing: pt(6)) {
                cell(.processor, "CPU", value: s.cpuUsage, text: percent(s.cpuUsage), level: .usage(s.cpuUsage))
                if let gpu = s.gpuUsage {
                    cell(.graphics, "GPU", value: gpu, text: percent(gpu), level: .usage(gpu))
                } else {
                    cell(.graphics, "GPU", value: 0, text: "–", level: nil)
                }
                if let t = s.cpuTemperature {
                    // The bar spans 30–105 °C, the range a Mac actually lives in.
                    cell(.temperature, "Temp", value: (t - 30) / 75, text: "\(Int(t.rounded()))°", level: .temperature(t))
                } else {
                    cell(.temperature, "Temp", value: 0, text: "–", level: nil)
                }
                // Macs without fans (MacBook Air) keep the three-cell strip.
                if let fan = s.busiestFan {
                    cell(.fans, "Fan", value: fan.fraction, text: fan.isSpinning ? FanText.rpm(fan.rpm) : "Off",
                         level: fan.isSpinning ? .usage(fan.fraction) : nil, suffix: " / \(FanText.rpm(fan.maximum))", width: slot * 1.6)
                }
            }
            .padding(.horizontal, pt(-6))
        }
        .help(help(s))
    }

    private func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    private func cell(_ vital: Vital, _ title: String, value: Double, text: String, level: LoadLevel?, suffix: String? = nil, width: CGFloat? = nil) -> some View {
        let color = level?.color ?? .secondary
        let open = expanded == vital
        return Button { toggle(vital) } label: {
            VStack(alignment: .leading, spacing: pt(4)) {
                HStack(spacing: pt(4)) {
                    Text(title).font(.panel(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.panel(size: 9, weight: .bold))
                        .foregroundStyle(open ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                // The suffix (a fan's top speed) sits small after the reading, on its baseline.
                let reading = Text(text).font(.panel(size: 17, weight: .bold, design: .rounded)).foregroundStyle(color)
                let tail = Text(suffix ?? "").font(.panel(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                Text("\(reading)\(tail)")
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.track)
                        Capsule().fill(color).frame(width: max(4, proxy.size.width * min(1, max(0, value))))
                            .opacity(level == nil ? 0 : 1)
                    }
                }
                .frame(height: pt(5))
            }
            .padding(.horizontal, pt(8)).padding(.vertical, pt(6))
            .frame(maxWidth: width ?? .infinity, alignment: .leading)
            .frame(width: width)
            .background(open ? AnyShapeStyle(Color.quietButton) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: pt(14), style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: pt(14), style: .continuous))
        }
        .buttonStyle(.plain).focusable(false)
        .help(open ? "Hide \(vital.title.lowercased()) details" : "Show \(vital.title.lowercased()) details and what is using it")
    }

    private func help(_ s: SystemSnapshot) -> String {
        var lines = ["Green: calm · Yellow: busy · Orange: heavy · Red: maxed out",
                     "CPU and GPU: share of the processor and graphics in use",
                     "Click one for its details"]
        lines.append(s.cpuTemperature == nil ? "Temperature: not reported on this Mac" : "Temp: hottest sensor on the chip")
        if s.gpuUsage == nil { lines.append("GPU: not reported on this Mac") }
        if let fan = s.busiestFan { lines.append("Fan: rpm now / the most it can spin, for the busiest fan (\(FanText.rpm(fan.maximum)))") }
        return lines.joined(separator: "\n")
    }
}

/// The glass dial, styled like Control Center's Display slider.
private struct GlassDialModule: View {
    @AppStorage(Preferences.glassKey) private var dial = Glassiness.default

    var body: some View {
        WideModule {
            VStack(alignment: .leading, spacing: pt(8)) {
                HStack {
                    Text("Glass").font(.panel(size: 13, weight: .semibold))
                    Spacer()
                    Text(Glassiness.label(dial)).font(.panel(size: 11)).foregroundStyle(.secondary)
                }
                HStack(spacing: pt(10)) {
                    Image(systemName: "square.fill").font(.panel(size: 11)).foregroundStyle(.secondary)
                    Slider(value: $dial, in: 0...1).controlSize(.small).tint(.white)
                    Image(systemName: "square.dashed").font(.panel(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// What opens under a vital: the facts behind the number, then the apps behind it.
private struct VitalDetail: View {
    @Environment(AppModel.self) private var app
    let vital: Vital
    let openModule: (Module) -> Void

    var body: some View {
        let s = app.snapshot
        VStack(alignment: .leading, spacing: pt(10)) {
            switch vital {
            case .processor:
                history(app.cpuHistory, now: "\(Int((s.cpuUsage * 100).rounded()))%")
                CoreBars(cores: s.cpuCores)
            case .graphics:
                history(app.gpuHistory, now: s.gpuUsage.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
            case .temperature:
                TemperatureList(readings: s.temperatures)
            case .fans:
                history(app.fanHistory, now: s.busiestFan.map { $0.isSpinning ? FanText.rpm($0.rpm) : "Off" } ?? "–")
                FanList(fans: s.fans)
            default:
                EmptyView()
            }
            Grid(alignment: .leading, horizontalSpacing: pt(12), verticalSpacing: pt(4)) {
                ForEach(facts(s), id: \.0) { label, value in
                    GridRow {
                        Text(label).foregroundStyle(.secondary)
                        Text(value).monospacedDigit().textSelection(.enabled)
                    }
                }
            }
            .font(.panel(size: 11))

            if vital == .disk, !app.volumes.isEmpty { volumes }
            if vital == .memory { MemoryActions() }

            Text(vital.rankingLabel.uppercased()).font(.panel(size: 9, weight: .semibold)).kerning(0.6).foregroundStyle(.tertiary)
            let rows = vital.top(app.appUsage, limit: UsageRow.slots)
            let peak = rows.first.map(vital.value) ?? 1
            // Always four slots tall. A list that grew and shrank with each sample resized the
            // whole glass panel every two seconds: a visible jump, and a full re-render.
            VStack(spacing: pt(1)) {
                ForEach(rows) { usage in
                    UsageRow(usage: usage, vital: vital, fraction: vital.value(of: usage) / max(peak, 0.0001))
                }
                ForEach(rows.count..<UsageRow.slots, id: \.self) { _ in
                    Color.clear.frame(height: UsageRow.height)
                }
            }
            .overlay(alignment: .topLeading) {
                if rows.isEmpty {
                    Text(app.appUsage.isEmpty ? "Measuring…" : "Nothing right now.").font(.panel(size: 11)).foregroundStyle(.tertiary)
                        .padding(.horizontal, pt(6)).frame(height: UsageRow.height)
                }
            }
            HStack {
                Text(footnote).font(.panel(size: 10)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: pt(8))
                Button(vital == .disk ? "Space Lens" : "Details") { openModule(vital == .disk ? .spaceLens : .startup) }
                    .buttonStyle(.plain).font(.panel(size: 11, weight: .semibold)).foregroundStyle(Module.overview.accent).focusable(false)
            }
        }
    }

    /// The last minute and a half, newest on the right, with the reading now beside it.
    private func history(_ values: [Double], now: String) -> some View {
        HStack(alignment: .bottom, spacing: pt(10)) {
            Sparkline(values: values, color: vital.module.colors[1], ceiling: 1).frame(height: pt(34))
            VStack(alignment: .trailing, spacing: pt(0)) {
                Text(now).font(.panel(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                Text("last 90 s").font(.panel(size: 9)).foregroundStyle(.tertiary)
            }
            .fixedSize()
        }
    }

    private var volumes: some View {
        VStack(spacing: pt(4)) {
            ForEach(app.volumes) { volume in
                HStack(spacing: pt(8)) {
                    Image(systemName: volume.isDiskImage ? "opticaldiscdrive" : "externaldrive").foregroundStyle(.secondary).frame(width: pt(16))
                    Text(volume.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(Format.bytes(volume.available)) free").foregroundStyle(.tertiary).monospacedDigit()
                    Button { app.eject(volume) } label: { Image(systemName: "eject.fill") }
                        .buttonStyle(.plain).foregroundStyle(Module.overview.accent).help("Eject \(volume.name)")
                }
                .font(.panel(size: 11))
            }
        }
    }

    private var footnote: String {
        switch vital {
        case .processor: "Per app, 100% is one core of \(ProcessInfo.processInfo.activeProcessorCount). Helpers count with their app."
        case .graphics: "Share of the GPU's time, from the graphics driver."
        case .temperature: "Heat follows power: these apps work the chip hardest."
        case .fans: "Fans follow heat, and heat follows power: these apps work the chip hardest."
        case .memory: "Real footprint, as Activity Monitor shows it."
        case .disk: "Live reads and writes, not space used."
        case .battery: "Estimated per app; macOS services are not included."
        case .network: "Live traffic. Idle apps are not listed."
        }
    }

    private func facts(_ s: SystemSnapshot) -> [(String, String)] {
        switch vital {
        case .processor:
            var rows: [(String, String)] = [("Chip", CPUTopology.chip)]
            let levels = CPUTopology.levels
            rows.append(("Cores", levels.isEmpty ? "\(CPUTopology.cores)"
                         : "\(CPUTopology.cores): " + levels.map { "\($0.cores) \($0.name)" }.joined(separator: " · ")))
            rows.append(("Apps · System · Idle", [s.cpuUser, s.cpuSystem, max(0, 1 - s.cpuUsage)]
                .map { "\(Int(($0 * 100).rounded()))%" }.joined(separator: " · ")))
            if s.loadAverage.count == 3 { rows.append(("Load 1 · 5 · 15 min", s.loadAverage.map { String(format: "%.1f", $0) }.joined(separator: " · "))) }
            return rows
        case .graphics:
            guard let gpu = s.gpu else { return [("Graphics", "Not reported on this Mac")] }
            var rows: [(String, String)] = []
            if let model = gpu.model { rows.append(("Graphics", model + (gpu.cores.map { " · \($0) cores" } ?? ""))) }
            if let renderer = gpu.renderer, let tiler = gpu.tiler {
                rows.append(("Drawing · Geometry", "\(Int((renderer * 100).rounded()))% · \(Int((tiler * 100).rounded()))%"))
            }
            if let memory = gpu.memoryInUse { rows.append(("Graphics memory", "\(Format.memory(memory)) of shared RAM")) }
            return rows
        case .temperature:
            var rows = [("Thermal state", thermal(s.thermalState))]
            if let t = s.temperatures { rows.append(("Sensors", "\(t.dieSensors) across the processor and graphics")) }
            return rows
        case .fans:
            var rows = [("Thermal state", thermal(s.thermalState))]
            rows.append(("Fans", s.fans.isEmpty ? "None on this Mac" : "\(s.fans.count)"))
            for fan in s.fans {
                rows.append((s.fans.count == 1 ? "Speed range" : "Fan \(fan.index + 1) range",
                             "\(FanText.rpm(fan.minimum))–\(FanText.rpm(fan.maximum)) rpm"))
            }
            return rows
        case .memory:
            // Read by the sampler off the main thread, not here: this runs on every redraw.
            var rows = [("In use", "\(Format.memory(s.memoryUsed)) of \(Format.memory(s.memoryTotal))"),
                        ("Pressure", "\(Int((s.memoryPressure * 100).rounded()))%"),
                        ("Compressed", Format.memory(s.memoryCompressed)),
                        ("Free", Format.memory(s.memoryFree)),
                        ("Cached files", Format.memory(s.memoryCachedFiles))]
            if let swap = s.swap { rows.append(("Swap", "\(Format.memory(swap.used)) of \(Format.memory(swap.total))")) }
            return rows
        case .disk:
            return [("Used", Format.bytes(max(0, s.diskTotal - s.diskAvailable))),
                    ("Purgeable", "\(Format.bytes(s.diskPurgeable)), freed by macOS when needed"),
                    ("Free now", Format.bytes(s.diskFree))]
        case .battery:
            let p = s.power
            var rows: [(String, String)] = []
            if let watts = p.systemWatts { rows.append(("Whole Mac draws", String(format: "%.1f W", watts))) }
            if let adapter = p.adapterWatts, p.onAdapter { rows.append(("Adapter", "\(adapter) W\(p.charging ? ", charging" : ", holding charge")")) }
            if let health = s.batteryHealth { rows.append(("Battery health", "\(Int((health * 100).rounded()))%\(s.batteryCycles.map { " · \($0) cycles" } ?? "")")) }
            if let t = p.batteryTemperature { rows.append(("Battery temperature", String(format: "%.0f °C", t))) }
            return rows
        case .network:
            var rows: [(String, String)] = []
            if let link = s.link {
                rows.append(("Connection", "\(link.kind.rawValue) (\(link.interface))"))
                rows.append(("Address", link.address))
                rows.append(("VPN", link.vpnActive ? "Connected" : "Off"))
            }
            rows.append(("Since startup", "↓ \(Format.bytes(Int64(s.networkTotalIn))) · ↑ \(Format.bytes(Int64(s.networkTotalOut)))"))
            return rows
        }
    }

    private func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot, throttling"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }
}

private struct UsageRow: View {
    let usage: AppUsage
    let vital: Vital
    let fraction: Double
    @State private var hovering = false

    static let slots = 4
    static var height: CGFloat { pt(24) }

    /// Only regular apps get a Quit button: ending a daemon by hand is never the fix.
    private var quittable: NSRunningApplication? {
        guard hovering else { return nil }
        return usage.pids.lazy.compactMap { NSRunningApplication(processIdentifier: $0) }
            .first { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    var body: some View {
        HStack(spacing: pt(8)) {
            if let bundle = usage.bundleURL { FileIcon(url: bundle, size: pt(18)) } else {
                Image(systemName: "gearshape.2.fill").font(.panel(size: 10)).foregroundStyle(.secondary).frame(width: pt(18), height: pt(18))
            }
            Text(usage.name).font(.panel(size: 11)).lineLimit(1).truncationMode(.middle)
            if usage.processCount > 1 {
                Text("\(usage.processCount)").font(.panel(size: 10).monospacedDigit()).foregroundStyle(.tertiary)
                    .help("\(usage.processCount) processes")
            }
            Spacer(minLength: pt(4))
            if let running = quittable {
                Button("Quit") { running.terminate() }.buttonStyle(.plain)
                    .font(.panel(size: 11, weight: .semibold)).foregroundStyle(Color.danger).focusable(false)
            }
            Text(vital.describe(usage)).font(.panel(size: 11).monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, pt(6))
        .frame(height: Self.height)
        .background(alignment: .leading) {
            // The bar sits behind the row, so the list reads as a chart at a glance.
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: pt(6), style: .continuous)
                    .fill(vital.module.colors[0].opacity(0.14))
                    .frame(width: max(4, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .onHover { hovering = $0 }
    }
}

// MARK: - Small pieces

/// Used, purgeable and free space as one bar: purgeable is the part people misread as used.
private struct DiskBar: View {
    let snapshot: SystemSnapshot

    var body: some View {
        let total = Double(max(snapshot.diskTotal, 1))
        let used = Double(max(0, snapshot.diskTotal - snapshot.diskAvailable)) / total
        let purgeable = Double(snapshot.diskPurgeable) / total
        GeometryReader { proxy in
            HStack(spacing: pt(1.5)) {
                Capsule().fill(LinearGradient(colors: Module.spaceLens.colors.reversed(), startPoint: .leading, endPoint: .trailing))
                    .frame(width: proxy.size.width * used)
                if purgeable > 0.002 {
                    Capsule().fill(Module.spaceLens.colors[0].opacity(0.35)).frame(width: max(2, proxy.size.width * purgeable))
                }
                Capsule().fill(Color.track)
            }
        }
    }
}

/// Values change every sample, so nothing here eases between them: an animation per sample
/// means dozens of frames of re-rasterised glass for a bar moving two pixels.
private struct MeterBar: View {
    let value: Double
    let colors: [Color]

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.track)
                .overlay(alignment: .leading) {
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, proxy.size.width * min(1, max(0, value))))
                }
        }
        .frame(height: pt(6))
    }
}

/// One level as a short bar in its traffic-light colour, for the memory capsule.
private struct LevelBar: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.track)
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: max(pt(4), proxy.size.width * min(1, max(0, value))))
                }
        }
        .frame(height: pt(5))
    }
}

private struct Sparkline: View {
    let values: [Double]
    let color: Color
    /// Fixed top of the scale (1 for fractions); nil scales to the data, with a floor so idle
    /// chatter does not look like a spike.
    let ceiling: Double?

    var body: some View {
        Canvas { context, size in
            // A faint baseline across the whole width, so a history that is only seconds old
            // reads as a graph filling in from the right rather than as a stray dot.
            context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(color.opacity(0.22)))
            guard values.count > 1 else { return }
            let peak = ceiling ?? max(values.max() ?? 0, 50_000)
            // Newest sample on the right; the line fills in from the right as history builds.
            let step = size.width / 44
            let start = size.width - CGFloat(values.count - 1) * step
            var line = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(x: start + CGFloat(index) * step,
                                    y: size.height - 1 - CGFloat(min(1, value / max(peak, 0.0001))) * (size.height - 2))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: start, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.32), color.opacity(0)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Free Up RAM and Clear App Caches, inside the Memory module.
private struct MemoryActions: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let task = app.memoryTask
        VStack(alignment: .leading, spacing: pt(8)) {
            HStack(spacing: pt(8)) {
                action("Free Up RAM", symbol: "memorychip", busy: task.phase == .freeingRAM,
                       help: "Drops cached files and inactive memory from RAM with macOS's purge. Asks for your password.") {
                    app.freeUpRAM()
                }
                action("Clear App Caches", symbol: "shippingbox",
                       busy: task.phase == .findingCaches || task.phase == .clearingCaches,
                       help: "Clears the cache folders apps keep in your Library. Running apps are skipped. Frees disk space.") {
                    app.findAppCaches()
                }
            }
            .disabled(task.phase != .idle && task.phase != .confirmCaches)

            if task.phase == .confirmCaches {
                HStack(spacing: pt(8)) {
                    VStack(alignment: .leading, spacing: pt(0)) {
                        Text("Clear \(Format.bytes(task.cachesSize)) from \(task.caches.count) app\(task.caches.count == 1 ? "" : "s")?")
                            .font(.panel(size: 11, weight: .semibold))
                        Text(Preferences.removalMode == .trash ? "Moved to the Trash. Running apps are skipped."
                                                               : "Deleted for good. Running apps are skipped.")
                            .font(.panel(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: pt(4))
                    small("Cancel") { app.cancelMemoryTask() }
                    small("Clear", prominent: true) { app.clearAppCaches() }
                }
            }
            if let result = task.result {
                Label(result, systemImage: "checkmark.circle").font(.panel(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func action(_ title: String, symbol: String, busy: Bool, help: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: pt(6)) {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: symbol) }
                Text(title).lineLimit(1)
            }
            .font(.panel(size: 11, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, pt(7))
            .background(Color.quietButton, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false).help(help)
    }

    private func small(_ title: String, prominent: Bool = false, run: @escaping () -> Void) -> some View {
        Button(title, action: run)
            .buttonStyle(.plain).focusable(false)
            .font(.panel(size: 11, weight: .semibold))
            .padding(.horizontal, pt(10)).padding(.vertical, pt(5))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(prominent ? AnyShapeStyle(Module.largeFiles.colors[1]) : AnyShapeStyle(Color.quietButton), in: Capsule())
    }
}

/// Every core's load as a thin bar, coloured green to red like the load strip.
private struct CoreBars: View {
    let cores: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: pt(4)) {
            Text("EACH CORE").font(.panel(size: 9, weight: .semibold)).kerning(0.6).foregroundStyle(.tertiary)
            HStack(alignment: .bottom, spacing: pt(3)) {
                if cores.isEmpty {
                    Text("Measuring…").font(.panel(size: 11)).foregroundStyle(.tertiary).frame(height: pt(28))
                }
                ForEach(Array(cores.enumerated()), id: \.offset) { index, load in
                    GeometryReader { proxy in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(Color.track)
                            Capsule().fill(LoadLevel.usage(load).color)
                                .frame(height: max(pt(3), proxy.size.height * min(1, max(0, load))))
                        }
                    }
                    .frame(height: pt(28))
                    .help("Core \(index + 1): \(Int((load * 100).rounded()))%")
                }
            }
        }
    }
}

/// The chip, SSD and battery temperatures, each with a bar over the 30–105 °C a Mac lives in.
private struct TemperatureList: View {
    let readings: ThermalReadings?

    var body: some View {
        VStack(spacing: pt(6)) {
            if let r = readings {
                row("Chip, hottest", r.hottestDie)
                row("Chip, average", r.averageDie)
                if let ssd = r.ssd { row("SSD", ssd) }
                if let battery = r.battery { row("Battery", battery) }
            } else {
                Text("This Mac does not report its temperatures.").font(.panel(size: 11)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row(_ label: String, _ celsius: Double) -> some View {
        let color = LoadLevel.temperature(celsius).color
        return HStack(spacing: pt(10)) {
            Text(label).font(.panel(size: 11)).foregroundStyle(.secondary).frame(width: pt(92), alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(Color.track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: max(pt(4), proxy.size.width * min(1, max(0, (celsius - 30) / 75))))
                    }
            }
            .frame(height: pt(6))
            Text("\(Int(celsius.rounded())) °C").font(.panel(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(color).frame(width: pt(48), alignment: .trailing)
        }
    }
}

enum FanText {
    /// "2,150": whole revolutions per minute, grouped the way the system formats numbers.
    static func rpm(_ value: Double) -> String { Int(value.rounded()).formatted() }
}

/// Each fan's speed now against the fastest it can spin, with a bar over its full range.
private struct FanList: View {
    let fans: [FanReading]

    var body: some View {
        VStack(spacing: pt(6)) {
            if fans.isEmpty {
                Text("This Mac has no fans, or does not report them.").font(.panel(size: 11)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(fans) { fan in
                let color = LoadLevel.usage(fan.fraction).color
                HStack(spacing: pt(10)) {
                    Text(fans.count == 1 ? "Fan" : "Fan \(fan.index + 1)").font(.panel(size: 11)).foregroundStyle(.secondary)
                        .frame(width: pt(44), alignment: .leading)
                    GeometryReader { proxy in
                        Capsule().fill(Color.track)
                            .overlay(alignment: .leading) {
                                Capsule().fill(color).frame(width: max(pt(4), proxy.size.width * fan.fraction))
                                    .opacity(fan.isSpinning ? 1 : 0)
                            }
                    }
                    .frame(height: pt(6))
                    let now = Text(fan.isSpinning ? FanText.rpm(fan.rpm) : "Off").foregroundStyle(fan.isSpinning ? color : .secondary)
                    let top = Text(" / \(FanText.rpm(fan.maximum)) rpm").foregroundStyle(.tertiary)
                    Text("\(now)\(top)")
                        .font(.panel(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .frame(width: pt(112), alignment: .trailing)
                }
            }
        }
    }
}
