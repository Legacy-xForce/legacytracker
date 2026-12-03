import Foundation

// Part of the native tracking engine; see TrackingEngine.swift for the model.

// MARK: - Persistent state

enum TrackingMode: String {
    case off, stationary, moving
}

final class EngineState {
    private let defaults = UserDefaults.standard
    private let prefix = "lt.engine."

    var baseUrl: String? { defaults.string(forKey: prefix + "baseUrl") }
    var authHeader: String? { defaults.string(forKey: prefix + "authHeader") }
    var userId: String? { defaults.string(forKey: prefix + "userId") }
    var deviceId: String? { defaults.string(forKey: prefix + "deviceId") }
    var batterySaver: Bool { defaults.bool(forKey: prefix + "batterySaver") }
    var hasCredentials: Bool { baseUrl != nil && authHeader != nil }

    /// `deviceId` identifies the registration `authHeader` came from (nil for
    /// the session-token fallback). The server rotates the device token
    /// through our uploads, so Dart's copy is only current right after it
    /// registers; while the device stays the same, keep our own.
    func saveConfig(baseUrl: String, authHeader: String, userId: String, batterySaver: Bool, deviceId: String?) {
        var url = baseUrl
        while url.hasSuffix("/") { url.removeLast() }
        let sameDevice = deviceId != nil && deviceId == self.deviceId
        defaults.set(url, forKey: prefix + "baseUrl")
        if !(sameDevice && self.authHeader != nil) {
            defaults.set(authHeader, forKey: prefix + "authHeader")
        }
        if let deviceId = deviceId {
            defaults.set(deviceId, forKey: prefix + "deviceId")
        } else {
            defaults.removeObject(forKey: prefix + "deviceId")
        }
        defaults.set(userId, forKey: prefix + "userId")
        defaults.set(batterySaver, forKey: prefix + "batterySaver")
        defaults.set(false, forKey: prefix + "authFailed")
    }

    /// Replacement token from an upload response. Commit it like Android's
    /// `commit()` so a background suspension cannot lose the rotation.
    func saveRotatedAuth(_ authHeader: String) {
        defaults.set(authHeader, forKey: prefix + "authHeader")
        defaults.synchronize()
    }

    func clearCredentials() {
        defaults.removeObject(forKey: prefix + "authHeader")
        defaults.removeObject(forKey: prefix + "deviceId")
        defaults.removeObject(forKey: prefix + "userId")
        defaults.removeObject(forKey: prefix + "authFailed")
    }

    var authFailed: Bool {
        get { defaults.bool(forKey: prefix + "authFailed") }
        set { defaults.set(newValue, forKey: prefix + "authFailed") }
    }

    var mode: TrackingMode {
        get { TrackingMode(rawValue: defaults.string(forKey: prefix + "mode") ?? "") ?? .off }
        set {
            defaults.set(newValue.rawValue, forKey: prefix + "mode")
            // iOS ends backgrounded processes right after a state change; commit now, like Android.
            defaults.synchronize()
        }
    }

    var anchor: Fix? {
        get { readFix("anchor") }
        set {
            writeFix("anchor", newValue)
            defaults.synchronize()
        }
    }

    var lastRecorded: Fix? {
        get { readFix("lastRecorded") }
        set { writeFix("lastRecorded", newValue) }
    }

    var liveUntil: Double {
        get { defaults.double(forKey: prefix + "liveUntil") }
        set { defaults.set(newValue, forKey: prefix + "liveUntil") }
    }

    var lastPingAt: Double {
        get { defaults.double(forKey: prefix + "lastPingAt") }
        set { defaults.set(newValue, forKey: prefix + "lastPingAt") }
    }

    var lastUploadOkAt: Double {
        get { defaults.double(forKey: prefix + "lastUploadOkAt") }
        set { defaults.set(newValue, forKey: prefix + "lastUploadOkAt") }
    }

    var lastUploadError: String? {
        get { defaults.string(forKey: prefix + "lastUploadError") }
        set { defaults.set(newValue, forKey: prefix + "lastUploadError") }
    }

    var lastHeartbeatAt: Double {
        get { defaults.double(forKey: prefix + "lastHeartbeatAt") }
        set { defaults.set(newValue, forKey: prefix + "lastHeartbeatAt") }
    }

    /// Seconds and sessions of GPS use per "day|cause", for the debug log.
    var gpsUsage: [String: [Double]] {
        get { defaults.dictionary(forKey: prefix + "gpsUsage") as? [String: [Double]] ?? [:] }
        set { defaults.set(newValue, forKey: prefix + "gpsUsage") }
    }

    var lastFixAt: Double {
        get { defaults.double(forKey: prefix + "lastFixAt") }
        set { defaults.set(newValue, forKey: prefix + "lastFixAt") }
    }

    func clearRuntime() {
        for key in ["anchor", "lastRecorded"] { writeFix(key, nil) }
        for key in ["liveUntil", "lastPingAt", "lastUploadOkAt", "lastUploadError", "lastHeartbeatAt", "lastFixAt", "gpsUsage"] {
            defaults.removeObject(forKey: prefix + key)
        }
    }

    private func readFix(_ key: String) -> Fix? {
        guard let values = defaults.array(forKey: prefix + key) as? [Double], values.count == 4 else { return nil }
        return Fix(time: Int64(values[0]), lat: values[1], lon: values[2], accuracy: values[3])
    }

    private func writeFix(_ key: String, _ fix: Fix?) {
        if let fix = fix {
            defaults.set([Double(fix.time), fix.lat, fix.lon, fix.accuracy], forKey: prefix + key)
        } else {
            defaults.removeObject(forKey: prefix + key)
        }
    }
}

// MARK: - GPS usage (mirrors GpsUsage.kt)

/// Adds up how long GPS ran each day and why, so battery reports can be compared across phones.
final class GpsUsage {
    private let state: EngineState
    private var cause: String?
    private var since = Date()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    init(state: EngineState) { self.state = state }

    /// What GPS is running for from now on; nil when it is off. Also saves the time so far, so
    /// calling it again with the same cause is a checkpoint.
    func mark(_ next: String?, now: Date = Date()) {
        if cause == nil && next == nil { return }
        let day = GpsUsage.dayFormatter.string(from: now)
        var totals = state.gpsUsage
        if let current = cause {
            var row = totals["\(day)|\(current)"] ?? [0, 0]
            row[0] += max(0, now.timeIntervalSince(since))
            totals["\(day)|\(current)"] = row
        }
        if let next = next, next != cause {
            var row = totals["\(day)|\(next)"] ?? [0, 0]
            row[1] += 1
            totals["\(day)|\(next)"] = row
        }
        let days = Set(totals.keys.map { String($0.prefix(10)) }).sorted(by: >).prefix(Tuning.gpsUsageDays)
        state.gpsUsage = totals.filter { days.contains(String($0.key.prefix(10))) }
        cause = next
        since = now
    }

    /// Newest day first, biggest consumer first.
    func lines() -> [String] {
        state.gpsUsage
            .sorted { a, b in
                let dayA = a.key.prefix(10), dayB = b.key.prefix(10)
                return dayA == dayB ? a.value[0] > b.value[0] : dayA > dayB
            }
            .map { key, row in
                "\(key.prefix(10))  \(key.dropFirst(11)): \(Int((row[0] / 60).rounded())) min, \(Int(row[1]))x"
            }
    }

    /// "1234 m from parked spot" and "56 m from parked spot" are the same cause.
    static func normalize(_ reason: String) -> String {
        reason.replacingOccurrences(of: "[0-9]+ m ", with: "", options: .regularExpression)
    }
}
