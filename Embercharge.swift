import SwiftUI
import Charts
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import UserNotifications
import UniformTypeIdentifiers
import ServiceManagement
import Carbon.HIToolbox

// MARK: - Battery readings (read-only)

struct Reading {
    var percent = 0          // same number macOS shows
    var measured = 0         // the battery's own figure; macOS holds 100% for a while after a full charge
    var pluggedIn = false
    var charging = false
    var health = 0.0         // full-charge capacity vs. design, %
    var cycles = 0
    var celsius = 0.0
    var watts = 0.0          // + into the battery, - out of it
    var minutes: Int?        // to full or to empty, if macOS knows
    var fullMAh = 0
    var designMAh = 0
    var ratedCycles: Int?
    var nowMAh = 0
    var voltage = 0          // mV
    var amperage = 0         // mA, + into the battery, - out of it
    var cells: [Int] = []    // mV for each cell
    var made: Date?
    var adapter: Adapter?    // only while plugged in

    struct Adapter: Equatable {
        var watts: Int?, millivolts: Int?, milliamps: Int?, name: String?
    }

    /// Batteries store the date in one of two ways: packed bits, or six digits (day, month, year) as text.
    static func madeDate(_ raw: Int, calendar: Calendar = .current) -> Date? {
        var c = DateComponents()
        if raw > 0, raw < 65536 {
            c.day = raw & 31; c.month = (raw >> 5) & 15; c.year = 1980 + (raw >> 9)
        } else {
            let bytes = (0..<6).map { UInt8((raw >> ($0 * 8)) & 255) }
            guard bytes.allSatisfy({ (48...57).contains($0) }) else { return nil }
            let n = bytes.map { Int($0) - 48 }
            c.day = n[0] * 10 + n[1]; c.month = n[2] * 10 + n[3]; c.year = 2000 + n[4] * 10 + n[5]
        }
        guard let y = c.year, y >= 2005, y <= 2040, let m = c.month, (1...12).contains(m), let d = c.day, (1...31).contains(d) else { return nil }
        return calendar.date(from: c)
    }

    static func now() -> Reading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var raw: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = raw?.takeRetainedValue() as? [String: Any] else { return nil }
        func int(_ k: String) -> Int? { (d[k] as? NSNumber).map { Int($0.int64Value) } }

        var r = Reading()
        r.pluggedIn = d["ExternalConnected"] as? Bool ?? false
        r.charging = d["IsCharging"] as? Bool ?? false
        r.cycles = int("CycleCount") ?? 0
        r.ratedCycles = int("DesignCycleCount9C").flatMap { $0 > 0 ? $0 : nil }
        r.celsius = Double(int("Temperature") ?? 0) / 100
        r.designMAh = int("DesignCapacity") ?? 0
        r.fullMAh = int("AppleRawMaxCapacity") ?? int("MaxCapacity") ?? 0
        if r.designMAh > 0 { r.health = min(100, Double(r.fullMAh) / Double(r.designMAh) * 100) }
        r.voltage = int("Voltage") ?? 0
        r.amperage = int("Amperage") ?? 0
        r.watts = Double(r.voltage) * Double(r.amperage) / 1_000_000
        r.nowMAh = int("AppleRawCurrentCapacity") ?? 0
        let data = d["BatteryData"] as? [String: Any]
        r.cells = (data?["CellVoltage"] as? [NSNumber])?.map(\.intValue).filter { $0 > 0 } ?? []
        if let raw = int("ManufactureDate") ?? (data?["ManufactureDate"] as? NSNumber).map({ Int($0.int64Value) }) { r.made = madeDate(raw) }
        if r.pluggedIn, let a = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            func n(_ k: String) -> Int? { (a[k] as? NSNumber).flatMap { $0.intValue > 0 ? $0.intValue : nil } }
            r.adapter = Adapter(watts: n(kIOPSPowerAdapterWattsKey), millivolts: n("AdapterVoltage") ?? n("Voltage"),
                                milliamps: n(kIOPSPowerAdapterCurrentKey), name: a["Name"] as? String)
        }
        if let cur = int("CurrentCapacity"), let max = int("MaxCapacity"), max > 0 { r.percent = cur * 100 / max }
        r.measured = r.percent
        if let cur = int("AppleRawCurrentCapacity"), r.fullMAh > 0 {
            r.measured = min(100, Int((Double(cur) / Double(r.fullMAh) * 100).rounded()))
        }

        // Prefer the percentage and time estimate macOS itself displays.
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for s in list {
                guard let p = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any],
                      p[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let cur = p[kIOPSCurrentCapacityKey] as? Int,
                      let max = p[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
                r.percent = cur * 100 / max
                let key = r.charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
                if let m = p[key] as? Int, m > 0 { r.minutes = m }
            }
        }
        return r
    }
}

// MARK: - Alerts: each fires once, then re-arms

struct AlertRules {
    enum Alert { case unplug, plugIn }
    private var highSent = false, lowSent = false

    mutating func check(percent: Int, pluggedIn: Bool, limit: Int, low: Int) -> Alert? {
        if !pluggedIn || percent < limit - 2 { highSent = false }
        if pluggedIn || percent > low + 2 { lowSent = false }
        if pluggedIn, percent >= limit, !highSent { highSent = true; return .unplug }
        if !pluggedIn, percent <= low, !lowSent { lowSent = true; return .plugIn }
        return nil
    }
}

/// One-time nudge for people who leave the charge limit off: if the Mac sits plugged in and full
/// for hours, suggest turning the limit on. Shown once, ever, so it never nags.
struct FullNudge {
    static let after = 8 * 3600.0
    var fullSince: Date?       // shortcut: in-memory, so it resets on relaunch; good enough for an 8h timer

    /// True once, when it's time to nudge. `shown` is the persisted "already nudged" flag.
    mutating func check(limiting: Bool, pluggedIn: Bool, percent: Int, shown: Bool, now: Date) -> Bool {
        guard !limiting, pluggedIn, percent >= 100 else { fullSince = nil; return false }
        let since = fullSince ?? now
        fullSince = since
        return !shown && now.timeIntervalSince(since) >= Self.after
    }
}

// MARK: - Charge limiter: the app writes a number, the root helper applies it

struct FullCharge {            // "charge to 100% once"
    var active = false
    private var sawCharger = false

    mutating func start() { active = true; sawCharger = false }
    mutating func update(percent: Int, pluggedIn: Bool) {
        guard active else { return }
        if pluggedIn {
            sawCharger = true
            if percent >= 100 { active = false }
        } else if sawCharger { active = false }
    }
}

/// Calibration, about once a month: charge to 100%, keep it full for an hour, then use it on battery down to 15%.
/// It keeps the percentage macOS shows accurate. It doesn't change how much the battery really holds.
struct Calibration: Codable, Equatable {
    enum Step: String, Codable { case fill, hold, drain }
    var step = Step.fill
    var since = Date()

    static let holdFor = 3600.0
    static let low = 15
    static let every = 30 * 86400.0

    /// What comes next, or nil once it's finished.
    func next(percent: Int, pluggedIn: Bool, now: Date) -> Calibration? {
        switch step {
        case .fill: return pluggedIn && percent >= 100 ? Calibration(step: .hold, since: now) : self
        case .hold:   // unplugged early still counts: it was full
            return !pluggedIn || now.timeIntervalSince(since) >= Self.holdFor ? Calibration(step: .drain, since: now) : self
        case .drain: return !pluggedIn && percent <= Self.low ? nil : self
        }
    }
    /// Full while filling and holding. While running down, plugging in shouldn't top it up again.
    var level: Int { step == .drain ? HeatGuard.pauseLevel : 100 }

    static func due(last: Date?, lastReminder: Date?, now: Date) -> Bool {
        if let last, now.timeIntervalSince(last) < every { return false }
        if let lastReminder, now.timeIntervalSince(lastReminder) < 7 * 86400 { return false }
        return true
    }
}

/// Asks GitHub for the newest release, once a day, only if the user turned it on. Sends nothing about the Mac.
enum UpdateCheck {
    static let api = URL(string: "https://api.github.com/repos/cha-afk/Embercharge/releases/latest")!
    static let every = 86400.0
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    struct Release: Equatable { var version: String, page: URL }

    /// "v2.10" is newer than "2.9", and "2.6.1" than "2.6".
    static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
    static func parse(_ data: Data) -> Release? {
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any], d["draft"] as? Bool != true, d["prerelease"] as? Bool != true,
              let tag = d["tag_name"] as? String, let page = (d["html_url"] as? String).flatMap(URL.init(string:)),
              page.host == "github.com" else { return nil }
        return Release(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV")), page: page)
    }
    /// No cookies, no cache, no details about this Mac: only the request itself.
    static func fetch(_ done: @escaping (Release?) -> Void) {
        let session = URLSession(configuration: .ephemeral)
        var req = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("Embercharge", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        session.dataTask(with: req) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let release = ok ? data.flatMap(parse) : nil
            DispatchQueue.main.async { done(release) }
            session.finishTasksAndInvalidate()
        }.resume()
    }
}

/// Links such as embercharge://charge-full, for Shortcuts, Terminal or launchers.
enum Command: Equatable {
    case chargeFull, limit(Int), limitOn, limitOff, calibrate, stop, panel, dashboard, settings

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "embercharge", let host = url.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch host {
        case "charge-full": self = .chargeFull
        case "calibrate": self = .calibrate
        case "stop": self = .stop
        case "panel", "open": self = .panel
        case "dashboard": self = .dashboard
        case "settings": self = .settings
        case "limit":
            let value = parts.first ?? URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "level" }?.value
            switch value?.lowercased() {
            case "on": self = .limitOn
            case "off": self = .limitOff
            case let v?: guard let n = Int(v), (1...100).contains(n) else { return nil }; self = .limit(min(100, max(50, n)))
            case nil: return nil
            }
        default: return nil
        }
    }
}

/// A keyboard shortcut that works in any app: Option-Command-E opens the panel.
enum HotKey {
    nonisolated(unsafe) static var action: (() -> Void)?
    nonisolated(unsafe) private static var ref: EventHotKeyRef?
    nonisolated(unsafe) private static var handler: EventHandlerRef?

    static func set(_ on: Bool) {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        guard on else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.action?() }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(cmdKey | optionKey), EventHotKeyID(signature: 0x454D_4252, id: 1),
                            GetApplicationEventTarget(), 0, &ref)
    }
}

/// "Ready by 07:30 on weekdays": hold at the limit, then finish charging just before.
struct ReadyBy: Codable, Equatable {
    var on = false
    var minute = 7 * 60 + 30             // minutes after midnight
    var days: Set<Int> = [2, 3, 4, 5, 6] // Calendar weekdays, 1 = Sunday

    static let grace = 1800.0            // keep charging up to 30 minutes past the time
    static let sleepAhead = 12 * 3600.0

    func next(after date: Date, calendar: Calendar = .current) -> Date? {
        guard on else { return nil }
        return days.compactMap {
            calendar.nextDate(after: date, matching: DateComponents(hour: minute / 60, minute: minute % 60, weekday: $0), matchingPolicy: .nextTime)
        }.min()
    }
    /// Deliberately cautious: charging slows down above 80%, and the Mac may be busy.
    static func lead(from percent: Int) -> TimeInterval {
        let p = Double(min(100, max(0, percent)))
        return (max(0, 80 - p) * 1.5 + (100 - max(80, p)) * 2.5 + 15) * 60
    }
    /// The ready time to charge for now, if any. `current` is the one already being charged for:
    /// once started it runs until the time has passed, so the limit doesn't flip back and forth.
    func target(now: Date, percent: Int, current: Date?, calendar: Calendar = .current) -> Date? {
        guard on else { return nil }
        if let current, now < current + Self.grace { return current }
        guard let t = next(after: now - Self.grace, calendar: calendar), now >= t - Self.lead(from: percent) else { return nil }
        return t
    }
    /// The app can't act while the Mac sleeps, so on the charger it starts before sleep instead.
    func targetBeforeSleep(now: Date, pluggedIn: Bool, calendar: Calendar = .current) -> Date? {
        guard pluggedIn, let t = next(after: now, calendar: calendar), t.timeIntervalSince(now) <= Self.sleepAhead else { return nil }
        return t
    }
}

enum ChargeLimit {
    /// Intel Macs stop a little above the level they're given, more after sleep.
    static let overshoot = 3
}

/// "Sailing": on the charger, let the level drift down to a lower point before charging back to the limit,
/// so the battery isn't topped up for every small drop. The Mac runs on charger power in between.
enum Sailing {
    static func topping(_ was: Bool, percent: Int, pluggedIn: Bool, lower: Int, upper: Int) -> Bool {
        guard pluggedIn else { return false }
        if percent <= lower { return true }
        if percent >= upper { return false }
        return was
    }
}

/// Pauses charging while the battery is too hot or too cold. The helper's lowest level is 50%, so it can't pause below that.
enum HeatGuard {
    static let pauseLevel = 50
    static let warmBy = 3.0              // a cold pause ends once it's this many degrees warmer

    static func paused(_ was: Bool, on: Bool, pluggedIn: Bool, celsius: Double, limit: Double, resume: Double) -> Bool {
        guard on, pluggedIn else { return false }
        guard celsius > 0, celsius < 90 else { return was }   // not a believable reading
        return was ? celsius > resume : celsius >= limit
    }
    static func cold(_ was: Bool, on: Bool, pluggedIn: Bool, celsius: Double, limit: Double) -> Bool {
        guard on, pluggedIn else { return false }
        guard celsius > 0, celsius < 90 else { return was }
        return was ? celsius < limit + warmBy : celsius <= limit
    }
}

enum Limiter {
    static let request = "/Library/Application Support/Embercharge/limit"
    static let tool = "/Library/PrivilegedHelperTools/local.embercharge.helper"

    static var installed: Bool {
        FileManager.default.isExecutableFile(atPath: tool) && FileManager.default.isWritableFile(atPath: request)
    }
    static func level(on: Bool, full: Bool, limit: Int) -> Int { on && !full ? min(100, max(50, limit)) : 100 }

    static func ask(_ level: Int) {
        let text = "\(level)\n"
        guard installed, (try? String(contentsOfFile: request, encoding: .utf8)) != text else { return }
        // Written in place: the folder belongs to root, so the file can't be swapped.
        try? Data(text.utf8).write(to: URL(fileURLWithPath: request), options: [])
    }

    /// Shows macOS's own password prompt. Returns an error message, or nil if it worked or was cancelled.
    static func runSetup(_ action: String) -> String? {
        guard let script = Bundle.main.path(forResource: "helper-setup", ofType: "sh") else { return "Setup file is missing." }
        let p = Process(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv",
                       "-e", "do shell script \"/bin/bash \" & quoted form of item 1 of argv & \" \" & quoted form of item 2 of argv & \" \" & quoted form of item 3 of argv with prompt \"Embercharge wants to \" & item 2 of argv & \" its charge limit helper.\" with administrator privileges",
                       "-e", "end run", script, action, String(getuid())]
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return error.localizedDescription }
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return p.terminationStatus == 0 || text.contains("-128") ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - History, kept only on this Mac

struct Sample: Identifiable, Equatable {
    let time: Date, percent: Int
    var charger: Bool? = nil       // unknown for readings saved before version 2
    var id: Date { time }
}

struct History {
    static let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Embercharge")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.csv")
    }()

    static func parse(_ text: String, after cutoff: Date) -> [Sample] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: ",")
            guard f.count == 2 || f.count == 3, let t = Double(f[0]), let p = Int(f[1]) else { return nil }
            let date = Date(timeIntervalSince1970: t)
            return date > cutoff ? Sample(time: date, percent: p, charger: f.count == 3 ? f[2] == "1" : nil) : nil
        }
    }
    static func text(_ samples: [Sample]) -> String {
        samples.map { "\(Int($0.time.timeIntervalSince1970)),\($0.percent)" + ($0.charger.map { $0 ? ",1" : ",0" } ?? "") }.joined(separator: "\n")
    }
    static func load() -> [Sample] {
        parse((try? String(contentsOf: file, encoding: .utf8)) ?? "", after: Date().addingTimeInterval(-86400))
    }
    static func save(_ samples: [Sample]) { try? text(samples).write(to: file, atomically: true, encoding: .utf8) }
}

// MARK: - Long-term battery health: one averaged row per day

struct HealthDay: Identifiable, Equatable {
    var day: String            // yyyy-MM-dd
    var fullMAh: Double        // mean of the day's readings
    var count: Int
    var cycles: Int
    var id: String { day }
    var date: Date { HealthLog.format.date(from: day) ?? .distantPast }
}

enum HealthLog {
    static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static let file = History.file.deletingLastPathComponent().appendingPathComponent("health.csv")

    static func parse(_ text: String) -> [HealthDay] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: ",")
            guard f.count == 4, format.date(from: String(f[0])) != nil,
                  let mah = Double(f[1]), let n = Int(f[2]), n > 0, let c = Int(f[3]) else { return nil }
            return HealthDay(day: String(f[0]), fullMAh: mah, count: n, cycles: c)
        }
    }
    static func text(_ days: [HealthDay]) -> String {
        days.map { "\($0.day),\(String(format: "%.1f", locale: format.locale, $0.fullMAh)),\($0.count),\($0.cycles)" }.joined(separator: "\n")
    }
    static func adding(_ mah: Int, cycles: Int, day: String, to days: [HealthDay]) -> [HealthDay] {
        guard mah > 0 else { return days }
        var out = days
        if let i = out.firstIndex(where: { $0.day == day }) {
            let n = Double(out[i].count)
            out[i].fullMAh = (out[i].fullMAh * n + Double(mah)) / (n + 1)
            out[i].count += 1
            out[i].cycles = cycles
        } else {
            out.append(HealthDay(day: day, fullMAh: Double(mah), count: 1, cycles: cycles))
        }
        return out
    }
    static func load() -> [HealthDay] { parse((try? String(contentsOf: file, encoding: .utf8)) ?? "") }
    static func save(_ days: [HealthDay]) { try? text(days).write(to: file, atomically: true, encoding: .utf8) }
}

// MARK: - Mac health (read-only)

struct MacHealth {
    var memoryFree = 0             // %, same figure as the memory_pressure tool
    var swapMB = 0.0
    var storageFree: Int64 = 0
    var storageTotal: Int64 = 0
    var booted = Date()
    var daysUp: Int { max(0, Int(Date().timeIntervalSince(booted) / 86400)) }
    var storageLow: Bool { storageTotal > 0 && Double(storageFree) / Double(storageTotal) < 0.1 }

    static let restartAfterDays = 14

    static func now() -> MacHealth {
        var h = MacHealth()
        var level: Int32 = 0, n = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &level, &n, nil, 0) == 0 { h.memoryFree = Int(level) }
        var swap = xsw_usage(); n = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &n, nil, 0) == 0 { h.swapMB = Double(swap.xsu_used) / 1_048_576 }
        var boot = timeval(); n = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &n, nil, 0) == 0 { h.booted = Date(timeIntervalSince1970: Double(boot.tv_sec)) }
        if let v = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            h.storageFree = v.volumeAvailableCapacityForImportantUsage ?? 0
            h.storageTotal = Int64(v.volumeTotalCapacity ?? 0)
        }
        return h
    }

    /// Remind at 14 days, then at most once a week until the Mac is restarted.
    static func shouldRemind(daysUp: Int, lastReminder: Date?, now: Date) -> Bool {
        guard daysUp >= restartAfterDays else { return false }
        return lastReminder.map { now.timeIntervalSince($0) >= 7 * 86400 } ?? true
    }
}

// MARK: - Drain detective: what each sleep cost, and what probably woke the Mac

struct SleepRecord: Codable, Identifiable, Equatable {
    var start: Date, end: Date
    var from: Int, to: Int
    var onCharger: Bool
    var wakes: [String: Int]      // friendly reason -> background wake-ups
    var id: Date { start }

    enum Verdict { case charger, normal, raised, high }
    var hours: Double { max(0.01, end.timeIntervalSince(start) / 3600) }
    var drop: Int { max(0, from - to) }
    var wakeCount: Int { wakes.values.reduce(0, +) }

    /// Rule of thumb: a sleeping MacBook should lose well under 1% an hour.
    var verdict: Verdict {
        if onCharger || to > from { return .charger }
        if drop <= 2 || Double(drop) / hours <= 0.7 { return .normal }
        return Double(drop) / hours <= 1.5 ? .raised : .high
    }
    var explanation: String {
        switch verdict {
        case .charger: return "On the charger, so drain can't be measured."
        case .normal: return "Normal for a sleeping Mac."
        case .raised, .high:
            let size = verdict == .high ? "High drain. " : "A little high. "
            guard let top = wakes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), wakeCount >= 3 else {
                return size + "No clear cause in the Mac's log."
            }
            return size + "Probably \(top.key): it caused \(top.value) of \(wakeCount) wake-ups."
        }
    }
}

enum SleepLog {
    static let file = History.file.deletingLastPathComponent().appendingPathComponent("sleeps.json")
    static func load() -> [SleepRecord] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([SleepRecord].self, from: $0) } ?? []
    }
    static func save(_ r: [SleepRecord]) { try? JSONEncoder().encode(r).write(to: file, options: .atomic) }

    static func friendly(_ reason: String) -> String {
        let r = reason.lowercased()
        func has(_ words: String...) -> Bool { words.contains { r.contains($0) } }
        if has("lid") { return "the lid" }
        if has("acattach", "acdetach", "usb-c_plug", "adapter") { return "the charger being plugged in or out" }
        if has("rtc", "maintenance", "alarm") { return "scheduled macOS background work" }
        if has("bluetooth", "blue", "bt.") { return "a Bluetooth device" }
        if has("wlan", "wifi", "wi-fi", "arpt", "network", "tcpkeepalive", "enet") { return "network activity" }
        if has("xhc", "usb", "hid", "useractivity") { return "a keyboard, mouse or USB device" }
        return "an unknown source"
    }

    /// Background wake-ups between start and end, from `pmset -g log` text.
    /// The wake that ended the sleep (within a minute of the end) isn't counted.
    static func wakes(in log: String, from start: Date, to end: Date) -> [String: Int] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var out: [String: Int] = [:]
        for line in log.split(separator: "\n") where line.contains("Wake") {
            let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard parts.count == 5, parts[3] == "DarkWake" || parts[3] == "Wake",
                  let t = f.date(from: parts[0...2].joined(separator: " ")),
                  t > start, t < end.addingTimeInterval(-60),
                  let due = parts[4].range(of: "due to ") else { continue }
            let reason = parts[4][due.upperBound...].components(separatedBy: " Using ")[0]
            out[friendly(reason), default: 0] += 1
        }
        return out
    }

    static func readSystemLog() -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "log"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}

/// An app that has asked macOS not to sleep.
struct Awake: Identifiable, Equatable {
    var name: String, since: Date, screen: Bool
    var id: String { name }

    static func now() -> [Awake] {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return list(all.values.flatMap { $0 }, now: Date())
    }
    /// Only requests held for 10 minutes or more; short ones are routine.
    static func list(_ requests: [[String: Any]], now: Date) -> [Awake] {
        let screenTypes = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]
        let types = screenTypes + ["PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep"]
        var found: [String: Awake] = [:]
        for a in requests {
            guard let type = a["AssertType"] as? String, types.contains(type),
                  (a["AssertLevel"] as? Int ?? 255) != 0,
                  let name = a["Process Name"] as? String, name != "powerd",
                  let since = a["AssertStartWhen"] as? Date, now.timeIntervalSince(since) >= 600 else { continue }
            let screen = screenTypes.contains(type)
            if let old = found[name] {
                found[name] = Awake(name: name, since: min(old.since, since), screen: old.screen || screen)
            } else { found[name] = Awake(name: name, since: since, screen: screen) }
        }
        return found.values.sorted { ($0.since, $0.name) < ($1.since, $1.name) }
    }
}

// MARK: - Unplugged sessions: what each stretch on battery cost

struct Session: Codable, Identifiable, Equatable {
    var start: Date, updated: Date
    var from: Int, to: Int               // battery's own percentage
    var awake = 0.0                      // seconds in use; sleep isn't counted
    var wattSeconds = 0.0
    var apps: [String: Double] = [:]     // app -> processor seconds
    var open = true
    var id: Date { start }

    var watts: Double { awake > 0 ? wattSeconds / awake : 0 }
    var drop: Int { max(0, from - to) }
    /// Share of the processor time used by the apps we can see.
    func busiest(_ n: Int) -> [(name: String, share: Int)] {
        let total = apps.values.reduce(0, +)
        guard total > 0 else { return [] }
        return apps.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(n)
            .map { ($0.key, Int(($0.value / total * 100).rounded())) }.filter { $0.1 > 0 }
    }
}

struct SessionTracker {
    enum Comparison: Equatable { case tooEarly, usual(Double), higher(Double), lower(Double) }
    static let file = History.file.deletingLastPathComponent().appendingPathComponent("sessions.json")
    static let longestGap = 120.0        // a longer gap means the Mac slept or the app was closed
    static let shortest = 900.0          // sessions under 15 minutes of use aren't kept

    var sessions: [Session] = []
    private var lastSample: Date?

    init(_ sessions: [Session] = []) { self.sessions = sessions }
    static func load() -> SessionTracker {
        SessionTracker((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Session].self, from: $0) } ?? [])
    }
    func save() { try? JSONEncoder().encode(sessions).write(to: Self.file, options: .atomic) }

    private mutating func close() {
        guard var s = sessions.last, s.open else { return }
        sessions.removeLast()
        guard s.awake >= Self.shortest else { return }
        s.open = false
        s.apps = Dictionary(uniqueKeysWithValues: s.apps.sorted { $0.value > $1.value }.prefix(8).map { ($0.key, $0.value) })
        sessions = Array((sessions + [s]).suffix(100))
    }

    mutating func add(now: Date, pluggedIn: Bool, percent: Int, watts: Double, apps: [String: Double]) {
        let gap = lastSample.map { now.timeIntervalSince($0) }
        lastSample = now
        if pluggedIn { close(); return }
        let continuous = gap.map { $0 > 0 && $0 <= Self.longestGap } ?? false
        // It must have been charged while we weren't looking.
        if !continuous, let s = sessions.last, s.open, percent > s.to + 3 { close() }
        guard var s = sessions.last, s.open else {
            sessions.append(Session(start: now, updated: now, from: percent, to: percent))
            return
        }
        if continuous, let gap {
            s.awake += gap
            s.wattSeconds += max(0, -watts) * gap
            s.apps.merge(apps, uniquingKeysWith: +)
        }
        s.updated = now
        s.to = percent
        sessions[sessions.count - 1] = s
    }

    /// Against the middle value of earlier finished sessions with at least 30 minutes of use.
    func compare(_ s: Session) -> Comparison {
        let past = sessions.filter { !$0.open && $0.start < s.start && $0.awake >= 1800 }.suffix(20).map(\.watts).sorted()
        guard past.count >= 3, s.awake >= 600 else { return .tooEarly }
        let mid = past.count / 2
        let usual = past.count % 2 == 1 ? past[mid] : (past[mid - 1] + past[mid]) / 2
        if s.watts > usual * 1.25 { return .higher(usual) }
        return s.watts < usual * 0.75 ? .lower(usual) : .usual(usual)
    }
}

/// Processor time per app since the last call. Only sees this user's own processes.
final class AppUsage {
    private struct Key: Hashable { let pid: pid_t, started: UInt64 }
    private var last: [Key: UInt64] = [:]
    private var names: [Key: String] = [:]
    private let toSeconds: Double = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom) / 1e9
    }()

    /// Helpers count towards their app: ".../Google Chrome.app/.../Google Chrome Helper" is "Google Chrome".
    static func name(for path: String) -> String {
        let system = ["/System/Library/", "/System/iOSSupport/", "/System/Volumes/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/"]
        if system.contains(where: path.hasPrefix), !path.hasPrefix("/usr/local/") { return "macOS" }
        let parts = path.split(separator: "/")
        if let app = parts.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        return parts.last.map(String.init) ?? "Unknown"
    }

    func reset() { last = [:]; names = [:] }

    func sample() -> [String: Double] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var now: [Key: UInt64] = [:], seen: [Key: String] = [:], out: [String: Double] = [:]
        let first = last.isEmpty
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var u = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &u) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard ok == 0 else { continue }
            let key = Key(pid: pid, started: u.ri_proc_start_abstime), used = u.ri_user_time + u.ri_system_time
            now[key] = used
            var name = names[key]
            if name == nil {
                var b = [CChar](repeating: 0, count: 4096)
                name = proc_pidpath(pid, &b, UInt32(b.count)) > 0 ? Self.name(for: String(cString: b)) : "Unknown"
            }
            seen[key] = name
            // A process that appeared since the last call has used all its time since then.
            let before = last[key] ?? 0
            if !first, used > before { out[name!, default: 0] += Double(used - before) * toSeconds }
        }
        last = now; names = seen
        return out
    }
}

// MARK: - Charger check

struct ChargerCheck {
    enum Verdict: Equatable { case unplugged, checking, draining(Double), aboveLimit, unknownPower, tight, good }
    private(set) var recent: [Double] = []      // battery watts while plugged in, newest last
    var typicalUse = UserDefaults.standard.double(forKey: "typicalUse")   // measured on battery
    var peakUse = UserDefaults.standard.double(forKey: "peakUse")

    static func chargerWatts() -> Int? {
        let d = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
        return (d?[kIOPSPowerAdapterWattsKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
    }

    /// Called about every 30 seconds.
    mutating func add(_ r: Reading) {
        if r.pluggedIn {
            recent = Array((recent + [r.watts]).suffix(4))
        } else {
            recent = []
            let use = -r.watts
            guard use > 0.5 else { return }
            typicalUse = typicalUse == 0 ? use : typicalUse * 0.98 + use * 0.02
            peakUse = max(peakUse * 0.9995, use)
        }
    }

    func verdict(pluggedIn: Bool, watts: Int?, aboveLimit: Bool) -> Verdict {
        guard pluggedIn else { return .unplugged }
        guard recent.count == 4 else { return .checking }
        // Above the charge limit the Mac may use the battery on purpose.
        if aboveLimit { return .aboveLimit }
        // All four readings must show a real loss, so a short spike doesn't count.
        if recent.allSatisfy({ $0 < -2 }) { return .draining(-recent.reduce(0, +) / 4) }
        guard let watts else { return .unknownPower }
        return Double(watts) < peakUse * 1.1 ? .tight : .good
    }
}

// MARK: - Model

final class Monitor: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var reading = Reading()
    @Published var samples: [Sample] = []
    @Published var healthDays: [HealthDay] = []
    @Published var mac = MacHealth.now()
    @Published var sleeps: [SleepRecord] = []
    @Published var awake = Awake.now()
    @Published var charger = ChargerCheck()
    @Published var chargerWatts = ChargerCheck.chargerWatts()
    @Published var tracker = SessionTracker()
    private let usage = AppUsage()
    private var sessionsSaved = Date.distantPast
    private var sleepStart: (time: Date, reading: Reading)?
    private var lastPowerSample = Date.distantPast
    private var weakChargerSent = false
    @Published var restartReminder: Bool { didSet { store(restartReminder, "restartReminder") } }
    @Published var notificationsAllowed = true
    @Published var limit: Double { didSet { store(limit, "limit"); updateSail(); applyLimit() } }
    @Published var limiterOn: Bool { didSet { store(limiterOn, "limiterOn"); applyLimit() } }
    @Published var sailOn: Bool { didSet { store(sailOn, "sailOn"); updateSail(); applyLimit() } }
    @Published var sailGap: Double { didSet { store(sailGap, "sailGap"); updateSail(); applyLimit() } }
    @Published var topping = false { didSet { if topping != oldValue { applyLimit() } } }
    @Published var keepAfterQuit: Bool { didSet { store(keepAfterQuit, "keepAfterQuit") } }
    @Published var full = FullCharge() { didSet { if full.active != oldValue.active { applyLimit() } } }
    @Published var ready = ReadyBy() {
        didSet {
            guard ready != oldValue else { return }
            if live, let d = try? JSONEncoder().encode(ready) { UserDefaults.standard.set(d, forKey: "readyBy") }
            readyTarget = nil
            updateReady()
        }
    }
    @Published var readyTarget: Date? { didSet { if (readyTarget == nil) != (oldValue == nil) { applyLimit() } } }
    @Published var heatOn: Bool { didSet { store(heatOn, "heatOn"); updateHeat() } }
    @Published var heatLimit: Double {
        didSet { store(heatLimit, "heatLimit"); if heatResume >= heatLimit { heatResume = heatLimit - 1 }; updateHeat() }
    }
    @Published var heatResume: Double { didSet { store(heatResume, "heatResume"); updateHeat() } }
    @Published var coldOn: Bool { didSet { store(coldOn, "coldOn"); updateHeat() } }
    @Published var coldLimit: Double { didSet { store(coldLimit, "coldLimit"); updateHeat() } }
    @Published var heatPaused = false { didSet { if heatPaused != oldValue { applyLimit() } } }   // too hot or too cold
    @Published var coldPaused = false
    @Published var menuStyle: MenuStyle { didSet { store(menuStyle.rawValue, "menuStyle") } }
    @Published var lowAlert: Double { didSet { store(lowAlert, "lowAlert") } }
    @Published var limitAlert: Bool { didSet { store(limitAlert, "limitAlert") } }
    @Published var plugAlert: Bool { didSet { store(plugAlert, "plugAlert") } }
    @Published var alertSound: String {
        didSet { store(alertSound, "alertSound"); if live, alertSound != oldValue { Self.play(alertSound) } }
    }
    private var lastPlugged: Bool?
    @Published var calibration: Calibration? {
        didSet {
            guard calibration != oldValue else { return }
            if live { UserDefaults.standard.set(calibration.flatMap { try? JSONEncoder().encode($0) }, forKey: "calibration") }
            if calibration?.level != oldValue?.level { applyLimit() }
        }
    }
    @Published var calibrationReminder: Bool { didSet { store(calibrationReminder, "calibrationReminder") } }
    @Published var hotKeyOn: Bool { didSet { store(hotKeyOn, "hotKeyOn"); if live { HotKey.set(hotKeyOn) } } }
    @Published var updateCheck: Bool {
        didSet { store(updateCheck, "updateCheck"); if updateCheck { checkForUpdate(force: true) } else { available = nil } }
    }
    @Published var available: UpdateCheck.Release?
    @Published var checkedAt: Date? = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
    @Published var checkFailed = false

    func checkForUpdate(force: Bool = false) {
        guard live, updateCheck else { return }
        if !force, let t = checkedAt, Date().timeIntervalSince(t) < UpdateCheck.every { return }
        checkedAt = Date()
        UserDefaults.standard.set(checkedAt, forKey: "lastUpdateCheck")
        UpdateCheck.fetch { [weak self] r in
            guard let self, self.updateCheck else { return }
            self.checkFailed = r == nil
            guard let r else { return }
            self.available = UpdateCheck.newer(r.version, than: UpdateCheck.current) ? r : nil
            if let a = self.available, UserDefaults.standard.string(forKey: "updateNotified") != a.version {
                UserDefaults.standard.set(a.version, forKey: "updateNotified")
                self.notify("Embercharge \(a.version) is available", "Open the panel to download it.")
            }
        }
    }
    var lastCalibration: Date? { UserDefaults.standard.object(forKey: "lastCalibration") as? Date }
    static let sounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]
    static func play(_ sound: String) { if sound != "Default", sound != "None" { NSSound(named: sound)?.play() } }
    @Published var installed = Limiter.installed
    @Published var hardwareLimit = Int(smc_get_limit())   // -1: this Mac doesn't have the control
    @Published var settingUp = false
    @Published var setupError: String?
    @Published var notApplied = false
    private let live: Bool
    @Published var alertsOn: Bool { didSet { store(alertsOn, "alertsOn") } }
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?

    func setOpenAtLogin(_ on: Bool) {
        loginError = nil
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch { loginError = "macOS didn't accept this. You can change it in System Settings > General > Login Items." }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
    static let shared = Monitor(live: true)
    private var rules = AlertRules()
    private var fullNudge = FullNudge()
    private var timer: Timer?

    init(live: Bool) {
        UserDefaults.standard.register(defaults: ["limit": 80.0, "alertsOn": true, "restartReminder": true, "heatLimit": 38.0,
                                                  "heatResume": 35.0, "coldLimit": 10.0, "sailGap": 10.0, "lowAlert": 20.0, "alertSound": "Default"])
        let u = UserDefaults.standard
        sailOn = u.bool(forKey: "sailOn")
        sailGap = u.double(forKey: "sailGap")
        heatResume = u.double(forKey: "heatResume")
        coldOn = u.bool(forKey: "coldOn")
        coldLimit = u.double(forKey: "coldLimit")
        menuStyle = MenuStyle(rawValue: u.string(forKey: "menuStyle") ?? "") ?? .ringPercent
        lowAlert = u.double(forKey: "lowAlert")
        limitAlert = u.bool(forKey: "limitAlert")
        plugAlert = u.bool(forKey: "plugAlert")
        alertSound = u.string(forKey: "alertSound") ?? "Default"
        calibrationReminder = u.bool(forKey: "calibrationReminder")
        hotKeyOn = u.bool(forKey: "hotKeyOn")
        updateCheck = u.bool(forKey: "updateCheck")
        limit = UserDefaults.standard.double(forKey: "limit")
        alertsOn = UserDefaults.standard.bool(forKey: "alertsOn")
        limiterOn = UserDefaults.standard.bool(forKey: "limiterOn")
        keepAfterQuit = UserDefaults.standard.bool(forKey: "keepAfterQuit")
        restartReminder = UserDefaults.standard.bool(forKey: "restartReminder")
        heatOn = UserDefaults.standard.bool(forKey: "heatOn")
        heatLimit = UserDefaults.standard.double(forKey: "heatLimit")
        self.live = live
        super.init()
        samples = History.load()
        healthDays = HealthLog.load()
        if let d = UserDefaults.standard.data(forKey: "calibration") { calibration = try? JSONDecoder().decode(Calibration.self, from: d) }
        if let d = UserDefaults.standard.data(forKey: "readyBy"), let r = try? JSONDecoder().decode(ReadyBy.self, from: d) { ready = r }
        sleeps = SleepLog.load()
        tracker = SessionTracker.load()
        if let r = Reading.now() { reading = r }
        guard live else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { self.notificationsAllowed = ok }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            Limiter.ask(self.keepAfterQuit ? self.normalLevel : 100)   // never leave a heat pause behind
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sleepStart = Reading.now().map { (Date(), $0) }
            self?.prepareForSleep()
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.readyTarget = nil   // started early only because of the sleep; decide again now
            self?.refresh()
            self?.woke()
        }
        refresh()
        applyLimit()
        // Open at login by default once, when installed in Applications; the switch in Settings turns it off.
        if !UserDefaults.standard.bool(forKey: "loginAsked"), Bundle.main.bundlePath.hasPrefix("/Applications/") {
            UserDefaults.standard.set(true, forKey: "loginAsked")
            setOpenAtLogin(true)
        }
        HotKey.action = { MainActor.assumeIsolated { Windows.shared.show(.panel) } }
        HotKey.set(hotKeyOn)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 5
        // React at once when the charger goes in or out, instead of at the next 30-second check.
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let m = Unmanaged<Monitor>.fromOpaque(ctx).takeUnretainedValue()
            if Reading.now()?.pluggedIn != m.reading.pluggedIn { m.refresh() }
        }, me)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    private func store(_ value: Any, _ key: String) { if live { UserDefaults.standard.set(value, forKey: key) } }   // previews never save

    func updateHeat() {
        let r = reading
        let hot = HeatGuard.paused(heatPaused && !coldPaused, on: heatOn && installed, pluggedIn: r.pluggedIn, celsius: r.celsius, limit: heatLimit, resume: heatResume)
        let cold = HeatGuard.cold(coldPaused, on: coldOn && installed, pluggedIn: r.pluggedIn, celsius: r.celsius, limit: coldLimit)
        coldPaused = cold && !hot
        heatPaused = hot || cold
    }

    func updateSail() {
        topping = Sailing.topping(topping, percent: reading.percent, pluggedIn: reading.pluggedIn, lower: sailLower, upper: Int(limit))
    }

    func updateReady() {
        readyTarget = limiting ? ready.target(now: Date(), percent: reading.percent, current: readyTarget) : nil
    }

    private func prepareForSleep() {
        guard installed, let r = Reading.now() else { return }
        // Nothing could end a heat pause during sleep, and a sleeping Mac cools down by itself.
        let wasPaused = heatPaused
        heatPaused = false; coldPaused = false
        let target = limiting ? ready.targetBeforeSleep(now: Date(), pluggedIn: r.pluggedIn) : nil
        if let target { readyTarget = target }
        guard wasPaused || target != nil else { return }
        Limiter.ask(wantedLevel)
        // macOS waits for this before sleeping; give the helper a moment to apply it.
        let deadline = Date() + 12
        while Int(smc_get_limit()) != wantedLevel, Date() < deadline { usleep(250_000) }
    }

    private func woke() {
        guard let began = sleepStart else { return }
        sleepStart = nil
        let end = Date()
        guard end.timeIntervalSince(began.time) >= 1800 else { return }   // naps under 30 minutes say little
        // Give the battery reading and the log a moment to catch up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard Date().timeIntervalSince(end) < 60, let r = Reading.now() else { return }   // it went back to sleep
            DispatchQueue.global(qos: .utility).async {
                let wakes = SleepLog.wakes(in: SleepLog.readSystemLog(), from: began.time, to: end)
                DispatchQueue.main.async {
                    guard let self else { return }
                    let record = SleepRecord(start: began.time, end: end, from: began.reading.measured, to: r.measured,
                                             onCharger: began.reading.pluggedIn || r.pluggedIn, wakes: wakes)
                    self.sleeps = Array((self.sleeps + [record]).suffix(60))
                    SleepLog.save(self.sleeps)
                }
            }
        }
    }

    @Published var reportError: String?

    func saveReport() {
        reportError = nil
        let r = reading, days = healthDays
        DispatchQueue.global(qos: .userInitiated).async {
            let condition = BatteryReport.readCondition()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.pdf]
                    panel.nameFieldStringValue = "Battery report \(HealthLog.format.string(from: Date())).pdf"
                    NSApp.activate(ignoringOtherApps: true)
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    if BatteryReport.make(reading: r, days: days, condition: condition).write(to: url) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else { self.reportError = "The report couldn't be saved there. Try another folder." }
                }
            }
        }
    }

    var chargerVerdict: ChargerCheck.Verdict {
        charger.verdict(pluggedIn: reading.pluggedIn, watts: chargerWatts,
                        aboveLimit: heatPaused || (limiting && !lifted && reading.percent > normalLevel))
    }

    private func trackSession(_ r: Reading) {
        var apps: [String: Double] = [:]
        if r.pluggedIn { usage.reset() } else { apps = usage.sample() }
        var t = tracker
        t.add(now: Date(), pluggedIn: r.pluggedIn, percent: r.measured, watts: r.watts, apps: apps)
        guard t.sessions != tracker.sessions || !r.pluggedIn else { tracker = t; return }
        let changed = t.sessions.count != tracker.sessions.count || t.sessions.last?.open != tracker.sessions.last?.open
        tracker = t
        if changed || Date().timeIntervalSince(sessionsSaved) >= 120 {
            sessionsSaved = Date()
            tracker.save()
        }
    }

    private func checkCharger(_ r: Reading) {
        chargerWatts = ChargerCheck.chargerWatts()
        // Opening the panel also refreshes; keep the samples evenly spaced.
        guard Date().timeIntervalSince(lastPowerSample) >= 20 else { return }
        lastPowerSample = Date()
        charger.add(r)
        trackSession(r)
        UserDefaults.standard.set(charger.typicalUse, forKey: "typicalUse")
        UserDefaults.standard.set(charger.peakUse, forKey: "peakUse")
        if !r.pluggedIn { weakChargerSent = false }
        if case .draining(let w) = chargerVerdict, alertsOn, !weakChargerSent {
            weakChargerSent = true
            notify("Your charger can't keep up", String(format: "The battery is losing about %.0f W while plugged in.", w))
        }
    }

    var limiting: Bool { installed && limiterOn }
    var lifted: Bool { full.active || readyTarget != nil || calibration != nil }
    var wantedLevel: Int { heatPaused ? HeatGuard.pauseLevel : calibration?.level ?? normalLevel }

    func startCalibration() {
        full.active = false
        calibration = Calibration(step: .fill, since: Date())
        updateCalibration()
    }

    func updateCalibration(now: Date = Date()) {
        guard let c = calibration else { return }
        let n = c.next(percent: reading.percent, pluggedIn: reading.pluggedIn, now: now)
        guard n != c else { return }
        calibration = n
        guard live else { return }
        switch n?.step {
        case nil:
            UserDefaults.standard.set(now, forKey: "lastCalibration")
            notify("Calibration done", "Plug in the charger. Embercharge goes back to your usual limit.")
        case .hold: notify("Battery full", "Keep the charger plugged in for an hour.")
        case .drain: notify("Unplug the charger now", "Use your Mac on battery until it reaches \(Calibration.low)%.")
        case .fill: break
        }
    }

    /// What a link asks for.
    func perform(_ c: Command) {
        switch c {
        case .chargeFull: full.start()
        case .limit(let n): limit = Double(n); limiterOn = true
        case .limitOn: limiterOn = true
        case .limitOff: limiterOn = false
        case .calibrate: startCalibration()
        case .stop: full.active = false; calibration = nil
        case .panel: MainActor.assumeIsolated { Windows.shared.show(.panel) }
        case .dashboard: MainActor.assumeIsolated { Windows.shared.show(.dashboard) }
        case .settings: MainActor.assumeIsolated { Windows.shared.show(.settings) }
        }
        refresh()
    }
    var normalLevel: Int { sailing && !topping ? sailLower : Limiter.level(on: limiting, full: lifted, limit: Int(limit)) }
    var sailLower: Int { max(HeatGuard.pauseLevel, Int(limit) - Int(sailGap)) }
    var sailing: Bool { limiting && sailOn && !lifted && sailLower < Int(limit) }

    func applyLimit() {
        guard live, installed else { return }
        Limiter.ask(wantedLevel)
        // The helper normally reacts within seconds; launchd may make it wait up to 10.
        for delay in [2.0, 20.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.hardwareLimit = Int(smc_get_limit())
                self.notApplied = delay > 10 && self.installed && self.hardwareLimit != self.wantedLevel
            }
        }
    }

    func setup(_ action: String) {
        settingUp = true; setupError = nil
        if action == "uninstall" { limiterOn = false }
        DispatchQueue.global().async {
            let error = Limiter.runSetup(action)
            DispatchQueue.main.async {
                self.settingUp = false
                self.setupError = error
                self.installed = Limiter.installed
                self.notApplied = false
                self.hardwareLimit = Int(smc_get_limit())
                self.applyLimit()
            }
        }
    }

    func refresh() {
        guard let r = Reading.now() else { return }
        reading = r
        installed = Limiter.installed
        hardwareLimit = Int(smc_get_limit())
        full.update(percent: r.percent, pluggedIn: r.pluggedIn)
        updateHeat()
        updateReady()
        updateSail()
        updateCalibration()
        if hardwareLimit == wantedLevel { notApplied = false }
        mac = MacHealth.now()
        awake = Awake.now()
        guard live else { return }   // previews never save, notify or record
        if let was = lastPlugged, was != r.pluggedIn, alertsOn, plugAlert {
            notify(r.pluggedIn ? "Charger connected" : "Charger disconnected", "Battery at \(r.percent)%.")
        }
        lastPlugged = r.pluggedIn
        if samples.last.map({ Date().timeIntervalSince($0.time) >= 120 }) ?? true {
            let cutoff = Date().addingTimeInterval(-86400)
            samples = samples.filter { $0.time > cutoff } + [Sample(time: Date(), percent: r.percent, charger: r.pluggedIn)]
            History.save(samples)
            healthDays = HealthLog.adding(r.fullMAh, cycles: r.cycles, day: HealthLog.format.string(from: Date()), to: healthDays)
            HealthLog.save(healthDays)
        }
        checkCharger(r)
        if restartReminder, MacHealth.shouldRemind(daysUp: mac.daysUp, lastReminder: UserDefaults.standard.object(forKey: "lastRestartReminder") as? Date, now: Date()) {
            UserDefaults.standard.set(Date(), forKey: "lastRestartReminder")
            notify("Time for a restart", "Your Mac has been on for \(mac.daysUp) days. A restart can clear up slowdowns.")
        }
        checkForUpdate()
        if hardwareLimit >= 0, fullNudge.check(limiting: limiting, pluggedIn: r.pluggedIn, percent: r.percent,
                           shown: UserDefaults.standard.bool(forKey: "fullNudgeShown"), now: Date()) {
            UserDefaults.standard.set(true, forKey: "fullNudgeShown")
            notify("Your battery stays full all day", "Turn on the charge limit in Embercharge to slow battery wear.")
        }
        if calibrationReminder, calibration == nil, Calibration.due(last: lastCalibration, lastReminder: UserDefaults.standard.object(forKey: "lastCalibrationReminder") as? Date, now: Date()) {
            UserDefaults.standard.set(Date(), forKey: "lastCalibrationReminder")
            notify("Time to calibrate the battery", "It keeps the percentage accurate. Start it from the Battery health page.")
        }
        guard alertsOn else { return }
        // With the limit on, there's no need to unplug, so that alert is only sent if asked for.
        let high = limiting ? (limitAlert ? Int(limit) : 101) : Int(limit)
        switch rules.check(percent: r.percent, pluggedIn: r.pluggedIn, limit: high, low: Int(lowAlert)) {
        case .unplug: limiting ? notify("Charged to \(r.percent)%", "Charging has stopped at your limit.") : notify("Battery at \(r.percent)%", "You can unplug the charger now.")
        case .plugIn: notify("Battery at \(r.percent)%", "Time to plug in the charger.")
        case nil: break
        }
    }

    /// Re-reads whether banners are allowed. Settings calls this on appear, so the warning clears once the user turns them on.
    func recheckNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            DispatchQueue.main.async { self.notificationsAllowed = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional }
        }
    }

    private func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = alertSound == "Default" ? .default : nil
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        if alertSound == "Default" { if !notificationsAllowed { NSSound(named: "Glass")?.play() } } else { Self.play(alertSound) }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    var status: String {
        let r = reading
        let time = r.minutes.map { " · \($0 / 60)h \($0 % 60)m" } ?? ""
        if heatPaused, r.pluggedIn, !r.charging { return String(format: "Charging paused, battery is %.0f °C", r.celsius) }
        if r.charging { return "Charging" + (time.isEmpty ? "" : time + " to full") }
        if r.pluggedIn {
            if r.watts < -1 { return "Plugged in, but using the battery" }
            if sailing, !topping, r.percent > sailLower { return "Sailing on charger power" }
            return limiting && !lifted && r.percent >= Int(limit) - 5 ? "Holding near \(Int(limit))% on charger power" : "Plugged in, not charging"
        }
        return "On battery" + (time.isEmpty ? "" : time + " left")
    }
}

// MARK: - Interface

/// Opening the app again while it's running shows the panel in a normal window.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openLink(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    @objc func openLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text), let c = Command(url) else { return }
        Monitor.shared.perform(c)
    }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Windows.shared.show(.panel)
        return false
    }
}

// MARK: - Battery report: one page to share. No serial number, names or file paths.

struct BatteryReport {
    enum Grade: String { case excellent = "Excellent", good = "Good", worn = "Worn", replace = "Replace soon", service = "Needs service" }
    enum Condition: String { case normal = "Normal", service = "Service recommended", unknown = "Not reported" }

    var date = Date()
    var model = "", chip = "", system = ""
    var condition = Condition.unknown
    var fullMAh = 0.0, designMAh = 0
    var cycles = 0, ratedCycles: Int?
    var days: [HealthDay] = []

    var capacity: Double { designMAh > 0 ? min(100, fullMAh / Double(designMAh) * 100) : 0 }
    var grade: Grade { Self.grade(capacity: capacity, condition: condition) }

    static func grade(capacity: Double, condition: Condition) -> Grade {
        if condition == .service { return .service }
        switch capacity {
        case 90...: return .excellent
        case 80..<90: return .good
        case 70..<80: return .worn
        default: return .replace
        }
    }
    var summary: String {
        switch grade {
        case .excellent: return "Holds close to its original charge."
        case .good: return "Normal wear. It still holds most of its original charge."
        case .worn: return "Noticeably shorter battery life than when new."
        case .replace: return "Much shorter battery life than when new. Plan for a replacement."
        case .service: return "macOS recommends having this battery serviced."
        }
    }
    /// Change in capacity between the first and last week recorded, once there are two weeks to compare.
    var trend: Double? {
        guard designMAh > 0, let a = days.first, let b = days.last, days.count >= 10,
              b.date.timeIntervalSince(a.date) >= 13 * 86400 else { return nil }
        func mean(_ d: ArraySlice<HealthDay>) -> Double { d.map(\.fullMAh).reduce(0, +) / Double(d.count) }
        return (mean(days.suffix(5)) - mean(days.prefix(5))) / Double(designMAh) * 100
    }

    static func sysctl(_ name: String) -> String {
        var n = 0
        guard sysctlbyname(name, nil, &n, nil, 0) == 0, n > 0 else { return "" }
        var b = [CChar](repeating: 0, count: n)
        return sysctlbyname(name, &b, &n, nil, 0) == 0 ? String(cString: b) : ""
    }
    static func parseCondition(_ data: Data) -> Condition {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = top["SPPowerDataType"] as? [[String: Any]],
              let h = items.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first?["sppower_battery_health"] as? String
        else { return .unknown }
        return h == "Good" || h == "Normal" ? .normal : .service
    }
    static func readCondition() -> Condition {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPPowerDataType", "-json"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return .unknown }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parseCondition(d)
    }
    static func make(reading r: Reading, days: [HealthDay], condition: Condition) -> BatteryReport {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var out = BatteryReport(model: sysctl("hw.model"), chip: sysctl("machdep.cpu.brand_string"),
                                system: "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""),
                                condition: condition, designMAh: r.designMAh, cycles: r.cycles, ratedCycles: r.ratedCycles, days: days)
        // Today's average is steadier than a single reading.
        out.fullMAh = days.last.flatMap { $0.day == HealthLog.format.string(from: Date()) ? $0.fullMAh : nil } ?? Double(r.fullMAh)
        return out
    }

    @MainActor func write(to url: URL) -> Bool {
        let renderer = ImageRenderer(content: ReportPage(r: self).environment(\.colorScheme, .light))
        var ok = false
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let c = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: "Battery report"] as CFDictionary) else { return }
            c.beginPDFPage(nil); draw(c); c.endPDFPage(); c.closePDF()
            ok = true
        }
        return ok && FileManager.default.fileExists(atPath: url.path)
    }
}

struct ReportPage: View {
    let r: BatteryReport
    private let grey = Color(white: 0.4), accent = Color(red: 0.05, green: 0.5, blue: 0.55)
    private var gradeColor: Color {
        switch r.grade {
        case .excellent, .good: return accent
        case .worn: return Color(red: 0.75, green: 0.45, blue: 0)
        case .replace, .service: return Color(red: 0.75, green: 0.15, blue: 0.1)
        }
    }
    private func row(_ name: String, _ value: String) -> some View {
        VStack(spacing: 8) {
            HStack { Text(name).foregroundStyle(grey); Spacer(); Text(value).fontWeight(.medium).monospacedDigit() }
            Rectangle().fill(Color(white: 0.88)).frame(height: 1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Battery report").font(.system(size: 28, weight: .bold))
                Text(r.date.formatted(date: .long, time: .omitted)).foregroundStyle(grey)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(String(format: "%.0f%%", r.capacity)).font(.system(size: 60, weight: .bold, design: .rounded))
                    Text(r.grade.rawValue).font(.system(size: 24, weight: .semibold)).foregroundStyle(gradeColor)
                }
                Text("of its original capacity").foregroundStyle(grey)
                Text(r.summary).padding(.top, 4)
            }
            VStack(spacing: 8) {
                row("Full charge now", String(format: "%.0f mAh", r.fullMAh))
                row("Full charge when new", "\(r.designMAh) mAh")
                row("Charge cycles", r.ratedCycles.map { "\(r.cycles) of \($0) rated" } ?? "\(r.cycles)")
                row("Condition reported by macOS", r.condition.rawValue)
                row("Mac model", r.model)
                row("Processor", r.chip)
                row("System", r.system)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Capacity over time").fontWeight(.semibold)
                if let t = r.trend, let first = r.days.first {
                    Chart(r.days) { d in
                        LineMark(x: .value("Day", d.date), y: .value("Capacity", d.fullMAh / Double(r.designMAh) * 100)).foregroundStyle(accent)
                    }
                    .chartYScale(domain: 60...100).chartYAxis { AxisMarks(values: [60, 80, 100]) }
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                    .frame(height: 130)
                    Text(String(format: "%+.1f points since ", t) + first.date.formatted(date: .long, time: .omitted) + ".")
                } else {
                    Text(r.days.first.map { "Recording began on \($0.date.formatted(date: .long, time: .omitted)). It takes at least two weeks to show a trend." }
                         ?? "No history recorded yet.").foregroundStyle(grey)
                }
            }
            Spacer(minLength: 0)
            Text("Made with Embercharge from this Mac's own battery readings. Capacity can vary by a few points from day to day. To check it yourself, open System Settings > Battery, or System Information > Power, on the Mac.")
                .font(.system(size: 10)).foregroundStyle(grey).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13)).foregroundStyle(Color.black)
        .padding(48)
        .frame(width: 595, height: 842, alignment: .topLeading)   // A4
        .background(Color.white)
    }
}

struct EmberchargeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var m = Monitor.shared
    var body: some Scene {
        // Hidden from the menu bar, the app still opens its panel when opened again from Applications.
        MenuBarExtra(isInserted: Binding(get: { m.menuStyle != .hidden }, set: { if !$0 { m.menuStyle = .hidden } })) {
            MainPanel(m: m)
        } label: {
            Image(nsImage: MenuIcon.label(style: m.menuStyle, percent: m.reading.percent, minutes: m.reading.minutes, state: m.chargeState))
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Entry point, with small test modes

func selfTest() -> Bool {
    var r = AlertRules(), ok = true
    func expect(_ name: String, _ got: AlertRules.Alert?, _ want: AlertRules.Alert?) {
        print(got == want ? "PASS" : "FAIL", name); if got != want { ok = false }
    }
    func c(_ p: Int, _ plugged: Bool) -> AlertRules.Alert? { r.check(percent: p, pluggedIn: plugged, limit: 80, low: 20) }
    expect("79% plugged in: quiet", c(79, true), nil)
    expect("80% plugged in: unplug alert", c(80, true), .unplug)
    expect("81% plugged in: no repeat", c(81, true), nil)
    expect("79% plugged in: no repeat on wobble", c(79, true), nil)
    expect("80% again: still no repeat", c(80, true), nil)
    expect("85% on battery: quiet", c(85, false), nil)
    expect("plugged in again at 85%: alert re-armed", c(85, true), .unplug)
    expect("21% on battery: quiet", c(21, false), nil)
    expect("20% on battery: plug-in alert", c(20, false), .plugIn)
    expect("19% on battery: no repeat", c(19, false), nil)
    expect("19% plugged in: quiet", c(19, true), nil)
    expect("20% on battery again: alert re-armed", c(20, false), .plugIn)
    func same<T: Equatable>(_ name: String, _ got: T, _ want: T) {
        print(got == want ? "PASS" : "FAIL", name); if got != want { ok = false }
    }
    same("limiter off: 100", Limiter.level(on: false, full: false, limit: 80), 100)
    same("limiter on: 80", Limiter.level(on: true, full: false, limit: 80), 80)
    same("full charge once: 100", Limiter.level(on: true, full: true, limit: 80), 100)
    same("never below 50", Limiter.level(on: true, full: false, limit: 10), 50)
    var f = FullCharge()
    f.start(); f.update(percent: 60, pluggedIn: false); same("full charge waits for the charger", f.active, true)
    f.update(percent: 70, pluggedIn: true); same("full charge continues while charging", f.active, true)
    f.update(percent: 100, pluggedIn: true); same("full charge ends at 100%", f.active, false)
    f.start(); f.update(percent: 70, pluggedIn: true); f.update(percent: 75, pluggedIn: false)
    same("full charge ends when unplugged", f.active, false)
    var n = FullNudge(); let tn = Date()
    same("nudge: quiet before 8h full", n.check(limiting: false, pluggedIn: true, percent: 100, shown: false, now: tn), false)
    same("nudge: fires after 8h plugged in and full", n.check(limiting: false, pluggedIn: true, percent: 100, shown: false, now: tn.addingTimeInterval(FullNudge.after)), true)
    same("nudge: silent once already shown", n.check(limiting: false, pluggedIn: true, percent: 100, shown: true, now: tn.addingTimeInterval(FullNudge.after)), false)
    n = FullNudge()
    _ = n.check(limiting: false, pluggedIn: true, percent: 100, shown: false, now: tn)
    _ = n.check(limiting: false, pluggedIn: false, percent: 100, shown: false, now: tn.addingTimeInterval(3600))
    same("nudge: timer resets when unplugged", n.check(limiting: false, pluggedIn: true, percent: 100, shown: false, now: tn.addingTimeInterval(FullNudge.after + 3600)), false)
    same("nudge: quiet while the limit is on", n.check(limiting: true, pluggedIn: true, percent: 100, shown: false, now: tn.addingTimeInterval(2 * FullNudge.after)), false)
    let t = Date()
    same("restart: quiet at 13 days", MacHealth.shouldRemind(daysUp: 13, lastReminder: nil, now: t), false)
    same("restart: reminds at 14 days", MacHealth.shouldRemind(daysUp: 14, lastReminder: nil, now: t), true)
    same("restart: no repeat next day", MacHealth.shouldRemind(daysUp: 15, lastReminder: t.addingTimeInterval(-86400), now: t), false)
    same("restart: reminds again after a week", MacHealth.shouldRemind(daysUp: 21, lastReminder: t.addingTimeInterval(-7 * 86400), now: t), true)
    var d = HealthLog.adding(6400, cycles: 130, day: "2026-12-04", to: [])
    d = HealthLog.adding(6600, cycles: 131, day: "2026-12-04", to: d)
    same("health: one averaged row per day", d, [HealthDay(day: "2026-12-04", fullMAh: 6500, count: 2, cycles: 131)])
    d = HealthLog.adding(6450, cycles: 131, day: "2026-12-05", to: d)
    same("health: new day, new row", d.count, 2)
    same("health: zero reading ignored", HealthLog.adding(0, cycles: 1, day: "2026-12-06", to: d), d)
    same("health: saves and loads the same", HealthLog.parse(HealthLog.text(d)), d)
    same("health: damaged lines skipped", HealthLog.parse("junk\n2026-12-04,x,1,1\n" + HealthLog.text(d)), d)

    // Drain detective
    let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
    func at(_ x: String) -> Date { df.date(from: "2026-12-05 \(x) +0100")! }
    let log = """
    Time stamp                Domain              	Message
    2026-12-05 00:00:05 +0100 Sleep               	Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active Using Batt (Charge:80%) 900 secs
    2026-12-05 01:00:00 +0100 DarkWake            	DarkWake from Normal Sleep [CDN] : due to RTC/Maintenance Sleep Wake Using BATT (Charge:79%) 45 secs
    2026-12-05 02:00:00 +0100 DarkWake            	DarkWake from Normal Sleep [CDN] : due to ARPT/Network Using BATT (Charge:77%) 45 secs
    2026-12-05 03:00:00 +0100 DarkWake            	DarkWake from Normal Sleep [CDN] : due to ARPT/Network Using BATT (Charge:75%) 45 secs
    2026-12-05 03:00:10 +0100 Assertions          	PID 1(x) Created BackgroundTask "Wake due to nothing"
    2026-12-05 07:59:58 +0100 Wake                	Wake from Normal Sleep [CDNVA] : due to EC.LidOpen/Lid Open Using BATT (Charge:60%)
    2026-12-05 09:00:00 +0100 DarkWake            	DarkWake from Normal Sleep [CDN] : due to RTC/Maintenance Sleep Wake Using BATT (Charge:59%)
    """
    let w = SleepLog.wakes(in: log, from: at("00:00:00"), to: at("08:00:00"))
    same("sleep log: counts wake-ups, skips the final one and later ones", w, ["scheduled macOS background work": 1, "network activity": 2])
    func rec(_ from: Int, _ to: Int, _ charger: Bool = false) -> SleepRecord {
        SleepRecord(start: at("00:00:00"), end: at("08:00:00"), from: from, to: to, onCharger: charger, wakes: w)
    }
    same("sleep: 3% in 8h is normal", rec(80, 77).verdict, .normal)
    same("sleep: 8% in 8h is a little high", rec(80, 72).verdict, .raised)
    same("sleep: 20% in 8h is high", rec(80, 60).verdict, .high)
    same("sleep: names the probable cause", rec(80, 60).explanation, "High drain. Probably network activity: it caused 2 of 3 wake-ups.")
    same("sleep: not judged on a charger", rec(80, 60, true).verdict, .charger)
    same("sleep: not judged if it gained charge", rec(60, 80).verdict, .charger)
    let saved = try? JSONDecoder().decode([SleepRecord].self, from: JSONEncoder().encode([rec(80, 60)]))
    same("sleep: saves and loads the same", saved, [rec(80, 60)])

    func req(_ n: String, _ type: String, _ minutes: Double) -> [String: Any] {
        ["Process Name": n, "AssertType": type, "AssertLevel": 255, "AssertStartWhen": t.addingTimeInterval(-minutes * 60)]
    }
    let a = Awake.list([req("App", "NoIdleSleepAssertion", 20), req("App", "NoDisplaySleepAssertion", 60), req("Short", "NoIdleSleepAssertion", 2),
                        req("Typing", "UserIsActive", 90), req("powerd", "PreventUserIdleSystemSleep", 90)], now: t)
    same("awake: merges one app, skips short and routine requests", a, [Awake(name: "App", since: t.addingTimeInterval(-3600), screen: true)])

    // Charger check
    func check(_ watts: [Double], charger: Int?, peak: Double = 40, above: Bool = false) -> ChargerCheck.Verdict {
        var c = ChargerCheck(); c.peakUse = peak
        for x in watts { var r = Reading(); r.pluggedIn = true; r.watts = x; c.add(r) }
        return c.verdict(pluggedIn: true, watts: charger, aboveLimit: above)
    }
    same("charger: waits for enough readings", check([5, 5], charger: 87), .checking)
    same("charger: strong enough", check([20, 20, 20, 20], charger: 87), .good)
    same("charger: weaker than peak use", check([5, 5, 5, 5], charger: 30), .tight)
    same("charger: draining while plugged in", check([-6, -6, -6, -6], charger: 30), .draining(6))
    same("charger: one spike isn't draining", check([10, -20, 10, 10], charger: 87), .good)
    same("charger: above the limit isn't a fault", check([-6, -6, -6, -6], charger: 87, above: true), .aboveLimit)
    same("charger: unknown power", check([5, 5, 5, 5], charger: nil), .unknownPower)
    same("charger: unplugged", ChargerCheck().verdict(pluggedIn: false, watts: nil, aboveLimit: false), .unplugged)

    // Battery report
    same("report: 95% is excellent", BatteryReport.grade(capacity: 95, condition: .normal), .excellent)
    same("report: 89.9% is good", BatteryReport.grade(capacity: 89.9, condition: .normal), .good)
    same("report: 75% is worn", BatteryReport.grade(capacity: 75, condition: .normal), .worn)
    same("report: 60% is replace soon", BatteryReport.grade(capacity: 60, condition: .unknown), .replace)
    same("report: service warning beats capacity", BatteryReport.grade(capacity: 95, condition: .service), .service)
    func cond(_ h: String) -> BatteryReport.Condition {
        BatteryReport.parseCondition(Data("{\"SPPowerDataType\":[{},{\"sppower_battery_health_info\":{\"sppower_battery_health\":\"\(h)\"}}]}".utf8))
    }
    same("report: condition Good", cond("Good"), .normal)
    same("report: condition Check Battery", cond("Check Battery"), .service)
    same("report: unreadable condition", BatteryReport.parseCondition(Data("x".utf8)), .unknown)
    func history(_ n: Int) -> [HealthDay] {
        (1...n).map { HealthDay(day: String(format: "2026-11-%02d", $0), fullMAh: 6600 - Double($0) * 10, count: 1, cycles: 1) }
    }
    same("report: no trend from 13 days", BatteryReport(designMAh: 7000, days: history(13)).trend, nil)
    same("report: trend from 20 days", BatteryReport(designMAh: 7000, days: history(20)).trend.map { ($0 * 100).rounded() / 100 }, -2.14)

    // Unplugged sessions
    let t0 = at("10:00:00")
    func run(_ k: inout SessionTracker, from: Double, minutes: Int, start: Int, watts: Double, app: String = "Chrome") {
        for i in 0...(minutes * 2) {
            k.add(now: t0 + from + Double(i) * 30, pluggedIn: false, percent: start - i / 10, watts: -watts, apps: [app: 3])
        }
    }
    var k = SessionTracker()
    run(&k, from: 0, minutes: 60, start: 90, watts: 12)
    same("session: one hour of use", k.sessions.last!.awake, 3600)
    same("session: average power", (k.sessions.last!.watts * 10).rounded() / 10, 12)
    same("session: battery used", k.sessions.last!.drop, 12)
    k.add(now: t0 + 3600 + 8 * 3600, pluggedIn: false, percent: 75, watts: -10, apps: ["Chrome": 999])
    same("session: sleep isn't counted as use", k.sessions.last!.awake, 3600)
    same("session: continues after sleep", k.sessions.count, 1)
    k.add(now: t0 + 3630 + 8 * 3600, pluggedIn: true, percent: 75, watts: 20, apps: [:])
    same("session: plugging in ends it", k.sessions.last!.open, false)
    var k2 = SessionTracker()
    run(&k2, from: 0, minutes: 5, start: 90, watts: 12)
    k2.add(now: t0 + 330, pluggedIn: true, percent: 90, watts: 20, apps: [:])
    same("session: under 15 minutes isn't kept", k2.sessions.count, 0)
    var k3 = SessionTracker()
    run(&k3, from: 0, minutes: 30, start: 60, watts: 12)
    k3 = SessionTracker(k3.sessions)   // as after restarting the app
    k3.add(now: t0 + 2400, pluggedIn: false, percent: 54, watts: -12, apps: [:])
    same("session: continues after an app restart", k3.sessions.count, 1)
    k3.add(now: t0 + 9000, pluggedIn: false, percent: 95, watts: -12, apps: [:])
    same("session: charged while away starts a new one", k3.sessions.map(\.open), [false, true])
    func done(_ day: Double, _ w: Double) -> Session {
        Session(start: t0 + day * 86400, updated: t0 + day * 86400 + 3600, from: 90, to: 70, awake: 3600, wattSeconds: w * 3600, open: false)
    }
    let past = SessionTracker([done(-4, 10), done(-3, 12), done(-2, 30)])
    same("usual: needs three earlier sessions", SessionTracker([done(-2, 10), done(-1, 10)]).compare(done(0, 10)), .tooEarly)
    same("usual: higher", past.compare(done(0, 20)), .higher(12))
    same("usual: about the same", past.compare(done(0, 13)), .usual(12))
    same("usual: lower", past.compare(done(0, 6)), .lower(12))
    var b = done(0, 10); b.apps = ["A": 60, "B": 30, "C": 10]
    same("apps: busiest first, as shares", b.busiest(2).map { "\($0.name) \($0.share)" }, ["A 60", "B 30"])
    same("apps: helpers count towards their app", AppUsage.name(for: "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"), "Google Chrome")
    same("apps: system processes grouped", AppUsage.name(for: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"), "macOS")
    same("apps: Apple's own apps keep their name", AppUsage.name(for: "/System/Applications/Mail.app/Contents/MacOS/Mail"), "Mail")
    same("apps: command-line tools", AppUsage.name(for: "/usr/local/bin/node"), "node")
    same("session: saves and loads the same", try? JSONDecoder().decode([Session].self, from: JSONEncoder().encode(k.sessions)), k.sessions)

    // Ready by (2026-12-07 is a Monday)
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
    func day(_ x: String) -> Date { df.date(from: "2026-\(x):00 +0100")! }
    var rb = ReadyBy(); rb.on = true
    let mon = day("12-07 07:30")
    same("ready: weekend skips to Monday", rb.next(after: day("12-05 10:00"), calendar: cal), mon)
    same("ready: after today's time, next day", rb.next(after: day("12-07 08:00"), calendar: cal), day("12-08 07:30"))
    same("ready: off means never", ReadyBy().next(after: mon, calendar: cal), nil)
    var none = rb; none.days = []
    same("ready: no days means never", none.target(now: mon, percent: 80, current: nil, calendar: cal), nil)
    same("ready: 80% needs 65 minutes", ReadyBy.lead(from: 80), 65 * 60)
    same("ready: holds before the start time", rb.target(now: day("12-07 06:24"), percent: 80, current: nil, calendar: cal), nil)
    same("ready: starts on time", rb.target(now: day("12-07 06:25"), percent: 80, current: nil, calendar: cal), mon)
    same("ready: starts earlier when emptier", rb.target(now: day("12-07 05:30"), percent: 40, current: nil, calendar: cal), mon)
    same("ready: doesn't flip back as it fills", rb.target(now: day("12-07 06:30"), percent: 99, current: mon, calendar: cal), mon)
    same("ready: keeps going just past the time", rb.target(now: day("12-07 07:50"), percent: 97, current: mon, calendar: cal), mon)
    same("ready: back to the limit 30 minutes later", rb.target(now: day("12-07 08:00"), percent: 100, current: mon, calendar: cal), nil)
    same("ready: starts before sleep on the charger", rb.targetBeforeSleep(now: day("12-06 23:00"), pluggedIn: true, calendar: cal), mon)
    same("ready: not before sleep on battery", rb.targetBeforeSleep(now: day("12-06 23:00"), pluggedIn: false, calendar: cal), nil)
    same("ready: not when it's over 12 hours away", rb.targetBeforeSleep(now: day("12-06 18:00"), pluggedIn: true, calendar: cal), nil)
    same("ready: saves and loads the same", try? JSONDecoder().decode(ReadyBy.self, from: JSONEncoder().encode(rb)), rb)
    same("ready: clock change day still works", rb.next(after: df.date(from: "2026-03-29 12:00:00 +0200")!, calendar: cal), df.date(from: "2026-03-30 07:30:00 +0200")!)

    // Heat guard
    func hot(_ was: Bool, _ c: Double, on: Bool = true, plugged: Bool = true) -> Bool {
        HeatGuard.paused(was, on: on, pluggedIn: plugged, celsius: c, limit: 38, resume: 35)
    }
    same("heat: 37.9 keeps charging", hot(false, 37.9), false)
    same("heat: 38 pauses", hot(false, 38), true)
    same("heat: stays paused while cooling", hot(true, 35.1), true)
    same("heat: resumes at 35", hot(true, 35), false)
    same("heat: off means never", hot(true, 45, on: false), false)
    same("heat: ends when unplugged", hot(true, 45, plugged: false), false)
    same("heat: ignores a broken sensor", [hot(false, 0), hot(true, 0), hot(false, 327)], [false, true, false])
    same("heat: carries on at a chosen point", HeatGuard.paused(true, on: true, pluggedIn: true, celsius: 36, limit: 40, resume: 36), false)
    func cold(_ was: Bool, _ c: Double) -> Bool { HeatGuard.cold(was, on: true, pluggedIn: true, celsius: c, limit: 10) }
    same("cold: 10.1 keeps charging", cold(false, 10.1), false)
    same("cold: 10 pauses", cold(false, 10), true)
    same("cold: stays paused until 13", [cold(true, 12.9), cold(true, 13)], [true, false])
    same("cold: off when unplugged", HeatGuard.cold(true, on: true, pluggedIn: false, celsius: 5, limit: 10), false)
    let mon2 = Monitor(live: false)
    mon2.installed = true; mon2.heatPaused = true
    same("heat: asks for 50 while paused", mon2.wantedLevel, 50)
    mon2.full.start()
    same("heat: wins over a full charge", mon2.wantedLevel, 50)
    mon2.heatPaused = false
    same("heat: full charge continues afterwards", mon2.wantedLevel, 100)

    // Sailing
    func sail(_ was: Bool, _ p: Int, _ plugged: Bool = true) -> Bool { Sailing.topping(was, percent: p, pluggedIn: plugged, lower: 70, upper: 80) }
    same("sail: between the two, plugged in, waits", sail(false, 75), false)
    same("sail: at the lower point, charges", sail(false, 70), true)
    same("sail: keeps charging up to the limit", sail(true, 79), true)
    same("sail: stops at the limit", sail(true, 80), false)
    same("sail: unplugging resets it", sail(true, 60, false), false)
    let mon4 = Monitor(live: false)
    mon4.reading.pluggedIn = true; mon4.reading.percent = 76; mon4.topping = false   // not this Mac's real battery
    mon4.installed = true; mon4.limiterOn = true; mon4.limit = 80; mon4.sailOn = true; mon4.sailGap = 10; mon4.ready.on = false
    mon4.updateSail()
    same("sail: asks for the lower point while drifting", mon4.wantedLevel, 70)
    mon4.reading.percent = 69; mon4.updateSail()
    same("sail: asks for the limit while topping up", mon4.wantedLevel, 80)
    mon4.full.start()
    same("sail: a full charge wins", mon4.wantedLevel, 100)
    mon4.full.active = false; mon4.limit = 50
    same("sail: never below 50", [mon4.sailLower, mon4.wantedLevel], [50, 50])

    // Calibration
    var cb: Calibration? = Calibration(step: .fill, since: t0)
    cb = cb?.next(percent: 90, pluggedIn: true, now: t0 + 600)
    same("calibrate: keeps filling below 100%", cb?.step, .fill)
    cb = cb?.next(percent: 100, pluggedIn: true, now: t0 + 1800)
    same("calibrate: holds once full", cb, Calibration(step: .hold, since: t0 + 1800))
    same("calibrate: holds for an hour", cb?.next(percent: 100, pluggedIn: true, now: t0 + 1800 + 3599)?.step, .hold)
    cb = cb?.next(percent: 100, pluggedIn: true, now: t0 + 1800 + 3600)
    same("calibrate: then runs down", cb?.step, .drain)
    same("calibrate: unplugging early still runs down", Calibration(step: .hold, since: t0).next(percent: 99, pluggedIn: false, now: t0 + 60)?.step, .drain)
    same("calibrate: keeps going above 15%", cb?.next(percent: 16, pluggedIn: false, now: t0)?.step, .drain)
    same("calibrate: plugged in at 15% doesn't finish", cb?.next(percent: 15, pluggedIn: true, now: t0)?.step, .drain)
    same("calibrate: finishes at 15% on battery", cb?.next(percent: 15, pluggedIn: false, now: t0), nil)
    same("calibrate: levels", [Calibration(step: .fill).level, Calibration(step: .hold).level, Calibration(step: .drain).level], [100, 100, 50])
    let mon5 = Monitor(live: false)
    mon5.installed = true; mon5.limiterOn = true; mon5.limit = 80; mon5.ready.on = false
    mon5.calibration = Calibration(step: .fill)
    same("calibrate: lifts the limit", mon5.wantedLevel, 100)
    mon5.heatPaused = true
    same("calibrate: heat pause still wins", mon5.wantedLevel, 50)
    mon5.heatPaused = false; mon5.calibration = nil
    same("calibrate: back to the limit after", mon5.wantedLevel, 80)
    same("calibrate: reminder when never done", Calibration.due(last: nil, lastReminder: nil, now: t0), true)
    same("calibrate: no reminder within 30 days", Calibration.due(last: t0 - 29 * 86400, lastReminder: nil, now: t0), false)
    same("calibrate: reminder after 30 days, weekly", [Calibration.due(last: t0 - 31 * 86400, lastReminder: t0 - 86400, now: t0),
                                                       Calibration.due(last: t0 - 31 * 86400, lastReminder: t0 - 8 * 86400, now: t0)], [false, true])
    func link(_ s: String) -> Command? { Command(URL(string: s)!) }
    same("link: charge to full", link("embercharge://charge-full"), .chargeFull)
    same("link: limit as a path", link("embercharge://limit/85"), .limit(85))
    same("link: limit as a query", link("embercharge://limit?level=70"), .limit(70))
    same("link: limit kept at 50 or more", link("embercharge://limit/20"), .limit(50))
    same("link: limit on and off", [link("embercharge://limit/on"), link("EMBERCHARGE://Limit/OFF")], [.limitOn, .limitOff])
    same("link: nonsense is ignored", [link("embercharge://limit/abc"), link("embercharge://limit/500"), link("embercharge://format-disk"), link("https://limit/80")], [nil, nil, nil, nil])

    // Update check
    same("update: newer minor", UpdateCheck.newer("2.7", than: "2.6.1"), true)
    same("update: patch counts", UpdateCheck.newer("v2.6.1", than: "2.6"), true)
    same("update: 2.10 is after 2.9", UpdateCheck.newer("2.10", than: "2.9"), true)
    same("update: same isn't newer", [UpdateCheck.newer("2.6", than: "2.6.0"), UpdateCheck.newer("2.5", than: "2.6")], [false, false])
    func rel(_ j: String) -> UpdateCheck.Release? { UpdateCheck.parse(Data(j.utf8)) }
    same("update: reads a release", rel(#"{"tag_name":"v2.7","html_url":"https://github.com/cha-afk/Embercharge/releases/tag/v2.7","draft":false,"prerelease":false}"#),
         UpdateCheck.Release(version: "2.7", page: URL(string: "https://github.com/cha-afk/Embercharge/releases/tag/v2.7")!))
    same("update: skips pre-releases", rel(#"{"tag_name":"v3.0","html_url":"https://github.com/x","prerelease":true}"#), nil)
    same("update: only links to GitHub", rel(#"{"tag_name":"v3.0","html_url":"https://example.com/get"}"#), nil)
    same("update: nonsense", rel("<html>"), nil)

    // Readings and menu bar
    same("made: six digits", Reading.madeDate(61784013682482, calendar: cal).map { cal.dateComponents([.year, .month, .day], from: $0) },
         DateComponents(year: 2018, month: 6, day: 27))
    same("made: packed bits", Reading.madeDate((38 << 9) | (6 << 5) | 27, calendar: cal).map { cal.dateComponents([.year, .month, .day], from: $0) },
         DateComponents(year: 2018, month: 6, day: 27))
    same("made: nonsense is skipped", [Reading.madeDate(0), Reading.madeDate(999_999_999_999_999)], [nil, nil])
    same("menu: ring only has no text", MenuIcon.text(style: .ring, percent: 58, minutes: 194), nil)
    same("menu: percent", MenuIcon.text(style: .percent, percent: 58, minutes: 194), "58%")
    same("menu: time left", MenuIcon.text(style: .ringTime, percent: 58, minutes: 194), "3:14")
    same("menu: time unknown shows percent", MenuIcon.text(style: .ringTime, percent: 58, minutes: nil), "58%")
    var al = AlertRules()
    same("alerts: custom low level", [al.check(percent: 31, pluggedIn: false, limit: 101, low: 30), al.check(percent: 30, pluggedIn: false, limit: 101, low: 30)], [nil, .plugIn])

    // Above the limit
    let mon3 = Monitor(live: false)
    mon3.installed = true; mon3.limiterOn = true; mon3.limit = 80; mon3.ready.on = false
    func over(_ p: Int, _ plugged: Bool) -> String? { mon3.reading.percent = p; mon3.reading.pluggedIn = plugged; return mon3.overLimitText }
    same("over: at the limit says nothing", over(80, true), nil)
    same("over: a few points is normal", over(83, true), "A few points over 80% is normal on Intel Macs")
    same("over: well above, plugged in", over(90, true), "Above 80% from an earlier charge. It settles as the Mac uses power")
    same("over: above, on battery", over(85, false), "Above 80% from an earlier charge. It comes down as you use it")
    mon3.full.start()
    same("over: quiet while charging to 100%", over(90, true), nil)

    // Day dial
    func smp(_ minutes: Double, _ p: Int, _ c: Bool? = nil) -> Sample { Sample(time: t0 + minutes * 60, percent: p, charger: c) }
    let kinds = DialPiece.make([smp(0, 60), smp(2, 61), smp(4, 61), smp(6, 60), smp(8, 60), smp(60, 58), smp(62, 58)]).map(\.kind)
    same("dial: old readings are worked out from the level", kinds, [.charger, .battery, .gap, .battery])
    same("dial: holding on the charger counts as charger", DialPiece.make([smp(0, 80, true), smp(2, 80, true), smp(4, 79, true)]).map(\.kind), [.charger])
    same("dial: pieces join up", DialPiece.make([smp(0, 60, true), smp(2, 62, true), smp(4, 61, false)]).map(\.samples.count), [2, 2])
    same("dial: one reading draws nothing", DialPiece.make([smp(0, 60)]), [])
    same("dial: smoothing keeps both ends", [DayDial.smooth([60, 61, 61, 63]).first, DayDial.smooth([60, 61, 61, 63]).last], [60, 63])
    same("dial: smoothing one reading", DayDial.smooth([60]), [60])
    same("dial: midnight is at the top", Dial.turn(day("12-07 00:00"), calendar: cal), 0)
    same("dial: 18:00 is three quarters round", Dial.turn(day("12-07 18:00"), calendar: cal), 0.75)
    let late = [Sample(time: day("12-06 23:58"), percent: 70), Sample(time: day("12-07 00:30"), percent: 65)]
    same("dial: pointing works across midnight", Dial.nearest(2.0 / 1440, in: late, calendar: cal)?.percent, 70)
    same("dial: pointing at an empty part shows nothing", Dial.nearest(0.5, in: late, calendar: cal), nil)
    let mixed = [Sample(time: Date(timeIntervalSince1970: 1000), percent: 50), Sample(time: Date(timeIntervalSince1970: 1120), percent: 51, charger: true),
                 Sample(time: Date(timeIntervalSince1970: 1240), percent: 51, charger: false)]
    same("history: old and new readings load the same", History.parse(History.text(mixed) + "\njunk,1\n", after: .distantPast), mixed)

    // Dashboard and menu bar icon
    let sum = DaySummary([smp(0, 60, true), smp(2, 62, true), smp(4, 61, false), smp(64, 59, false)])
    same("today: time on charger, battery and not recorded", [sum.charger, sum.battery, sum.gap], [120, 120, 3600])
    same("today: no readings", DaySummary([]), DaySummary([smp(0, 60)]))
    same("icon: unplugged", ChargeState(pluggedIn: false, charging: false, heatPaused: true), .battery)
    same("icon: still charging counts as charging", ChargeState(pluggedIn: true, charging: true, heatPaused: true), .charging)
    same("icon: paused for heat", ChargeState(pluggedIn: true, charging: false, heatPaused: true), .paused)
    same("icon: holding at the limit", ChargeState(pluggedIn: true, charging: false, heatPaused: false), .holding)
    return ok
}

func demoDays() -> [HealthDay] {   // made-up data for previews; never saved
    var out: [HealthDay] = []
    for i in 0..<90 {
        let date = Date().addingTimeInterval(TimeInterval(i - 89) * 86400)
        let mah: Double = 6600 - Double(i) * 1.5 + Double(i % 7) * 8
        out.append(HealthDay(day: HealthLog.format.string(from: date), fullMAh: mah, count: 1, cycles: 110 + i / 4))
    }
    return out
}

/// The time the panels show. Previews can fix it, so pictures come out the same.
enum Clock {
    nonisolated(unsafe) static var fixed: Date?
    static var now: Date { fixed ?? Date() }
}

/// Draws a window off screen, as it looks when active. Changes and saves nothing.
final class PreviewWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

@MainActor func snapshot(to path: String, options a: [String]) {
    let app = NSApplication.shared
    app.appearance = NSAppearance(named: a.contains("--light") ? .aqua : .darkAqua)
    if let i = a.firstIndex(of: "--at"), a.count > i + 1 {   // --at 14:05
        let p = a[i + 1].split(separator: ":").compactMap { Int($0) }
        if p.count == 2 { Clock.fixed = Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: Date()) }
    }
    let m = Monitor(live: false)
    let demo = a.contains("--demo")
    if demo {   // made-up data
        let h = 3600.0, now = Clock.now
        m.healthDays = demoDays()
        func session(_ ago: Double, _ hours: Double, _ from: Int, _ to: Int, _ w: Double, open: Bool = false) -> Session {
            Session(start: now - ago * h, updated: now - (ago - hours) * h, from: from, to: to, awake: hours * h, wattSeconds: w * hours * h,
                    apps: ["Google Chrome": 410, "Visual Studio Code": 220, "macOS": 180, "Telegram": 60], open: open)
        }
        m.tracker = SessionTracker([session(90, 3, 80, 40, 12), session(70, 4, 80, 30, 11), session(50, 2, 80, 55, 13), session(26, 2.5, 80, 48, 12), session(1.2, 1.2, 80, 58, 15, open: true)])
        m.ready = ReadyBy()
        m.limit = 80; m.alertsOn = true; m.restartReminder = true; m.heatLimit = 38;
        m.sleeps = [
            SleepRecord(start: now - 108 * h, end: now - 100 * h, from: 80, to: 77, onCharger: false, wakes: ["scheduled macOS background work": 3]),
            SleepRecord(start: now - 84 * h, end: now - 76 * h, from: 74, to: 72, onCharger: false, wakes: ["scheduled macOS background work": 2]),
            SleepRecord(start: now - 60 * h, end: now - 53 * h, from: 79, to: 76, onCharger: false, wakes: ["a Bluetooth device": 2]),
            SleepRecord(start: now - 36 * h, end: now - 28.5 * h, from: 78, to: 75, onCharger: false, wakes: ["scheduled macOS background work": 4]),
            SleepRecord(start: now - 12 * h, end: now - 4 * h, from: 80, to: 62, onCharger: false, wakes: ["network activity": 23, "a Bluetooth device": 3]),
        ]
        // A full day: charged overnight, used, topped up and held at 80%.
        let plan: [(Double, Double, Bool)] = [(24, 46, false), (21, 22, false), (20.9, 22, true), (18.6, 80, true), (12, 79, true), (11.9, 79, false), (8, 41, false), (7.9, 41, true), (6, 80, true), (1.3, 80, true), (1.2, 80, false), (0, 58, false)]
        m.samples = zip(plan, plan.dropFirst()).flatMap { x, y -> [Sample] in
            if x.0 == 18.6 { return [Sample(time: now - x.0 * h, percent: 80, charger: true), Sample(time: now - y.0 * h, percent: 79, charger: true)] }   // asleep
            let n = max(1, Int((x.0 - y.0) * 30))
            return (0..<n).map { i in
                let f = Double(i) / Double(n)
                return Sample(time: now - (x.0 + (y.0 - x.0) * f) * h, percent: Int(x.1 + (y.1 - x.1) * f), charger: y.2)
            }
        }
    }
    let root: AnyView
    if a.contains("--menu-bar") {   // every menu bar style, as the menu bar draws it
        root = AnyView(VStack(alignment: .leading, spacing: 10) {
            ForEach(MenuStyle.allCases.filter { $0 != .hidden }, id: \.self) { s in
                HStack(spacing: 16) {
                    Text(s.rawValue).font(.system(size: 12)).foregroundStyle(Palette.soft).frame(width: 130, alignment: .leading)
                    Image(nsImage: MenuIcon.label(style: s, percent: 58, minutes: 194, state: .battery)).renderingMode(.template).foregroundStyle(Palette.ink)
                    Image(nsImage: MenuIcon.label(style: s, percent: 80, minutes: nil, state: .holding)).renderingMode(.template).foregroundStyle(Palette.ink)
                }
            }
        }.padding(16).background(Palette.back))
    }
    else if a.contains("--settings") { root = AnyView(SettingsView(m: m, height: nil)) }
    else if let p = Page.allCases.first(where: { a.contains("--" + $0.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")) }) {
        root = AnyView(Dashboard(m: m, page: p).frame(width: Dashboard.size.width, height: Dashboard.size.height))
    }
    else { root = AnyView(MainPanel(m: m)) }
    let view = NSHostingView(rootView: root.environment(\.controlActiveState, .key))
    let w = PreviewWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = view
    func settle(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        w.setContentSize(view.fittingSize)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }
    settle(1)
    if a.contains("--uninstalled") { m.installed = false }
    if demo {
        m.installed = true; m.limiterOn = true; m.ready.on = true; m.heatOn = true; m.sailOn = true
        m.reading.percent = 58; m.reading.pluggedIn = false; m.reading.charging = false; m.reading.minutes = 194; m.reading.watts = -14
        m.hardwareLimit = 80; m.awake = []
        m.mac.memoryFree = 62; m.mac.swapMB = 310; m.mac.storageFree = 212_000_000_000; m.mac.storageTotal = 500_000_000_000
        m.mac.booted = Date() - 5 * 86400
    }
    if demo && a.contains("--details") {
        m.reading.voltage = 11245; m.reading.amperage = -1245; m.reading.watts = -14; m.reading.nowMAh = 3850; m.reading.fullMAh = 6641
        m.reading.designMAh = 7336; m.reading.celsius = 31.4; m.reading.cycles = 131; m.reading.ratedCycles = 1000
        m.reading.cells = [3762, 3766, 3761]; m.reading.made = Reading.madeDate(61784013682482)
        m.reading.pluggedIn = true; m.reading.charging = true; m.reading.amperage = 2130; m.reading.watts = 24; m.reading.minutes = 70
        m.reading.adapter = Reading.Adapter(watts: 87, millivolts: 20000, milliamps: 4300, name: nil)
        m.chargerWatts = 87; m.charger.peakUse = 45
        for _ in 0..<4 { m.charger.add(m.reading) }
    }
    if a.contains("--update") { m.available = UpdateCheck.Release(version: "2.7", page: UpdateCheck.api) }
    if a.contains("--hot") { m.reading.pluggedIn = true; m.reading.celsius = 39; m.reading.watts = 0; m.heatPaused = true }
    settle(0.3)
    let px = a.contains("--large") ? 4.0 : 2.0   // pixels per point
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * px), pixelsHigh: Int(view.bounds.height * px), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

@main enum Entry {
    @MainActor static func main() {
        let a = CommandLine.arguments
        if a.contains("--test") { exit(selfTest() ? 0 : 1) }
        if a.contains("--check-update") {   // one check, as the app makes it; "--as 2.5" pretends to be an older version
            let mine = a.firstIndex(of: "--as").flatMap { a.count > $0 + 1 ? a[$0 + 1] : nil } ?? UpdateCheck.current
            UpdateCheck.fetch { r in
                print(r.map { "latest \($0.version) at \($0.page), " + (UpdateCheck.newer($0.version, than: mine) ? "newer than \(mine)" : "not newer than \(mine)") } ?? "no answer")
                exit(r == nil ? 1 : 0)
            }
            RunLoop.main.run(until: Date() + 30); exit(1)
        }
        if a.contains("--print") { print(MacHealth.now()); print(Reading.now().map { "\($0)" } ?? "No battery found"); return }
        if a.contains("--apps") {   // 10 seconds of processor time per app
            let u = AppUsage(); _ = u.sample(); Thread.sleep(forTimeInterval: 10)
            let t = Date(), r = u.sample()
            print(String(format: "sample took %.1f ms", Date().timeIntervalSince(t) * 1000))
            for (n, s) in r.sorted(by: { $0.value > $1.value }).prefix(8) { print(String(format: "%5.1f%%  ", s * 10) + n) }
            return
        }
        if let i = a.firstIndex(of: "--report"), a.count > i + 1 {
            var days = HealthLog.load()
            if a.contains("--demo") { days = demoDays() }
            guard let r = Reading.now() else { exit(1) }
            exit(BatteryReport.make(reading: r, days: days, condition: BatteryReport.readCondition()).write(to: URL(fileURLWithPath: a[i + 1])) ? 0 : 1)
        }
        if let i = a.firstIndex(of: "--snapshot"), a.count > i + 1 { snapshot(to: a[i + 1], options: a); return }
        EmberchargeApp.main()
    }
}
