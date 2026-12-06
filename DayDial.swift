import SwiftUI

// MARK: - Colors: quiet greys, with amber only for charging and the main accent

enum Palette {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) })
    }
    static let back = pair(0xFFFFFF, 0x19191B)
    static let face = pair(0xF1F1F2, 0x232325)
    static let area = pair(0xCFCFD3, 0x4A4A4E)
    static let chosen = pair(0xE0E0E3, 0x343437)
    static let hairline = pair(0xE3E3E5, 0x2D2D30)
    static let ink = pair(0x171717, 0xEDEDED)
    static let soft = pair(0x525252, 0xA1A1A6)
    static let muted = pair(0x737373, 0x85858B)
    static let amber = pair(0xA86200, 0xE9A23B)
    static let warning = pair(0xB4412C, 0xF0876F)
    // Tints for the panel's badges and states, toned to sit next to the amber.
    static let blue = pair(0x2F6FD6, 0x5B9BF0)
    static let green = pair(0x2E8540, 0x5BC274)
    static let orange = pair(0xC2560F, 0xF08A4B)
    static let pink = pair(0xC23A5B, 0xF0708E)
    static let purple = pair(0x7A4FC4, 0xA987EE)
}

// MARK: - The day, as pieces of a 24-hour dial

struct DialPiece: Equatable {
    enum Kind { case charger, battery, gap }     // gap: asleep, off, or the app wasn't running
    var kind: Kind
    var samples: [Sample]

    static let longestGap = 600.0

    static func make(_ samples: [Sample]) -> [DialPiece] {
        var out: [DialPiece] = []
        var last = Kind.battery
        for (a, b) in zip(samples, samples.dropFirst()) {
            let kind: Kind
            if b.time.timeIntervalSince(a.time) > longestGap {
                kind = .gap
            } else {
                // Older readings don't say, so a rising level means it was charging.
                kind = b.charger.map { $0 ? .charger : .battery } ?? (b.percent > a.percent ? .charger : b.percent < a.percent ? .battery : last)
                last = kind
            }
            if out.last?.kind == kind { out[out.count - 1].samples.append(b) } else { out.append(DialPiece(kind: kind, samples: [a, b])) }
        }
        return out
    }
}

enum Dial {
    /// Position on the dial from 0 to 1, with midnight at the top.
    static func turn(_ date: Date, calendar: Calendar = .current) -> Double {
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        return (Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600) / 24
    }
    /// The reading nearest to a place on the dial, if there is one within 10 minutes.
    static func nearest(_ turn: Double, in samples: [Sample], calendar: Calendar = .current) -> Sample? {
        func away(_ s: Sample) -> Double {
            let d = abs(Dial.turn(s.time, calendar: calendar) - turn)
            return min(d, 1 - d)
        }
        guard let best = samples.min(by: { away($0) < away($1) }), away(best) * 1440 <= 10 else { return nil }
        return best
    }
}

struct DayDial: View {
    let samples: [Sample]
    let percent: Int
    let now: Date
    let limit: Int?                  // only while the charge limit is on
    let readyMinute: Int?
    @State private var pointed: Sample?

    private let inner = 0.19, outer = 0.40   // as a share of the size

    private func point(_ turn: Double, _ radius: Double, _ size: Double) -> CGPoint {
        CGPoint(x: size / 2 + sin(turn * 2 * .pi) * radius * size, y: size / 2 - cos(turn * 2 * .pi) * radius * size)
    }
    private func radius(_ percent: Double) -> Double { inner + (outer - inner) * min(100, max(0, percent)) / 100 }

    /// Whole-percent readings make tiny steps. Averaging neighbours draws the line as one smooth stroke.
    static func smooth(_ levels: [Double]) -> [Double] {
        levels.indices.map { i in
            let reach = min(5, i, levels.count - 1 - i)      // the ends stay exact, so pieces still join up
            let part = levels[(i - reach)...(i + reach)]
            return part.reduce(0, +) / Double(part.count)
        }
    }

    /// Points along a piece, filled in every few minutes so long stretches follow the circle.
    private func curve(_ s: [Sample], _ size: Double) -> [(line: CGPoint, base: CGPoint)] {
        var out: [(CGPoint, CGPoint)] = []
        let levels = DayDial.smooth(s.map { Double($0.percent) })
        for i in s.indices.dropLast() {
            let a = s[i], length = s[i + 1].time.timeIntervalSince(a.time), steps = max(1, Int(length / 240))
            for k in 0..<steps {
                let f = Double(k) / Double(steps), t = Dial.turn(a.time + length * f)
                out.append((point(t, radius(levels[i] + (levels[i + 1] - levels[i]) * f), size), point(t, inner, size)))
            }
        }
        if let l = s.last { out.append((point(Dial.turn(l.time), radius(Double(l.percent)), size), point(Dial.turn(l.time), inner, size))) }
        return out
    }
    private func line(_ a: CGPoint, _ b: CGPoint) -> Path { Path { $0.move(to: a); $0.addLine(to: b) } }

    private func draw(_ c: GraphicsContext, _ size: Double) {
        let k = max(1, size / 268)
        func circle(_ r: Double) -> Path {
            Path(ellipseIn: CGRect(x: (0.5 - r) * size, y: (0.5 - r) * size, width: r * 2 * size, height: r * 2 * size))
        }
        c.fill(circle(outer), with: .color(Palette.face))

        let pieces = DialPiece.make(samples + [Sample(time: now, percent: percent)])
        let curves = pieces.map { ($0.kind, curve($0.samples, size)) }
        func area(_ pts: [(line: CGPoint, base: CGPoint)]) -> Path {
            var p = Path()
            p.addLines(pts.map(\.line) + pts.map(\.base).reversed())
            p.closeSubpath()
            return p
        }
        // Stretches with no readings get a faint fill, so the day reads as one piece instead of cut-out slices.
        for (kind, pts) in curves where kind == .gap { c.fill(area(pts), with: .color(Palette.area.opacity(0.3))) }
        // One shape for each unbroken stretch, so no seams show where charging starts or stops.
        for run in curves.split(whereSeparator: { $0.0 == .gap }) { c.fill(area(run.flatMap { $0.1 }), with: .color(Palette.area)) }
        c.fill(circle(inner), with: .color(Palette.back))
        if let limit {
            c.stroke(circle(radius(Double(limit))), with: .color(Palette.soft), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
        }
        for (kind, pts) in curves {
            var p = Path()
            p.addLines(pts.map(\.line))
            switch kind {
            case .gap: c.stroke(p, with: .color(Palette.muted), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 4]))
            case .charger: c.stroke(p, with: .color(Palette.amber), style: StrokeStyle(lineWidth: 3 * k, lineCap: .round, lineJoin: .round))
            case .battery: c.stroke(p, with: .color(Palette.ink), style: StrokeStyle(lineWidth: 3 * k, lineCap: .round, lineJoin: .round))
            }
        }
        for h in 0..<24 {
            let t = Double(h) / 24
            c.stroke(line(point(t, outer + 0.012, size), point(t, outer + (h % 6 == 0 ? 0.036 : 0.024), size)), with: .color(Palette.muted), lineWidth: 1)
            if h % 6 == 0 {
                c.draw(Text("\(h)").font(.system(size: 11 * min(k, 1.2))).foregroundColor(Palette.soft), at: point(t, 0.472, size))
            }
        }
        if let readyMinute {
            let t = Double(readyMinute) / 1440
            c.stroke(line(point(t, outer - 0.03, size), point(t, outer + 0.036, size)), with: .color(Palette.amber), style: StrokeStyle(lineWidth: 5 * k, lineCap: .round))
        }
        let t = Dial.turn(now), tip = point(t, radius(Double(percent)), size)
        c.stroke(line(point(t, inner, size), point(t, outer, size)), with: .color(Palette.ink), lineWidth: 1)
        let dot = Path(ellipseIn: CGRect(x: tip.x - 5 * k, y: tip.y - 5 * k, width: 10 * k, height: 10 * k))
        c.fill(dot, with: .color(percent <= 20 ? Palette.warning : Palette.ink))
        c.stroke(dot, with: .color(Palette.face), lineWidth: 2)
        if let pointed {
            let at = point(Dial.turn(pointed.time), radius(Double(pointed.percent)), size)
            c.stroke(Path(ellipseIn: CGRect(x: at.x - 5 * k, y: at.y - 5 * k, width: 10 * k, height: 10 * k)), with: .color(Palette.ink), lineWidth: 1.5)
        }
    }

    var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            ZStack {
                Canvas { c, _ in draw(c, size) }
                VStack(spacing: 0) {
                    // Kept inside the empty middle, so it never runs into the fill or the dot for "now".
                    Text("\(pointed?.percent ?? percent)%").font(.system(size: 26 * max(1, size / 268), weight: .medium)).monospacedDigit().foregroundStyle(Palette.ink)
                        .lineLimit(1).minimumScaleFactor(0.3).frame(maxWidth: size * 0.3)
                    if let pointed {
                        Text(pointed.time.formatted(date: .omitted, time: .shortened)).font(.system(size: 11 * min(1.2, max(1, size / 268)))).foregroundStyle(Palette.soft)
                    }
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .onContinuousHover { phase in
                guard case .active(let p) = phase else { pointed = nil; return }
                let dx = p.x - size / 2, dy = size / 2 - p.y, r = hypot(dx, dy) / size
                guard r > inner, r < 0.5 else { pointed = nil; return }
                let turn = atan2(dx, dy) / (2 * .pi)
                pointed = Dial.nearest(turn < 0 ? turn + 1 : turn, in: samples)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Battery over the last 24 hours")
        .accessibilityValue("Now \(percent)%" + (limit.map { ", limit \($0)%" } ?? ""))
    }
}

// MARK: - What the panel says

extension Monitor {
    var readyText: String {
        let f = Date.FormatStyle.dateTime.weekday(.abbreviated).hour().minute()
        if let t = readyTarget { return "Charging to 100% for \(t.formatted(f))" + (reading.pluggedIn ? "" : ". Plug in the charger") }
        guard let t = ready.next(after: Date()) else { return "Choose at least one day" }
        return "Ready by \(t.formatted(f))"
    }
    var heatText: String {
        if reading.charging && reading.measured <= HeatGuard.pauseLevel { return (coldPaused ? "Cold" : "Warm") + ", but charging can't be paused below 50%" }
        return coldPaused ? "Resumes when the battery warms to \(Int(coldLimit + HeatGuard.warmBy)) °C" : "Resumes when the battery cools to \(Int(heatResume)) °C"
    }
    /// The one thing worth knowing under the status.
    var note: (text: String, warn: Bool) {
        if let setupError { return (setupError, true) }
        if notApplied { return ("The Mac hasn't accepted the new limit yet", true) }
        if heatPaused { return (heatText, true) }
        if let c = calibration { return (calibrationText(c), false) }
        if case .draining = chargerVerdict { return ("This charger can't keep up right now", true) }
        if hardwareLimit < 0 { return (Self.noControl, false) }
        if !installed { return ("Charge limit isn't set up", false) }
        if !limiterOn { return ("No charge limit", false) }
        if full.active { return ("Charging to 100% once" + (reading.pluggedIn ? "" : ". Plug in the charger"), false) }
        if let over = overLimitText { return (over, false) }
        if ready.on { return (readyText, false) }
        return (sailing ? "Charges again at \(sailLower)%, up to \(Int(limit))%" : "Charge limit \(Int(limit))%", false)
    }
    func calibrationText(_ c: Calibration) -> String {
        switch c.step {
        case .fill: return "Calibrating: charging to 100%" + (reading.pluggedIn ? "" : ". Plug in the charger")
        case .hold: return "Calibrating: keep the charger in until " + (c.since + Calibration.holdFor).formatted(date: .omitted, time: .shortened)
        case .drain: return reading.pluggedIn ? "Calibrating: unplug and use it down to \(Calibration.low)%" : "Calibrating: use it on battery down to \(Calibration.low)%"
        }
    }
    /// Apple silicon Macs, and Intel Macs without the control.
    static let noControl = "Charge limit works on Intel MacBooks. On Apple silicon, use System Settings > Battery"
    /// Why the level is above the limit, when it is.
    var overLimitText: String? {
        let r = reading, l = Int(limit)
        guard limiting, !lifted, !heatPaused, !sailing, r.percent > l else { return nil }
        if !r.pluggedIn { return "Above \(l)% from an earlier charge. It comes down as you use it" }
        return r.percent - l <= ChargeLimit.overshoot ? "A few points over \(l)% is normal on Intel Macs" : "Above \(l)% from an earlier charge. It settles as the Mac uses power"
    }
}

// MARK: - Main panel

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.back)
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(Palette.ink.opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

struct QuietButton: ButtonStyle {
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12)).foregroundStyle(over ? Palette.ink : Palette.soft)
            .padding(.horizontal, 8).frame(minHeight: 28)
            .background(over || configuration.isPressed ? Palette.face : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

/// The one main button, shared by the panel and the dashboard.
struct MainAction: View {
    @ObservedObject var m: Monitor
    @ViewBuilder private var button: some View {
        if m.calibration != nil {
            Button("Stop calibrating") { m.calibration = nil }
        } else if m.hardwareLimit >= 0 {
            if !m.installed {
                Button(m.settingUp ? "Setting up…" : "Set up charge limit…") { m.setup("install") }.disabled(m.settingUp)
            } else if !m.limiterOn {
                Button("Stop charging at \(Int(m.limit))%") { m.limiterOn = true }
            } else if m.full.active {
                Button("Go back to \(Int(m.limit))%") { m.full.active = false }
            } else {
                Button("Charge to 100%") { m.full.start() }
            }
        }
    }
    var body: some View { button.buttonStyle(MainButton()) }
}

struct SmallButton: ButtonStyle {
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
            .padding(.horizontal, 12).frame(minHeight: 28)
            .background(configuration.isPressed ? Palette.area : over ? Palette.chosen.opacity(0.7) : Palette.chosen, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

/// A newer version is out. Download opens the release page; nothing is installed by itself.
struct UpdateNotice: View {
    let release: UpdateCheck.Release
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 18)).foregroundStyle(Palette.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Version \(release.version) is out").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                Text("You have \(UpdateCheck.current)").font(.system(size: 12)).foregroundStyle(Palette.soft)
            }
            .lineLimit(1).fixedSize().layoutPriority(1)
            Spacer(minLength: 8)
            Button("Download") { NSWorkspace.shared.open(release.page) }.buttonStyle(SmallButton()).fixedSize()
        }
        .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 10)
        .background(Palette.face, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }
}

/// A small coloured square with a symbol, used for the tiles and rows in the panel.
struct Badge: View {
    let symbol: String, tint: Color
    var size: CGFloat = 26
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.3))
    }
}

/// One card in the panel: a soft surface with rounded corners.
struct Card<Content: View>: View {
    var title: String? = nil, symbol: String? = nil, tint: Color = Palette.amber, pad: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: pad < 16 ? 10 : 14) {
            if let title {
                HStack(spacing: 8) {
                    if let symbol { Badge(symbol: symbol, tint: tint, size: 22) }
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                }
            }
            content
        }
        .padding(pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.face, in: RoundedRectangle(cornerRadius: pad < 16 ? 12 : 14))
    }
}

/// A figure with a coloured badge above it, in a row of three.
struct StatTile: View {
    let symbol: String, tint: Color, value: String, name: String
    var warn = false
    var body: some View {
        VStack(spacing: 6) {
            Badge(symbol: symbol, tint: warn ? Palette.warning : tint)
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(warn ? Palette.warning : Palette.ink)
            Text(name).font(.system(size: 11)).foregroundStyle(Palette.soft).lineLimit(1)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(Palette.face, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// A small coloured label for what the battery is doing.
struct StateChip: View {
    @ObservedObject var m: Monitor
    var body: some View {
        let c = m.stateChip
        Text(c.text).font(.system(size: 11, weight: .semibold)).foregroundStyle(c.tint)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(c.tint.opacity(0.14), in: Capsule())
    }
}

/// An amber on/off switch that looks the same in every window, active or not.
struct EmberSwitch: ToggleStyle {
    var width: CGFloat = 34
    func makeBody(configuration: Configuration) -> some View {
        let h = width * 0.59
        Button { withAnimation(.easeOut(duration: 0.15)) { configuration.isOn.toggle() } } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Palette.amber : Palette.area)
                Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
            }
            .frame(width: width, height: h)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// A button in the quick actions row: a symbol over a short word.
struct ActionButton: ButtonStyle {
    var on = false
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? Palette.amber : Palette.ink)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(configuration.isPressed ? Palette.area : on ? Palette.amber.opacity(0.16) : over ? Palette.chosen : Palette.back,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Palette.amber.opacity(0.5) : Palette.hairline, lineWidth: 1))
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

struct MainPanel: View {
    @ObservedObject var m: Monitor

    private func action(_ symbol: String, _ title: String, on: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) { Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(height: 18); Text(title).lineLimit(1) }
        }
        .buttonStyle(ActionButton(on: on))
    }

    private func mode(_ symbol: String, _ tint: Color, _ title: String, _ detail: String, _ on: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Badge(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                Text(detail).font(.system(size: 11)).foregroundStyle(Palette.soft).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: on).labelsHidden().toggleStyle(EmberSwitch())
        }
    }

    private var readyText: String {
        String(format: "Full by %02d:%02d on chosen days", m.ready.minute / 60, m.ready.minute % 60)
    }

    var body: some View {
        let r = m.reading, note = m.note
        let canAct = m.hardwareLimit >= 0 && m.installed
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Embercharge").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer()
                StateChip(m: m)
            }
            VStack(spacing: 10) {
                DayDial(samples: m.samples, percent: r.percent, now: Clock.now, limit: m.limiting ? Int(m.limit) : nil,
                        readyMinute: m.limiting && m.ready.on ? m.ready.minute : nil)
                    .frame(width: 224, height: 224)   // a fixed size, so new lines below never squeeze it
                VStack(spacing: 3) {
                    Text(m.status).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.ink)
                    Text(note.text).font(.system(size: 12)).foregroundStyle(note.warn ? Palette.warning : Palette.soft)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                StatTile(symbol: "bolt.fill", tint: Palette.blue, value: String(format: "%.0f W", abs(r.watts)), name: m.powerName)
                StatTile(symbol: "thermometer.medium", tint: Palette.orange, value: String(format: "%.0f °C", r.celsius), name: "Temperature", warn: m.heatPaused)
                StatTile(symbol: "heart.fill", tint: Palette.pink, value: String(format: "%.0f%%", r.health), name: "Health")
            }
            if canAct {
                Card(title: "Quick actions", symbol: "bolt.fill", tint: Palette.amber) {
                    HStack(spacing: 6) {
                        if m.full.active {
                            action("arrow.uturn.down", "Back to \(Int(m.limit))%", on: true) { m.full.active = false }
                        } else {
                            action("arrow.up.to.line", "Charge full") { if !m.limiterOn { m.limiterOn = true }; m.full.start() }
                        }
                        action(m.limiterOn ? "pause.fill" : "play.fill", m.limiterOn ? "Limit off" : "Limit on") { m.limiterOn.toggle() }
                        action("gauge.with.needle", m.calibration != nil ? "Stop" : "Calibrate", on: m.calibration != nil) {
                            if m.calibration != nil { m.calibration = nil } else { m.startCalibration() }
                        }
                    }
                }
                Card(title: "Charging modes", symbol: "slider.horizontal.3", tint: Palette.purple) {
                    VStack(spacing: 10) {
                        mode("sailboat.fill", Palette.blue, "Drift", "Charge again at \(m.sailLower)%", $m.sailOn)
                        mode("thermometer.sun.fill", Palette.orange, "Heat pause", "Pause charging above \(Int(m.heatLimit)) °C", $m.heatOn)
                        mode("alarm.fill", Palette.green, "Ready by", readyText, $m.ready.on)
                    }
                    .disabled(!m.limiterOn)
                    .opacity(m.limiterOn ? 1 : 0.5)
                }
            } else {
                MainAction(m: m)
            }
            if let a = m.available { UpdateNotice(release: a) }
            HStack(spacing: 4) {
                Button("Dashboard") { Windows.shared.show(.dashboard) }
                Button("Settings") { Windows.shared.show(.settings) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(QuietButton())
            .padding(.horizontal, -8)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 8)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)   // the window grows to fit, instead of squeezing the content
        .background(Palette.back)
        .onAppear { m.refresh() }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var m: Monitor
    var height: CGFloat? = 680       // scrolls when there is more; previews show all of it

    private var readyTime: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: m.ready.minute / 60, minute: m.ready.minute % 60, second: 0, of: Date()) ?? Date() },
                set: {
                    let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                    m.ready.minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                })
    }
    private func hint(_ text: String, warn: Bool = false) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(warn ? Palette.warning : Palette.soft).fixedSize(horizontal: false, vertical: true)
    }

    private var days: some View {
        let cal = Calendar.current
        return HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { i in
                let d = (cal.firstWeekday - 1 + i) % 7 + 1, chosen = m.ready.days.contains(d)
                Button { if chosen { m.ready.days.remove(d) } else { m.ready.days.insert(d) } } label: {
                    Text(cal.shortStandaloneWeekdaySymbols[d - 1]).font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(chosen ? Palette.ink : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.area, lineWidth: chosen ? 0 : 1))
                        .foregroundStyle(chosen ? Palette.back : Palette.soft)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cal.standaloneWeekdaySymbols[d - 1])
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }

    private var sailLower: Binding<Double> {
        Binding(get: { Double(m.sailLower) }, set: { m.sailGap = m.limit - $0 })
    }

    // One setting with an amber switch. Dims itself when disabled, since EmberSwitch doesn't.
    private func toggle(_ title: String, _ on: Binding<Bool>, disabled: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle(title, isOn: on).labelsHidden().toggleStyle(EmberSwitch())
        }
        .opacity(disabled ? 0.4 : 1).disabled(disabled)
    }

    // A label on the left, a native control on the right.
    private func controlRow<T: View>(_ title: String, @ViewBuilder _ control: () -> T) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(Palette.ink)
            Spacer(minLength: 8)
            control()
        }
    }

    private func stepRow(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double) -> some View {
        controlRow(label) { Stepper("", value: value, in: range, step: step).labelsHidden() }
    }

    // The bright element: the chosen level, big, with a slider and a level bar.
    private var levelControl: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(Int(m.limit))%").font(.system(size: 36, weight: .semibold)).monospacedDigit().foregroundStyle(Palette.amber)
            Slider(value: $m.limit, in: 50...100, step: 5).tint(Palette.amber).accessibilityLabel("Charge level")
            LevelBar(percent: m.reading.percent, limit: Int(m.limit),
                     lower: (m.installed && m.limiterOn && m.sailOn && m.limit >= 55) ? m.sailLower : nil)
        }
    }

    var body: some View {
        let cards = VStack(alignment: .leading, spacing: 12) {
            Card(title: "Charge limit", symbol: "bolt.fill", tint: Palette.amber) {
                if m.hardwareLimit < 0 {
                    levelControl
                    hint(Monitor.noControl + ". Embercharge still alerts you at the level below.")
                } else if m.installed {
                    toggle("Stop charging at a set level", $m.limiterOn)
                    levelControl
                    toggle("Let it drop a little before charging again", $m.sailOn, disabled: !m.limiterOn)
                    if m.sailOn && m.limiterOn {
                        if m.limit >= 55 {
                            stepRow("Charge again at \(m.sailLower)%", sailLower, max(50, m.limit - 20)...(m.limit - 5), 5)
                        }
                        hint(m.limit >= 55
                             ? "On the charger, the battery drifts down to \(m.sailLower)% before charging back to \(Int(m.limit))%, instead of topping up every small drop. Your Mac runs on charger power in between."
                             : "Set the level to 55% or more to use this.")
                    }
                    toggle("Keep the limit after quitting", $m.keepAfterQuit, disabled: !m.limiterOn)
                    hint("Your Mac's limit is now \(m.hardwareLimit)%. macOS may show up to \(min(100, m.hardwareLimit + ChargeLimit.overshoot))%, and a little more after sleep.")
                    if m.notApplied { hint("The Mac hasn't accepted the new limit. Embercharge will keep trying.", warn: true) }
                } else {
                    levelControl
                    controlRow("Not set up") { Button(m.settingUp ? "Setting up…" : "Set up…") { m.setup("install") }.disabled(m.settingUp) }
                    hint("Setup asks for your Mac password once.")
                }
                if let e = m.setupError { hint(e, warn: true) }
            }
            if m.installed {
                Card(title: "Ready by", symbol: "alarm.fill", tint: Palette.green) {
                    toggle("Charge to 100% before a set time", $m.ready.on, disabled: !m.limiterOn)
                    if m.ready.on && m.limiterOn {
                        controlRow("Time") { DatePicker("", selection: readyTime, displayedComponents: .hourAndMinute).labelsHidden() }
                        days
                        hint(m.readyText + (m.readyTarget == nil && !m.ready.days.isEmpty ? ". Leave the charger plugged in." : "."))
                    }
                }
                Card(title: "Temperature", symbol: "thermometer.medium", tint: Palette.orange) {
                    toggle("Pause charging when the battery is hot", $m.heatOn)
                    if m.heatOn {
                        stepRow("Pause at \(Int(m.heatLimit)) °C", $m.heatLimit, 35...45, 1)
                        stepRow("Carry on at \(Int(m.heatResume)) °C", $m.heatResume, 30...(m.heatLimit - 1), 1)
                    }
                    toggle("Don't charge when the battery is cold", $m.coldOn)
                    if m.coldOn {
                        stepRow("At \(Int(m.coldLimit)) °C or colder", $m.coldLimit, 5...15, 1)
                    }
                    if m.heatOn || m.coldOn {
                        hint(m.heatPaused ? m.heatText + "." : "The battery is \(Int(m.reading.celsius.rounded())) °C now. Charging can't be paused below 50%.")
                    }
                }
            }
            Card(title: "General", symbol: "gearshape.fill", tint: Palette.blue) {
                toggle("Open at login", Binding(get: { m.openAtLogin }, set: { m.setOpenAtLogin($0) }))
                controlRow("Menu bar") {
                    Picker("", selection: $m.menuStyle) { ForEach(MenuStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize()
                }
                toggle("Open the panel with ⌥⌘E", $m.hotKeyOn)
                toggle("Check for updates once a day", $m.updateCheck)
                if m.updateCheck {
                    hint(m.available.map { "Embercharge \($0.version) is available. Use Download in the panel." }
                         ?? (m.checkFailed ? "Couldn't reach GitHub. Embercharge tries again tomorrow." : "You have the newest version, \(UpdateCheck.current)."), warn: m.checkFailed)
                }
                hint("Only asks GitHub for the newest version number. Nothing about you or your Mac is sent. GitHub sees your IP address, as with any website.")
                if m.menuStyle == .hidden {
                    hint("To open Embercharge, open it again from Applications or Spotlight.")
                }
                if let e = m.loginError { hint(e, warn: true) }
            }
            Card(title: "Alerts", symbol: "bell.fill", tint: Palette.pink) {
                toggle("Battery alerts", $m.alertsOn)
                if m.alertsOn {
                    stepRow("Low battery at \(Int(m.lowAlert))%", $m.lowAlert, 5...50, 5)
                    if m.limiting {
                        toggle("When charging reaches the limit", $m.limitAlert)
                    }
                    toggle("When the charger goes in or out", $m.plugAlert)
                    controlRow("Sound") {
                        Picker("", selection: $m.alertSound) {
                            Text("Default").tag("Default")
                            Text("None").tag("None")
                            Divider()
                            ForEach(Monitor.sounds, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    hint((m.limiting ? "" : "You'll also hear at \(Int(m.limit))%, so you can unplug. ") + "Embercharge also tells you when a charger can't keep up.")
                }
                toggle("Restart reminder after \(MacHealth.restartAfterDays) days", $m.restartReminder)
                toggle("Calibration reminder every 30 days", $m.calibrationReminder)
                if !m.notificationsAllowed {
                    hint("Notifications are off for Embercharge, so you'll only hear a sound. Turn them on in System Settings > Notifications.", warn: true)
                    Button("Open Notification Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            if m.installed {
                Card(title: "Charge limit helper", symbol: "trash", tint: Palette.warning) {
                    controlRow("Remove the helper") { Button("Remove…") { m.setup("uninstall") }.disabled(m.settingUp) }
                    hint("Puts the limit back to 100% and removes the helper. Do this before deleting Embercharge.")
                }
            }
        }
        .padding(14)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .tint(Palette.amber)

        return Group {
            if let height { ScrollView { cards }.frame(width: 480, height: height) }
            else { cards }
        }
        .background(Palette.back)
        .onAppear { m.refresh(); m.recheckNotifications() }
    }
}

// MARK: - Windows

@MainActor final class Windows {
    enum Kind { case panel, dashboard, settings }
    static let shared = Windows()
    private var open: [Kind: NSWindow] = [:]

    private func make(_ kind: Kind) -> NSWindow {
        let host: NSViewController
        switch kind {
        case .panel: let h = NSHostingController(rootView: MainPanel(m: .shared)); h.sizingOptions = .preferredContentSize; host = h
        case .dashboard: let h = NSHostingController(rootView: Dashboard(m: .shared)); h.sizingOptions = .minSize; host = h
        case .settings: let h = NSHostingController(rootView: SettingsView(m: .shared)); h.sizingOptions = .preferredContentSize; host = h
        }
        let w = NSWindow(contentViewController: host)
        w.title = kind == .panel ? "Embercharge" : kind == .dashboard ? "Embercharge dashboard" : "Embercharge settings"
        w.styleMask = [.titled, .closable]
        if kind == .dashboard {
            w.styleMask.formUnion([.resizable, .miniaturizable, .fullSizeContentView])
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.setContentSize(Dashboard.size)
        }
        w.isReleasedWhenClosed = false
        return w
    }

    func show(_ kind: Kind) {
        let existing = open[kind], w = existing ?? make(kind), wasVisible = w.isVisible
        open[kind] = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        guard !wasVisible else { return }
        DispatchQueue.main.async {   // once SwiftUI has sized it
            guard let area = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
            w.setFrameOrigin(NSPoint(x: area.midX - w.frame.width / 2, y: area.midY - w.frame.height / 2))
        }
    }
}
