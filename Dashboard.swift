import SwiftUI
import Charts

func span(_ seconds: TimeInterval) -> String {
    let m = Int(seconds / 60)
    return m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m"
}

/// How the last 24 hours were spent.
struct DaySummary: Equatable {
    var charger = 0.0, battery = 0.0, gap = 0.0     // seconds
    init(_ samples: [Sample]) {
        for p in DialPiece.make(samples) {
            let t = p.samples.last!.time.timeIntervalSince(p.samples[0].time)
            switch p.kind {
            case .charger: charger += t
            case .battery: battery += t
            case .gap: gap += t
            }
        }
    }
}

extension SleepRecord {
    var perHour: Double { Double(drop) / hours }
}

extension Monitor {
    var chargerText: (text: String, warn: Bool) {
        let name = chargerWatts.map { "\($0) W charger. " } ?? ""
        switch chargerVerdict {
        case .unplugged:
            return ("Plug in a charger to check it." + (charger.typicalUse > 0
                ? String(format: " On battery, your Mac typically uses about %.0f W.", charger.typicalUse) : ""), false)
        case .checking: return (name + "Checking, this takes about 2 minutes.", false)
        case .draining(let w): return (name + String(format: "Too weak right now: the battery is losing about %.0f W while plugged in.", w), true)
        case .aboveLimit where heatPaused: return (name + "Charging is paused because the battery is " + (coldPaused ? "cold." : "warm."), false)
        case .aboveLimit: return (name + "The battery is above " + (sailing ? "the level it charges again at" : "your charge limit") + ", so there's nothing to check yet.", false)
        case .unknownPower: return ("It's keeping up. macOS doesn't report this charger's power.", false)
        case .tight: return (name + String(format: "Keeping up now, but your Mac has used up to %.0f W, so it may struggle under heavy work.", charger.peakUse), true)
        case .good: return (name + "Strong enough for how you use this Mac.", false)
        }
    }
    func comparison(_ s: Session) -> (text: String, warn: Bool) {
        switch tracker.compare(s) {
        case .tooEarly: return ("Needs three earlier sessions to compare", false)
        case .usual(let u): return (String(format: "About your usual %.0f W", u), false)
        case .higher(let u): return (String(format: "Higher than your usual %.0f W", u), true)
        case .lower(let u): return (String(format: "Lower than your usual %.0f W", u), false)
        }
    }
}

// MARK: - What the battery is doing, and what comes next

/// One line in "Coming up".
struct PlanStep {
    let symbol: String, tint: Color, text: String
    var detail: String? = nil
}

extension Monitor {
    var powerName: String { reading.watts < -0.5 ? "Mac uses" : reading.watts > 0.5 ? "Charging at" : "Battery power" }

    /// Two or three words with a colour, for the chip next to a title.
    var stateChip: (text: String, tint: Color) {
        let r = reading
        if heatPaused { return (coldPaused ? "Paused, cold" : "Paused for heat", Palette.warning) }
        if calibration != nil { return ("Calibrating", Palette.blue) }
        if !r.pluggedIn { return ("On battery", Palette.soft) }
        if r.charging { return (full.active || readyTarget != nil ? "Charging to 100%" : "Charging", Palette.amber) }
        if limiting { return (sailing ? "Drifting" : "Holding at \(Int(limit))%", Palette.green) }
        return ("Plugged in", Palette.green)
    }

    /// When the battery gets to `target` at the current charging rate. Charging slows near full, so this is "about".
    func reaches(_ target: Int, now: Date = Date()) -> Date? {
        let r = reading
        guard r.charging, target > r.percent else { return nil }
        if target >= 100, let m = r.minutes, m > 0 { return now.addingTimeInterval(Double(m) * 60) }
        guard r.amperage > 50, r.fullMAh > 0 else { return nil }
        let mAh = Double(target - r.percent) / 100 * Double(r.fullMAh)
        return now.addingTimeInterval(mAh / Double(r.amperage) * 3600)
    }

    /// What Embercharge will do next, in plain words, soonest first.
    func plan(now: Date = Date()) -> [PlanStep] {
        let r = reading
        func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
        func ahead(_ d: Date) -> String { "in " + span(max(60, d.timeIntervalSince(now))) }
        var out: [PlanStep] = []
        if let c = calibration { out.append(PlanStep(symbol: "gauge.with.needle", tint: Palette.blue, text: calibrationText(c))) }
        if heatPaused {
            out.append(PlanStep(symbol: "thermometer.sun.fill", tint: Palette.warning,
                                text: coldPaused ? "Charging carries on once the battery warms up" : "Charging carries on once the battery cools to \(Int(heatResume)) °C",
                                detail: String(format: "Now %.0f °C", r.celsius)))
        }
        if !r.pluggedIn {
            if let m = r.minutes, m > 0 {
                let t = now.addingTimeInterval(Double(m) * 60)
                out.append(PlanStep(symbol: "battery.25percent", tint: Palette.soft, text: "Runs out around \(clock(t))", detail: ahead(t)))
            }
            if limiting { out.append(PlanStep(symbol: "powerplug.fill", tint: Palette.amber, text: "Charges to \(wantedLevel)% when you plug in")) }
        } else if r.charging && !heatPaused {
            let target = wantedLevel
            if let t = reaches(target, now: now) {
                out.append(PlanStep(symbol: "bolt.fill", tint: Palette.amber, text: "Reaches \(target)% around \(clock(t))", detail: ahead(t)))
            } else {
                out.append(PlanStep(symbol: "bolt.fill", tint: Palette.amber, text: "Charging to \(target)%"))
            }
            if limiting && !lifted && target < 100 {
                out.append(PlanStep(symbol: "pause.circle.fill", tint: Palette.green, text: "Then holds there, and the charger runs your Mac"))
            }
        } else if limiting && !heatPaused && calibration == nil {
            out.append(sailing
                ? PlanStep(symbol: "sailboat.fill", tint: Palette.blue, text: "Drifts down to \(sailLower)%, then charges back to \(Int(limit))%")
                : PlanStep(symbol: "pause.circle.fill", tint: Palette.green, text: "Holding at \(r.percent)%. The charger runs your Mac directly"))
        }
        if limiting, calibration == nil {
            if let t = readyTarget {
                out.append(PlanStep(symbol: "alarm.fill", tint: Palette.green, text: "Full to 100% by \(clock(t))", detail: ahead(t)))
            } else if ready.on {
                out.append(PlanStep(symbol: "alarm.fill", tint: Palette.green,
                                    text: String(format: "Charges to 100%% before %02d:%02d on the days you chose", ready.minute / 60, ready.minute % 60)))
            }
        }
        if heatOn && installed && !heatPaused {
            out.append(PlanStep(symbol: "thermometer.sun.fill", tint: Palette.orange, text: "Pauses charging above \(Int(heatLimit)) °C",
                                detail: String(format: "Now %.0f °C", r.celsius)))
        }
        if calibration == nil, installed, let last = lastCalibration, now.timeIntervalSince(last) >= Calibration.every {
            out.append(PlanStep(symbol: "gauge.with.needle", tint: Palette.purple, text: "A calibration is due. Start one from Battery health",
                                detail: "Last " + last.formatted(.dateTime.day().month(.abbreviated))))
        }
        if out.isEmpty { out.append(PlanStep(symbol: "checkmark.circle.fill", tint: Palette.green, text: "Nothing to do. Charging as normal")) }
        return out
    }
}

// MARK: - Dashboard window

enum Page: String, CaseIterable {
    case today = "Today", health = "Battery health", details = "Details", sessions = "Sessions", sleep = "Sleep", mac = "Mac"
    var symbol: String {
        switch self {
        case .today: return "clock.fill"
        case .sessions: return "bolt.slash.fill"
        case .sleep: return "moon.fill"
        case .health: return "heart.fill"
        case .details: return "list.bullet.rectangle.fill"
        case .mac: return "laptopcomputer"
        }
    }
    var tint: Color {
        switch self {
        case .today: return Palette.amber
        case .sessions: return Palette.blue
        case .sleep: return Palette.purple
        case .health: return Palette.pink
        case .details: return Palette.green
        case .mac: return Palette.orange
        }
    }
    var caption: String {
        switch self {
        case .today: return "Your battery right now, and the last 24 hours"
        case .sessions: return "What each stretch on battery cost"
        case .sleep: return "Battery lost while your Mac slept"
        case .health: return "How much charge the battery still holds"
        case .details: return "The raw figures from the battery and charger"
        case .mac: return "Memory, storage and your last restart"
        }
    }
    static let groups: [(String, [Page])] = [("Battery", [.today, .health, .details]), ("Usage", [.sessions, .sleep, .mac])]
}

struct Dashboard: View {
    @ObservedObject var m: Monitor
    @State var page = Page.today
    static let size = CGSize(width: 1000, height: 700)

    private func row(_ p: Page) -> some View {
        let on = p == page
        return Button { page = p } label: {
            HStack(spacing: 10) {
                Image(systemName: p.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(p.tint).frame(width: 20)
                Text(p.rawValue).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on ? Palette.ink : Palette.soft)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 32)
            .background(on ? p.tint.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The limit, always one click away.
    @ViewBuilder private var limitCard: some View {
        if m.hardwareLimit >= 0 && m.installed {
            HStack(spacing: 10) {
                Badge(symbol: "battery.75percent", tint: Palette.green, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Charge limit").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(m.limiterOn ? "Stops at \(Int(m.limit))%" : "Off, charges to 100%").font(.system(size: 11)).foregroundStyle(Palette.soft)
                }
                Spacer(minLength: 4)
                Toggle("Charge limit", isOn: $m.limiterOn).labelsHidden().toggleStyle(EmberSwitch(width: 30))
            }
            .padding(10)
            .background(Palette.back, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Badge(symbol: "bolt.fill", tint: Palette.amber, size: 28)
                    Text("Embercharge").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                }
                .padding(.horizontal, 6).padding(.bottom, 16)
                ForEach(Page.groups, id: \.0) { name, pages in
                    Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
                        .padding(.horizontal, 8).padding(.top, name == Page.groups[0].0 ? 0 : 16).padding(.bottom, 4)
                    ForEach(pages, id: \.self) { row($0) }
                }
                Spacer(minLength: 16)
                limitCard.padding(.bottom, 8)
                Button { Windows.shared.show(.settings) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "gearshape.fill").font(.system(size: 12, weight: .semibold)).frame(width: 20)
                        Text("Settings").font(.system(size: 13))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Palette.soft).padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.top, 48).padding(.bottom, 12)
            .frame(width: 220)
            .background(Palette.face)
            Rectangle().fill(Palette.hairline).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .center, spacing: 12) {
                        Badge(symbol: page.symbol, tint: page.tint, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(page.rawValue).font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                            Text(page.caption).font(.system(size: 12)).foregroundStyle(Palette.soft)
                        }
                        Spacer()
                        StateChip(m: m)
                    }
                    Group {
                        switch page {
                        case .today: TodayPage(m: m)
                        case .sessions: SessionsPage(m: m)
                        case .sleep: SleepPage(m: m)
                        case .health: HealthPage(m: m)
                        case .details: DetailsPage(m: m)
                        case .mac: MacPage(m: m)
                        }
                    }
                }
                .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 28)
                .frame(maxWidth: 1000, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }
            .id(page)
            .background(Palette.back)
        }
        .frame(minWidth: 900, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .ignoresSafeArea()
        .tint(Palette.amber)
        .onAppear { m.refresh() }
    }
}

// MARK: - Shared pieces

struct Line: View {       // a name on the left, its value on the right
    let name: String, value: String
    var warn = false
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(Palette.soft)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit().foregroundStyle(warn ? Palette.warning : Palette.ink)
        }
        .font(.system(size: 13)).frame(height: 28)
        .accessibilityElement(children: .combine)
    }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader) }
}

struct Prose: View {
    let text: String
    var warn = false
    init(_ text: String, warn: Bool = false) { self.text = text; self.warn = warn }
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(warn ? Palette.warning : Palette.soft).fixedSize(horizontal: false, vertical: true)
    }
}

/// The large figure above a chart. Pointing at the chart changes what it shows.
struct Headline: View {
    let figure: String, caption: String
    var warn = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(figure).font(.system(size: 34, weight: .medium)).monospacedDigit().foregroundStyle(Palette.ink)
            Text(caption).font(.system(size: 13)).foregroundStyle(warn ? Palette.warning : Palette.soft)
        }
        .accessibilityElement(children: .combine)
    }
}

struct Bar: View {
    let share: Double
    var warn = false
    var tint = Palette.soft
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.area.opacity(0.5))
                Capsule().fill(warn ? Palette.warning : tint).frame(width: max(4, g.size.width * min(1, max(0, share))))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct Divide: View { var body: some View { Rectangle().fill(Palette.hairline).frame(height: 1) } }

/// Bars in time order. Point to preview one, click to keep it selected.
struct BarsChart: View {
    struct Item { var value: Double, label: String }
    let items: [Item], unit: String
    var line: (value: Double, name: String)?
    let shown: Int?
    @Binding var pointed: Int?
    @Binding var selected: Int?

    private func index(_ p: CGPoint, _ proxy: ChartProxy, _ g: GeometryProxy) -> Int? {
        guard let frame = proxy.plotFrame, let x: Double = proxy.value(atX: p.x - g[frame].minX) else { return nil }
        let i = Int(x.rounded())
        return items.indices.contains(i) ? i : nil
    }

    var body: some View {
        let slots = max(items.count, 10), step = max(1, (items.count + 5) / 6)
        Chart {
            ForEach(items.indices, id: \.self) { i in
                BarMark(x: .value("Number", Double(i)), yStart: .value("Zero", 0), yEnd: .value(unit, items[i].value), width: .fixed(20))
                    .cornerRadius(4)
                    .foregroundStyle(i == shown ? Palette.amber : Palette.area)
                    .accessibilityLabel(items[i].label).accessibilityValue(String(format: "%.1f ", items[i].value) + unit)
            }
            if let line {
                RuleMark(y: .value("Usual", line.value)).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4])).foregroundStyle(Palette.soft)
                    .annotation(position: .top, alignment: .trailing, spacing: 4) { Text(line.name).font(.system(size: 11)).foregroundStyle(Palette.soft) }
            }
        }
        .chartXScale(domain: -0.6...(Double(slots) - 0.4))
        .chartYScale(domain: 0...(max(items.map(\.value).max() ?? 1, line?.value ?? 0) * 1.2))
        .chartXAxis {
            AxisMarks(values: items.indices.reversed().filter { (items.count - 1 - $0) % step == 0 }.map(Double.init)) { v in
                AxisValueLabel(anchor: .top) {
                    if let d = v.as(Double.self), items.indices.contains(Int(d)) {
                        Text(items[Int(d)].label).font(.system(size: 11)).foregroundStyle(Palette.soft)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine().foregroundStyle(Palette.hairline)
                AxisValueLabel { if let d = v.as(Double.self) { Text(d.formatted()).font(.system(size: 11)).foregroundStyle(Palette.soft) } }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { g in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let p) = phase { pointed = index(p, proxy, g) } else { pointed = nil }
                    }
                    .onTapGesture { p in if let i = index(p, proxy, g) { selected = i } }
            }
        }
        .frame(height: 200)
    }
}

// MARK: - Pages

/// The level as a bar: the fill is now, the tick is the limit, the faint part is where Drift lets it fall to.
struct LevelBar: View {
    let percent: Int
    var limit: Int?, lower: Int?
    var tint = Palette.amber
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.area.opacity(0.6))
                if let lower, let limit, lower < limit {
                    Rectangle().fill(Palette.blue.opacity(0.25))
                        .frame(width: w * CGFloat(limit - lower) / 100, height: 10).offset(x: w * CGFloat(lower) / 100)
                }
                Capsule().fill(tint).frame(width: max(10, w * CGFloat(min(100, percent)) / 100))
                if let limit {
                    RoundedRectangle(cornerRadius: 1).fill(Palette.ink).frame(width: 3, height: 18).offset(x: w * CGFloat(limit) / 100 - 1.5)
                }
            }
            .frame(height: 10).frame(maxHeight: .infinity)
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

/// A mode you can switch on and off with one click.
struct ModePill: View {
    let symbol: String, title: String, tint: Color
    @Binding var on: Bool
    @State private var over = false
    var body: some View {
        Button { on.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(on ? tint : Palette.soft)
            .padding(.horizontal, 10).frame(height: 26)
            .background {
                RoundedRectangle(cornerRadius: 13).fill(on ? tint.opacity(0.16) : over ? Palette.chosen : Palette.back)
            }
            .contentShape(RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { over = $0 }
        .accessibilityLabel(title).accessibilityValue(on ? "On" : "Off").accessibilityAddTraits(.isToggle)
    }
}

/// How the day was spent, as one bar split three ways.
struct DayStrip: View {
    let day: DaySummary
    var body: some View {
        let total = max(1, day.charger + day.battery + day.gap)
        GeometryReader { g in
            HStack(spacing: 3) {
                Rectangle().fill(Palette.amber).frame(width: max(0, (g.size.width - 6) * day.charger / total))
                Rectangle().fill(Palette.ink).frame(width: max(0, (g.size.width - 6) * day.battery / total))
                Rectangle().fill(Palette.area)
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}

struct Legend: View {
    let tint: Color, name: String, value: String
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text(name).foregroundStyle(Palette.soft)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit().foregroundStyle(Palette.ink)
        }
        .font(.system(size: 13)).frame(height: 24)
        .accessibilityElement(children: .combine)
    }
}

struct TodayPage: View {
    @ObservedObject var m: Monitor

    private var control: some View {
        let r = m.reading, canAct = m.hardwareLimit >= 0 && m.installed
        return Card(title: "Charge control", symbol: "bolt.fill", tint: Palette.amber, pad: 16) {
            HStack(spacing: 12) {
                Text("\(r.percent)%").font(.system(size: 22, weight: .semibold)).monospacedDigit().foregroundStyle(Palette.ink)
                LevelBar(percent: r.percent, limit: m.limiting ? Int(m.limit) : nil, lower: m.sailing ? m.sailLower : nil,
                         tint: m.heatPaused ? Palette.warning : m.limiting && r.pluggedIn && !r.charging ? Palette.green : Palette.amber)
                Text(m.limiting ? "Limit \(Int(m.limit))%" : "No limit").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.soft).fixedSize()
            }
            if canAct {
                HStack(spacing: 6) {
                    ModePill(symbol: "sailboat.fill", title: "Drift \(m.sailLower)%", tint: Palette.blue, on: $m.sailOn)
                    ModePill(symbol: "thermometer.sun.fill", title: "Heat \(Int(m.heatLimit))°", tint: Palette.orange, on: $m.heatOn)
                    ModePill(symbol: "alarm.fill", title: String(format: "Ready %02d:%02d", m.ready.minute / 60, m.ready.minute % 60), tint: Palette.green, on: $m.ready.on)
                }
                .disabled(!m.limiterOn).opacity(m.limiterOn ? 1 : 0.5)
            }
            MainAction(m: m)
        }
    }

    var body: some View {
        let r = m.reading, note = m.note, day = DaySummary(m.samples), charger = m.chargerText
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Card(pad: 16) {
                    VStack(spacing: 12) {
                        DayDial(samples: m.samples, percent: r.percent, now: Clock.now, limit: m.limiting ? Int(m.limit) : nil,
                                readyMinute: m.limiting && m.ready.on ? m.ready.minute : nil)
                            .frame(width: 280, height: 280)
                        VStack(spacing: 3) {
                            Text(m.status).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                            Text(note.text).font(.system(size: 12)).foregroundStyle(note.warn ? Palette.warning : Palette.soft)
                        }
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(width: 330)
                VStack(spacing: 12) {
                    control
                    HStack(spacing: 8) {
                        StatTile(symbol: "bolt.fill", tint: Palette.blue, value: String(format: "%.0f W", abs(r.watts)), name: m.powerName)
                        StatTile(symbol: "thermometer.medium", tint: Palette.orange, value: String(format: "%.0f °C", r.celsius), name: "Temperature", warn: m.heatPaused)
                        StatTile(symbol: "heart.fill", tint: Palette.pink, value: String(format: "%.0f%%", r.health), name: "Health")
                    }
                    Card(title: "Charger", symbol: "powerplug.fill", tint: charger.warn ? Palette.warning : Palette.green, pad: 16) {
                        Prose(charger.text, warn: charger.warn)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                Card(title: "Coming up", symbol: "forward.fill", tint: Palette.purple, pad: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(m.plan().enumerated()), id: \.offset) { _, s in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: s.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(s.tint).frame(width: 18, height: 18)
                                Text(s.text).font(.system(size: 13)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if let d = s.detail { Text(d).font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.soft).fixedSize() }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Card(title: "Last 24 hours", symbol: "clock.fill", tint: Palette.amber, pad: 16) {
                    DayStrip(day: day).padding(.bottom, 2)
                    VStack(spacing: 0) {
                        Legend(tint: Palette.amber, name: "On the charger", value: span(day.charger))
                        Legend(tint: Palette.ink, name: "On battery", value: span(day.battery))
                        Legend(tint: Palette.area, name: "Asleep or app closed", value: span(day.gap))
                    }
                }
                .frame(width: 300)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SessionsPage: View {
    @ObservedObject var m: Monitor
    @State var pointed: Int?
    @State private var chosen: Int?

    private func when(_ s: Session) -> String {
        s.open ? "Now" : s.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    var body: some View {
        let all = Array(m.tracker.sessions.suffix(20))
        VStack(spacing: 12) {
            if all.isEmpty {
                Card(pad: 20) { Headline(figure: "No sessions yet", caption: "Recording starts when you unplug the charger") }
            } else {
                let i = min(all.count - 1, pointed ?? chosen ?? all.count - 1), s = all[i], c = m.comparison(s)
                Card(pad: 20) {
                    Headline(figure: String(format: "%.0f W", s.watts), caption: (s.open ? "Average since you unplugged" : "Average on " + when(s)) + ". " + c.text, warn: c.warn)
                    BarsChart(items: all.map { .init(value: $0.watts, label: $0.open ? "Now" : $0.start.formatted(.dateTime.day().month(.abbreviated))) },
                              unit: "watts", line: usual(all[all.count - 1]).map { ($0, String(format: "Usual %.0f W", $0)) }, shown: i, pointed: $pointed, selected: $chosen)
                        .padding(.top, 6)
                }
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "This session", symbol: "timer", tint: Palette.blue, pad: 16) {
                        VStack(spacing: 0) {
                            Line(name: "Time in use", value: span(s.awake))
                            Line(name: "Battery used", value: "\(s.drop)%")
                            Line(name: "Level", value: "\(s.from)% to \(s.to)%")
                            if s.awake >= 600, s.drop >= 3 { Line(name: "A full charge would last", value: span(s.awake / Double(s.drop) * 100)) }
                        }
                    }
                    Card(title: "Busiest apps", symbol: "square.stack.3d.up.fill", tint: Palette.purple, pad: 16) {
                        let apps = s.busiest(5)
                        if apps.isEmpty { Prose("Nothing recorded for this session.") }
                        ForEach(apps, id: \.name) { a in
                            VStack(spacing: 4) {
                                HStack {
                                    Text(a.name).foregroundStyle(Palette.ink).lineLimit(1)
                                    Spacer()
                                    Text("\(a.share)%").monospacedDigit().foregroundStyle(Palette.soft)
                                }
                                .font(.system(size: 13))
                                Bar(share: Double(a.share) / 100, tint: Palette.purple)
                            }
                        }
                        if !apps.isEmpty { Text("Share of processor time").font(.system(size: 12)).foregroundStyle(Palette.muted) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func usual(_ s: Session) -> Double? {
        switch m.tracker.compare(s) {
        case .tooEarly: return nil
        case .usual(let u), .higher(let u), .lower(let u): return u
        }
    }
}

struct SleepPage: View {
    @ObservedObject var m: Monitor
    @State private var pointed: Int?
    @State private var chosen: Int?

    var body: some View {
        let all = Array(m.sleeps.filter { $0.verdict != .charger }.suffix(20))
        VStack(spacing: 12) {
            Card(pad: 20) {
                if all.isEmpty {
                    Headline(figure: "No sleeps yet", caption: "Let your Mac sleep unplugged for 30 minutes or more, with Embercharge running")
                } else {
                    let i = min(all.count - 1, pointed ?? chosen ?? all.count - 1), s = all[i], high = s.verdict == .high || s.verdict == .raised
                    Headline(figure: "\(s.drop)%", caption: "Lost in \(span(s.end.timeIntervalSince(s.start))), until "
                             + s.end.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    BarsChart(items: all.map { .init(value: $0.perHour, label: $0.end.formatted(.dateTime.day().month(.abbreviated))) },
                              unit: "percent an hour", line: (0.7, "Normal is under 0.7% an hour"), shown: i, pointed: $pointed, selected: $chosen)
                        .padding(.top, 6)
                    Prose(s.explanation, warn: high)
                }
            }
            Card(title: "Keeping your Mac awake now", symbol: "eye.fill", tint: Palette.orange, pad: 16) {
                if m.awake.isEmpty { Prose("Nothing. Your Mac can sleep normally.") }
                VStack(spacing: 0) {
                    ForEach(m.awake.prefix(6)) { a in
                        Line(name: a.name + (a.screen ? ", screen too" : ""), value: span(Date().timeIntervalSince(a.since)))
                    }
                }
            }
        }
    }
}

struct HealthPage: View {
    @ObservedObject var m: Monitor
    @State var pointed: HealthDay?

    var body: some View {
        let r = m.reading, design = Double(max(1, r.designMAh)), days = m.healthDays
        func capacity(_ d: HealthDay) -> Double { d.fullMAh / design * 100 }
        return VStack(spacing: 12) {
            Card(pad: 20) {
                if let p = pointed {
                    Headline(figure: String(format: "%.1f%%", capacity(p)), caption: p.date.formatted(date: .abbreviated, time: .omitted) + ", \(p.cycles) cycles")
                } else {
                    Headline(figure: String(format: "%.0f%%", r.health), caption: "Of the charge it held when new")
                }
                if days.count < 2 {
                    Prose("Recording has started. The chart appears tomorrow, and a real trend takes a few weeks.")
                        .frame(maxWidth: .infinity, minHeight: 140).background(Palette.back, in: RoundedRectangle(cornerRadius: 10))
                } else {
                    let low = max(0, ((days.map(capacity).min() ?? 80) - 3).rounded(.down) / 10).rounded(.down) * 10
                    Chart {
                        ForEach(days) { d in
                            AreaMark(x: .value("Day", d.date), yStart: .value("Base", low), yEnd: .value("Capacity", capacity(d)))
                                .foregroundStyle(LinearGradient(colors: [Palette.pink.opacity(0.25), Palette.pink.opacity(0)], startPoint: .top, endPoint: .bottom))
                            LineMark(x: .value("Day", d.date), y: .value("Capacity", capacity(d))).foregroundStyle(Palette.pink)
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        }
                        if let p = pointed {
                            RuleMark(x: .value("Day", p.date)).foregroundStyle(Palette.muted).lineStyle(StrokeStyle(lineWidth: 1))
                            PointMark(x: .value("Day", p.date), y: .value("Capacity", capacity(p))).foregroundStyle(Palette.ink).symbolSize(64)
                        }
                    }
                    .chartYScale(domain: low...100)
                    .chartXScale(range: .plotDimension(endPadding: 24))
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                            AxisValueLabel(collisionResolution: .greedy).font(.system(size: 11)).foregroundStyle(Palette.soft)
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                            AxisGridLine().foregroundStyle(Palette.hairline)
                            AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))%").font(.system(size: 11)).foregroundStyle(Palette.soft) } }
                        }
                    }
                    .chartOverlay { proxy in
                        GeometryReader { g in
                            Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                                guard case .active(let p) = phase, let f = proxy.plotFrame, let t: Date = proxy.value(atX: p.x - g[f].minX) else { pointed = nil; return }
                                pointed = days.min { abs($0.date.timeIntervalSince(t)) < abs($1.date.timeIntervalSince(t)) }
                            }
                        }
                    }
                    .frame(height: 200).padding(.top, 6)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                Card(title: "Capacity", symbol: "battery.100percent", tint: Palette.green, pad: 16) {
                    VStack(spacing: 0) {
                        Line(name: "Full charge now", value: "\(r.fullMAh) mAh")
                        Line(name: "When new", value: "\(r.designMAh) mAh")
                        Line(name: "Charge cycles", value: "\(r.cycles)" + (r.ratedCycles.map { " of \($0)" } ?? ""))
                        if days.count >= 2, let a = days.first, let b = days.last {
                            Line(name: "Since " + a.date.formatted(.dateTime.day().month(.abbreviated)), value: String(format: "%+.1f points", capacity(b) - capacity(a)))
                        }
                    }
                    Prose("Small ups and downs are normal. macOS re-measures the battery as you use it.")
                }
                VStack(spacing: 12) {
                    Card(title: "Calibration", symbol: "gauge.with.needle", tint: Palette.blue, pad: 16) {
                        if let c = m.calibration {
                            Prose(m.calibrationText(c) + ".")
                            Button("Stop calibrating") { m.calibration = nil }.buttonStyle(SmallButton())
                        } else {
                            Prose("Fills it, holds it full for an hour, then you run it down to \(Calibration.low)% on battery. Once a month keeps the percentage accurate."
                                  + (m.lastCalibration.map { " Last done " + $0.formatted(date: .abbreviated, time: .omitted) + "." } ?? ""))
                            Button("Calibrate battery") { m.startCalibration() }.buttonStyle(SmallButton())
                        }
                    }
                    Card(title: "Battery report", symbol: "doc.text.fill", tint: Palette.purple, pad: 16) {
                        Prose("A one-page PDF to share when you sell your Mac, without your name or serial number.")
                        Button("Save battery report…") { m.saveReport() }.buttonStyle(SmallButton())
                        if let e = m.reportError { Prose(e, warn: true) }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The raw figures, for people who want them.
struct DetailsPage: View {
    @ObservedObject var m: Monitor
    private func volts(_ mv: Int) -> String { String(format: "%.2f V", Double(mv) / 1000) }

    var body: some View {
        let r = m.reading, a = r.adapter
        let flow = r.amperage > 0 ? "Into the battery" : r.amperage < 0 ? "Out of the battery" : "Nothing in or out"
        VStack(spacing: 12) {
            Card(pad: 20) {
                Headline(figure: String(format: "%+.1f W", r.watts), caption: r.pluggedIn && r.watts < -1
                         ? "Plugged in, but the Mac is using the battery too" : flow, warn: r.pluggedIn && r.watts < -1)
            }
            HStack(alignment: .top, spacing: 12) {
                Card(title: "Battery", symbol: "battery.75percent", tint: Palette.green, pad: 16) {
                    VStack(spacing: 0) {
                        Line(name: "Voltage", value: volts(r.voltage))
                        Line(name: "Current", value: "\(r.amperage) mA")
                        Line(name: "Charge now", value: "\(r.nowMAh) mAh")
                        Line(name: "Full charge", value: "\(r.fullMAh) mAh")
                        Line(name: "When new", value: "\(r.designMAh) mAh")
                        Line(name: "Temperature", value: String(format: "%.1f °C", r.celsius))
                        Line(name: "Charge cycles", value: "\(r.cycles)" + (r.ratedCycles.map { " of \($0)" } ?? ""))
                        if let made = r.made { Line(name: "Made", value: made.formatted(.dateTime.month(.wide).year())) }
                    }
                }
                VStack(spacing: 12) {
                    Card(title: "Charger", symbol: "powerplug.fill", tint: Palette.amber, pad: 16) {
                        if r.pluggedIn {
                            VStack(spacing: 0) {
                                if let name = a?.name { Line(name: "Name", value: name) }
                                Line(name: "Rated power", value: a?.watts.map { "\($0) W" } ?? "Not reported")
                                if let v = a?.millivolts { Line(name: "Voltage", value: volts(v)) }
                                if let c = a?.milliamps { Line(name: "Current", value: String(format: "%.2f A", Double(c) / 1000)) }
                                Line(name: "Charging", value: r.charging ? "Yes" : "No")
                            }
                            Prose(m.chargerText.text, warn: m.chargerText.warn)
                        } else {
                            Prose("Plug in a charger to see what it delivers.")
                        }
                    }
                    if !r.cells.isEmpty {
                        let spread = (r.cells.max() ?? 0) - (r.cells.min() ?? 0)
                        Card(title: "Cells", symbol: "square.grid.3x1.below.line.grid.1x2.fill", tint: spread > 100 ? Palette.warning : Palette.blue, pad: 16) {
                            VStack(spacing: 0) {
                                ForEach(Array(r.cells.enumerated()), id: \.offset) { i, mv in Line(name: "Cell \(i + 1)", value: volts(mv)) }
                                Line(name: "Difference", value: "\(spread) mV", warn: spread > 100)
                            }
                            Prose(spread > 100 ? "The cells are out of balance, which can be a sign of wear." : "The cells are well balanced.")
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MacPage: View {
    @ObservedObject var m: Monitor
    private func block(_ symbol: String, _ tint: Color, _ name: String, _ value: String, _ share: Double?, _ text: String, warn: Bool) -> some View {
        Card(pad: 16) {
            HStack(spacing: 8) {
                Badge(symbol: symbol, tint: warn ? Palette.warning : tint, size: 22)
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer()
                Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(warn ? Palette.warning : Palette.ink)
            }
            if let share { Bar(share: share, warn: warn, tint: tint) }
            Prose(text)
        }
        .accessibilityElement(children: .combine)
    }
    var body: some View {
        let h = m.mac, due = h.daysUp >= MacHealth.restartAfterDays, tight = h.memoryFree < 15, swapping = h.swapMB > 4096
        let issues = [due, tight, swapping, h.storageLow].filter { $0 }.count
        VStack(spacing: 12) {
            Card(pad: 20) {
                Headline(figure: issues == 0 ? "All good" : issues == 1 ? "1 thing to look at" : "\(issues) things to look at", caption: "Checked just now")
            }
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    block("memorychip.fill", Palette.blue, "Memory in use", "\(100 - h.memoryFree)%", Double(100 - h.memoryFree) / 100,
                          tight ? "Memory is tight. Try quitting apps you aren't using." : "\(h.memoryFree)% is free for your apps.", warn: tight)
                    block("arrow.left.arrow.right", Palette.purple, "Memory moved to disk", h.swapMB < 1 ? "None" : String(format: "%.0f MB", h.swapMB), nil,
                          swapping ? "Your Mac is using storage as memory, which is slower. A restart clears it." : "A small amount is normal.", warn: swapping)
                }
                GridRow {
                    block("internaldrive.fill", Palette.green, "Storage", h.storageFree.formatted(.byteCount(style: .file)) + " free",
                          h.storageTotal > 0 ? 1 - Double(h.storageFree) / Double(h.storageTotal) : nil,
                          h.storageLow ? "Nearly full, which can slow your Mac down." : "Of \(h.storageTotal.formatted(.byteCount(style: .file))) in total.", warn: h.storageLow)
                    block("arrow.clockwise", Palette.orange, "Last restart", h.daysUp == 0 ? "Less than a day ago" : h.daysUp == 1 ? "1 day ago" : "\(h.daysUp) days ago", nil,
                          due ? "Your Mac is due for a restart." : "A restart every \(MacHealth.restartAfterDays) days or so keeps things quick.", warn: due)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Menu bar icon: a small dial

enum ChargeState: CaseIterable {
    case battery, charging, holding, paused
    init(pluggedIn: Bool, charging: Bool, heatPaused: Bool) {
        self = !pluggedIn ? .battery : charging ? .charging : heatPaused ? .paused : .holding
    }
    var text: String {
        switch self {
        case .battery: return "on battery"
        case .charging: return "charging"
        case .holding: return "plugged in, not charging"
        case .paused: return "charging paused for the battery's temperature"
        }
    }
}

/// What the menu bar shows.
enum MenuStyle: String, CaseIterable {
    case ringPercent = "Ring and percent", ring = "Ring only", percent = "Percent only", ringTime = "Ring and time left", hidden = "Hidden"
}

extension Monitor {
    var chargeState: ChargeState { ChargeState(pluggedIn: reading.pluggedIn, charging: reading.charging, heatPaused: heatPaused) }
}

enum MenuIcon {
    /// The ring shows the level, from the top and clockwise. The middle shows what charging is doing.
    static func image(percent: Int, state: ChargeState) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let c = NSPoint(x: 9, y: 9), r = 7.0
            let track = NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 14, height: 14))
            track.lineWidth = 2
            NSColor.black.withAlphaComponent(0.3).setStroke(); track.stroke()
            NSColor.black.set()
            if percent > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 3.6 * Double(min(100, percent)), clockwise: true)
                arc.lineWidth = 2; arc.lineCapStyle = percent >= 100 ? .butt : .round
                arc.stroke()
            }
            switch state {
            case .battery: break
            case .charging:
                let b = NSBezierPath()
                for (i, p) in [(9.9, 13.2), (6.0, 8.3), (8.6, 8.3), (8.1, 4.8), (12.0, 9.7), (9.4, 9.7)].enumerated() {
                    i == 0 ? b.move(to: NSPoint(x: p.0, y: p.1)) : b.line(to: NSPoint(x: p.0, y: p.1))
                }
                b.close(); b.fill()
            case .holding: NSBezierPath(ovalIn: NSRect(x: 6.5, y: 6.5, width: 5, height: 5)).fill()
            case .paused:
                for x in [6.5, 9.5] { NSBezierPath(roundedRect: NSRect(x: x, y: 6, width: 2, height: 6), xRadius: 0.5, yRadius: 0.5).fill() }
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Battery \(percent)%, \(state.text)"
        return img
    }

    /// The text beside the ring, if any. Time left falls back to the percent when macOS doesn't know it yet.
    static func text(style: MenuStyle, percent: Int, minutes: Int?) -> String? {
        switch style {
        case .ring, .hidden: return nil
        case .ringPercent, .percent: return "\(percent)%"
        case .ringTime: return minutes.map { "\($0 / 60):" + String(format: "%02d", $0 % 60) } ?? "\(percent)%"
        }
    }

    /// The whole menu bar item as one picture, so every style lines up the same way.
    static func label(style: MenuStyle, percent: Int, minutes: Int?, state: ChargeState) -> NSImage {
        let ring = image(percent: percent, state: state)
        guard let text = Self.text(style: style, percent: percent, minutes: minutes) else { return ring }
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let words = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
        let showRing = style != .percent, gap: CGFloat = 4
        let size = words.size(), x: CGFloat = showRing ? ring.size.width + gap : 0
        let img = NSImage(size: NSSize(width: ceil(x + size.width), height: 18), flipped: false) { _ in
            if showRing { ring.draw(in: NSRect(origin: .zero, size: ring.size)) }
            words.draw(at: NSPoint(x: x, y: (CGFloat(18) - size.height) / 2))
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = (showRing ? ring.accessibilityDescription.map { $0 + ", " } ?? "" : "") + text
        return img
    }
}
