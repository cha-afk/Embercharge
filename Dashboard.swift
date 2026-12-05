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

// MARK: - Dashboard window

enum Page: String, CaseIterable {
    case today = "Today", sessions = "Sessions", sleep = "Sleep", health = "Battery health", details = "Details", mac = "Mac"
    var symbol: String {
        switch self {
        case .today: return "clock"
        case .sessions: return "bolt.slash"
        case .sleep: return "moon"
        case .health: return "waveform.path.ecg"
        case .details: return "list.bullet.rectangle"
        case .mac: return "laptopcomputer"
        }
    }
}

struct Dashboard: View {
    @ObservedObject var m: Monitor
    @State var page = Page.today
    static let size = CGSize(width: 900, height: 620)

    private func row(_ p: Page) -> some View {
        Button { page = p } label: {
            HStack(spacing: 8) {
                Image(systemName: p.symbol).font(.system(size: 13)).frame(width: 20)
                Text(p.rawValue).font(.system(size: 13, weight: p == page ? .medium : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(p == page ? Palette.ink : Palette.soft)
            .padding(.horizontal, 8).frame(height: 32)
            .background(p == page ? Palette.chosen : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(p == page ? .isSelected : [])
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Page.allCases, id: \.self) { row($0) }
                Spacer()
                Button { Windows.shared.show(.settings) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape").font(.system(size: 13)).frame(width: 20)
                        Text("Settings").font(.system(size: 13))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Palette.soft).padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.top, 52).padding(.bottom, 12)
            .frame(width: 200)
            .background(Palette.face)
            Rectangle().fill(Palette.hairline).frame(width: 1)
            ScrollView {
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
                .padding(.horizontal, 32).padding(.top, 40).padding(.bottom, 32)
                .frame(maxWidth: 920, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }
            .id(page)
            .background(Palette.back)
        }
        .frame(minWidth: 840, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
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
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.face)
                Capsule().fill(warn ? Palette.warning : Palette.soft).frame(width: max(4, g.size.width * min(1, max(0, share))))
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

struct TodayPage: View {
    @ObservedObject var m: Monitor
    var body: some View {
        let r = m.reading, note = m.note, day = DaySummary(m.samples)
        HStack(alignment: .top, spacing: 32) {
            DayDial(samples: m.samples, percent: r.percent, now: Clock.now, limit: m.limiting ? Int(m.limit) : nil,
                    readyMinute: m.limiting && m.ready.on ? m.ready.minute : nil)
                .frame(minWidth: 268, maxWidth: 480).layoutPriority(1)
            VStack(alignment: .leading, spacing: 0) {
                Text(m.status).font(.system(size: 20, weight: .medium)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                Prose(note.text, warn: note.warn).padding(.top, 4)
                MainAction(m: m).padding(.top, 16)
                VStack(spacing: 0) {
                    Line(name: r.watts < -0.5 ? "Using" : r.watts > 0.5 ? "Charging at" : "Battery power", value: String(format: "%.0f W", abs(r.watts)))
                    Line(name: "Temperature", value: String(format: "%.0f °C", r.celsius), warn: m.heatPaused)
                }
                .padding(.top, 20)
                Divide().padding(.vertical, 12)
                Heading("Last 24 hours").padding(.bottom, 4)
                Line(name: "On the charger", value: span(day.charger))
                Line(name: "On battery", value: span(day.battery))
                if day.gap >= 60 { Line(name: "Asleep or app closed", value: span(day.gap)) }
                Divide().padding(.vertical, 12)
                Heading("Charger").padding(.bottom, 4)
                Prose(m.chargerText.text, warn: m.chargerText.warn)
            }
            .frame(minWidth: 252, maxWidth: 340)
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
        VStack(alignment: .leading, spacing: 0) {
            if all.isEmpty {
                Headline(figure: "No sessions yet", caption: "Recording starts when you unplug the charger")
            } else {
                let i = min(all.count - 1, pointed ?? chosen ?? all.count - 1), s = all[i], c = m.comparison(s)
                Headline(figure: String(format: "%.0f W", s.watts), caption: (s.open ? "Average since you unplugged" : "Average on " + when(s)) + ". " + c.text, warn: c.warn)
                BarsChart(items: all.map { .init(value: $0.watts, label: $0.open ? "Now" : $0.start.formatted(.dateTime.day().month(.abbreviated))) },
                          unit: "watts", line: usual(all[all.count - 1]).map { ($0, String(format: "Usual %.0f W", $0)) }, shown: i, pointed: $pointed, selected: $chosen)
                    .padding(.top, 20)
                Divide().padding(.vertical, 20)
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 0) {
                        Heading("This session").padding(.bottom, 4)
                        Line(name: "Time in use", value: span(s.awake))
                        Line(name: "Battery used", value: "\(s.drop)%")
                        Line(name: "Level", value: "\(s.from)% to \(s.to)%")
                        if s.awake >= 600, s.drop >= 3 { Line(name: "A full charge would last", value: span(s.awake / Double(s.drop) * 100)) }
                    }
                    .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 12) {
                        Heading("Busiest apps")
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
                                Bar(share: Double(a.share) / 100)
                            }
                        }
                        if !apps.isEmpty { Text("Share of processor time").font(.system(size: 12)).foregroundStyle(Palette.muted) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
        VStack(alignment: .leading, spacing: 0) {
            if all.isEmpty {
                Headline(figure: "No sleeps yet", caption: "Let your Mac sleep unplugged for 30 minutes or more, with Embercharge running")
            } else {
                let i = min(all.count - 1, pointed ?? chosen ?? all.count - 1), s = all[i], high = s.verdict == .high || s.verdict == .raised
                Headline(figure: "\(s.drop)%", caption: "Lost in \(span(s.end.timeIntervalSince(s.start))), until "
                         + s.end.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                BarsChart(items: all.map { .init(value: $0.perHour, label: $0.end.formatted(.dateTime.day().month(.abbreviated))) },
                          unit: "percent an hour", line: (0.7, "Normal is under 0.7% an hour"), shown: i, pointed: $pointed, selected: $chosen)
                    .padding(.top, 20)
                Prose(s.explanation, warn: high).padding(.top, 16)
            }
            Divide().padding(.vertical, 20)
            Heading("Keeping your Mac awake now").padding(.bottom, 4)
            if m.awake.isEmpty { Prose("Nothing. Your Mac can sleep normally.") }
            ForEach(m.awake.prefix(6)) { a in
                Line(name: a.name + (a.screen ? ", screen too" : ""), value: span(Date().timeIntervalSince(a.since)))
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
        return VStack(alignment: .leading, spacing: 0) {
            if let p = pointed {
                Headline(figure: String(format: "%.1f%%", capacity(p)), caption: p.date.formatted(date: .abbreviated, time: .omitted) + ", \(p.cycles) cycles")
            } else {
                Headline(figure: String(format: "%.0f%%", r.health), caption: "Of the charge it held when new")
            }
            if days.count < 2 {
                Prose("Recording has started. The chart appears tomorrow, and a real trend takes a few weeks.")
                    .frame(maxWidth: .infinity, minHeight: 160).background(Palette.face, in: RoundedRectangle(cornerRadius: 12)).padding(.top, 20)
            } else {
                let low = max(0, ((days.map(capacity).min() ?? 80) - 3).rounded(.down) / 10).rounded(.down) * 10
                Chart {
                    ForEach(days) { d in
                        LineMark(x: .value("Day", d.date), y: .value("Capacity", capacity(d))).foregroundStyle(Palette.amber)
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
                .frame(height: 220).padding(.top, 20)
            }
            Divide().padding(.vertical, 20)
            HStack(alignment: .top, spacing: 40) {
                VStack(spacing: 0) {
                    Line(name: "Full charge now", value: "\(r.fullMAh) mAh")
                    Line(name: "When new", value: "\(r.designMAh) mAh")
                    Line(name: "Charge cycles", value: "\(r.cycles)" + (r.ratedCycles.map { " of \($0)" } ?? ""))
                    if days.count >= 2, let a = days.first, let b = days.last {
                        Line(name: "Since " + a.date.formatted(.dateTime.day().month(.abbreviated)), value: String(format: "%+.1f points", capacity(b) - capacity(a)))
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    Prose("Small ups and downs are normal. macOS re-measures the battery as you use it.")
                    Button("Save battery report…") { m.saveReport() }
                    Prose("A one-page PDF to share, without your name or serial number.")
                    if let e = m.reportError { Prose(e, warn: true) }
                    if let c = m.calibration {
                        Button("Stop calibrating") { m.calibration = nil }
                        Prose(m.calibrationText(c) + ".")
                    } else {
                        Button("Calibrate battery") { m.startCalibration() }
                        Prose("Fills it, holds it full for an hour, then you run it down to \(Calibration.low)% on battery. Once a month keeps the percentage accurate."
                              + (m.lastCalibration.map { " Last done " + $0.formatted(date: .abbreviated, time: .omitted) + "." } ?? ""))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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
        VStack(alignment: .leading, spacing: 0) {
            Headline(figure: String(format: "%+.1f W", r.watts), caption: r.pluggedIn && r.watts < -1
                     ? "Plugged in, but the Mac is using the battery too" : flow, warn: r.pluggedIn && r.watts < -1)
            Divide().padding(.vertical, 20)
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 0) {
                    Heading("Battery").padding(.bottom, 8)
                    Line(name: "Voltage", value: volts(r.voltage))
                    Line(name: "Current", value: "\(r.amperage) mA")
                    Line(name: "Charge now", value: "\(r.nowMAh) mAh")
                    Line(name: "Full charge", value: "\(r.fullMAh) mAh")
                    Line(name: "When new", value: "\(r.designMAh) mAh")
                    Line(name: "Temperature", value: String(format: "%.1f °C", r.celsius))
                    Line(name: "Charge cycles", value: "\(r.cycles)" + (r.ratedCycles.map { " of \($0)" } ?? ""))
                    if let made = r.made {
                        Line(name: "Made", value: made.formatted(.dateTime.month(.wide).year()))
                    }
                    if !r.cells.isEmpty {
                        Heading("Cells").padding(.top, 20).padding(.bottom, 8)
                        ForEach(Array(r.cells.enumerated()), id: \.offset) { i, mv in Line(name: "Cell \(i + 1)", value: volts(mv)) }
                        let spread = (r.cells.max() ?? 0) - (r.cells.min() ?? 0)
                        Line(name: "Difference", value: "\(spread) mV", warn: spread > 100)
                        Prose(spread > 100 ? "The cells are out of balance, which can be a sign of wear." : "The cells are well balanced.").padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    Heading("Charger").padding(.bottom, 8)
                    if r.pluggedIn {
                        if let name = a?.name { Line(name: "Name", value: name) }
                        Line(name: "Rated power", value: a?.watts.map { "\($0) W" } ?? "Not reported")
                        if let v = a?.millivolts { Line(name: "Voltage", value: volts(v)) }
                        if let c = a?.milliamps { Line(name: "Current", value: String(format: "%.2f A", Double(c) / 1000)) }
                        Line(name: "Charging", value: r.charging ? "Yes" : "No")
                        Prose(m.chargerText.text, warn: m.chargerText.warn).padding(.top, 12)
                    } else {
                        Prose("Plug in a charger to see what it delivers.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct MacPage: View {
    @ObservedObject var m: Monitor
    private func block(_ name: String, _ value: String, _ share: Double?, _ text: String, warn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Heading(name)
                Spacer()
                Text(value).font(.system(size: 15, weight: .medium)).monospacedDigit().foregroundStyle(warn ? Palette.warning : Palette.ink)
            }
            if let share { Bar(share: share, warn: warn) }
            Prose(text)
        }
        .accessibilityElement(children: .combine)
    }
    var body: some View {
        let h = m.mac, due = h.daysUp >= MacHealth.restartAfterDays, tight = h.memoryFree < 15, swapping = h.swapMB > 4096
        let issues = [due, tight, swapping, h.storageLow].filter { $0 }.count
        VStack(alignment: .leading, spacing: 0) {
            Headline(figure: issues == 0 ? "All good" : issues == 1 ? "1 thing to look at" : "\(issues) things to look at", caption: "Checked just now")
            Divide().padding(.vertical, 20)
            block("Memory in use", "\(100 - h.memoryFree)%", Double(100 - h.memoryFree) / 100,
                  tight ? "Memory is tight. Try quitting apps you aren't using." : "\(h.memoryFree)% is free for your apps.", warn: tight)
            Divide().padding(.vertical, 20)
            block("Memory moved to disk", h.swapMB < 1 ? "None" : String(format: "%.0f MB", h.swapMB), nil,
                  swapping ? "Your Mac is using storage as memory, which is slower. A restart clears it." : "A small amount is normal.", warn: swapping)
            Divide().padding(.vertical, 20)
            block("Storage", h.storageFree.formatted(.byteCount(style: .file)) + " free",
                  h.storageTotal > 0 ? 1 - Double(h.storageFree) / Double(h.storageTotal) : nil,
                  h.storageLow ? "Nearly full, which can slow your Mac down." : "Of \(h.storageTotal.formatted(.byteCount(style: .file))) in total.", warn: h.storageLow)
            Divide().padding(.vertical, 20)
            block("Last restart", h.daysUp == 0 ? "Less than a day ago" : h.daysUp == 1 ? "1 day ago" : "\(h.daysUp) days ago", nil,
                  due ? "Your Mac is due for a restart." : "A restart every \(MacHealth.restartAfterDays) days or so keeps things quick.", warn: due)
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
