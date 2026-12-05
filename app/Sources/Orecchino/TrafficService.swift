// TrafficService.swift — the Mac's ADS-B source (plan §8.1, §8.5).
//
// Fetches adsb.lol around a reference point (this Mac's position, else the
// drones') while a drone is live or the map is visible, backs off on errors,
// keeps each aircraft for 60 s,
// runs TrafficRules against the drones, and hands the `traffic` host lines
// (TrafficWire.hostLines) to AppModel to push to a receiver that takes them.
// The network fetch and the clock are injected, so the tests drive it with a
// recorded answer and a fake clock.
// Words: never "collision", "conflict", "safe", "clear" or "TCAS".
//
// Part of orecchino-esp32. SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CoreLocation
import Observation

// MARK: - Fetching

/// One HTTP GET. The app uses URLSessionAdsbFetcher; the tests a fake.
public protocol AdsbFetching: Sendable {
    func download(from url: URL) async throws -> AdsbDownload
}

public struct AdsbDownload: Sendable {
    let data: Data
    let httpAge: String?

    public init(data: Data, httpAge: String? = nil) {
        self.data = data
        self.httpAge = httpAge
    }
}

public enum AdsbError: Error, Equatable, LocalizedError {
    case http(Int)
    case rateLimited(retryAfter: String?)
    case badAnswer
    case staleAnswer
    public var errorDescription: String? {
        switch self {
        case .http(let c): return "HTTP \(c)"
        case .rateLimited: return "ADS-B request limit (HTTP 429)"
        case .badAnswer:   return "unexpected ADS-B reply"
        case .staleAnswer: return "outdated ADS-B reply or source clock mismatch"
        }
    }

    var code: String {
        switch self {
        case .http(429), .rateLimited: return "rate_limit"
        case .http: return "http"
        case .badAnswer: return "unexpected_reply"
        case .staleAnswer: return "stale_reply"
        }
    }

    /// Without a usable Retry-After the provider's daily quota resets at
    /// midnight UTC.
    static func retryTime(_ header: String?, nowMs: Int64) -> Int64 {
        let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let utc = TimeZone(secondsFromGMT: 0)!
        if let value = header?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            if value.utf8.allSatisfy({ (48...57).contains($0) }),
               let seconds = Int64(value), seconds <= (8_640_000_000_000_000 - nowMs) / 1000 {
                return nowMs + seconds * 1000
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = utc
            for format in ["EEE',' dd MMM yyyy HH:mm:ss 'GMT'",
                           "EEEE',' dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
                formatter.dateFormat = format
                if let retry = formatter.date(from: value), retry >= now {
                    return TrafficRules.nowMs(retry)
                }
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let tomorrow = calendar.dateInterval(of: .day, for: now)?.end
        return tomorrow.map(TrafficRules.nowMs) ?? nowMs + 86_400_000
    }
}

public struct URLSessionAdsbFetcher: AdsbFetching {
    public var timeout: TimeInterval
    private let session: URLSession

    public init(timeout: TimeInterval = 8) {
        self.timeout = timeout
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout * 2
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Named, as TileSync's session is: adsb.lol asks that clients identify
        // themselves. (Outside the .app bundle, say under swift test, there is
        // no version string; 1.0 then.)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        cfg.httpAdditionalHeaders =
            ["User-Agent": "Orecchino/\(version) (macOS; manned traffic near an Orecchino receiver)"]
        session = URLSession(configuration: cfg)
    }

    public func download(from url: URL) async throws -> AdsbDownload {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (d, resp) = try await session.data(for: req)
        guard let h = resp as? HTTPURLResponse else { throw AdsbError.badAnswer }
        if h.statusCode != 200 {
            if h.statusCode == 429 {
                throw AdsbError.rateLimited(retryAfter: h.value(forHTTPHeaderField: "Retry-After"))
            }
            throw AdsbError.http(h.statusCode)
        }
        return AdsbDownload(data: d, httpAge: h.value(forHTTPHeaderField: "Age"))
    }
}

// MARK: - adsb.lol answers

/// The adsb.lol v2 API (readsb JSON). `/v2/point/{lat}/{lon}/{radius}`, radius
/// in nautical miles (checked 2026-09-23: 8 returned aircraft out to 7.1 NM).
public enum AdsbLol {
    /// Overridable with `defaults write dev.bentley.orecchino adsbURL <template>`
    /// ({lat} {lon} {radius} are substituted), plan §7 "keep it configurable".
    public static let defaultTemplate = "https://api.adsb.lol/v2/point/{lat}/{lon}/{radius}"
    /// 6 NM = 11.1 km, covering the default 10 km area (AdsbArea).
    public static let radiusNM = 6

    /// A radius in metres as whole nautical miles, rounded up (>= 1).
    public static func nm(forM m: Double) -> Int { max(1, Int(ceil(m / 1852.0 - 1e-9))) }

    public static var template: String {
        let t = UserDefaults.standard.string(forKey: "adsbURL") ?? ""
        return t.contains("{lat}") && t.contains("{lon}") ? t : defaultTemplate
    }

    public static func url(template: String = defaultTemplate, lat: Double, lon: Double,
                           radiusNM: Int = radiusNM) -> URL? {
        guard lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        // Two decimals (about 1 km) are plenty against a 6 NM radius, and the
        // request then says less about where this Mac is.
        let s = template
            .replacingOccurrences(of: "{lat}", with: String(format: "%.2f", lat))
            .replacingOccurrences(of: "{lon}", with: String(format: "%.2f", lon))
            .replacingOccurrences(of: "{radius}", with: String(radiusNM))
        return URL(string: s)
    }

    public static func parse(_ data: Data, receivedMs: Int64) throws -> [TrafficAircraft] {
        let (list, _) = try envelope(data)
        return positions(list, asOfMs: receivedMs)
    }

    fileprivate static func snapshot(_ download: AdsbDownload, receivedMs: Int64) throws -> AdsbSnapshot {
        let (list, timestamp) = try envelope(download.data)
        let maximumAgeMs = Int64(TrafficRules.staleS * 1000)
        var ageMs: Int64 = 0
        if let text = download.httpAge?.trimmingCharacters(in: .whitespacesAndNewlines),
           let seconds = UInt64(text) {
            guard seconds <= UInt64(TrafficRules.staleS) else { throw AdsbError.staleAnswer }
            ageMs = Int64(seconds) * 1000
        }
        if var stamp = timestamp {
            // readsb variants use seconds or milliseconds since the epoch.
            if stamp >= 1e9 && stamp < 1e10 { stamp *= 1000 }
            if stamp >= 1e12 && stamp < 1e13 {
                let delta = receivedMs - Int64(stamp)
                guard abs(delta) <= maximumAgeMs else { throw AdsbError.staleAnswer }
                ageMs = max(ageMs, delta)
            }
        }
        let asOfMs = receivedMs - ageMs
        let current = positions(list, asOfMs: asOfMs).filter { $0.ageS(nowMs: receivedMs) <= TrafficRules.presentS }
        return AdsbSnapshot(aircraft: current, asOfMs: asOfMs, reported: list.count)
    }

    private static func envelope(_ data: Data) throws -> ([Any], Double?) {
        guard data.count <= 4 * 1024 * 1024,
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AdsbError.badAnswer
        }

        func number(_ value: Any?) throws -> Double? {
            guard let value, !(value is NSNull) else { return nil }
            guard let value = value as? NSNumber, !TrafficWire.isBool(value),
                  value.doubleValue.isFinite, value.doubleValue >= 0 else { throw AdsbError.badAnswer }
            return value.doubleValue
        }
        let total = try number(o["total"])
        let timestamp = try number(o["now"])
        if let list = o["ac"] as? [Any], total == nil || total == Double(list.count) {
            return (list, timestamp)
        }
        // readsb can omit the list or put null in it for an empty answer.
        guard o["ac"] == nil || o["ac"] is NSNull,
              total == 0 || (total == nil && timestamp != nil) else {
            throw AdsbError.badAnswer
        }
        return ([], timestamp)
    }

    /// Validate each row against the receiver format, including its position
    /// age relative to the effective time of the source reply.
    private static func positions(_ list: [Any], asOfMs: Int64) -> [TrafficAircraft] {
        var out: [TrafficAircraft] = []
        for item in list {
            guard let raw = item as? [String: Any] else { continue }
            let a = raw.filter { !($0.value is NSNull) }   // null reads as absent
            var w: [String: Any] = [:]
            w["hex"] = a["hex"]
            w["cs"] = a["flight"]
            w["ty"] = a["t"]
            w["lat"] = a["lat"]
            w["lon"] = a["lon"]
            if let g = a["alt_geom"] as? NSNumber, !TrafficWire.isBool(g) { w["altg_m"] = g.doubleValue * TrafficRules.ftToM }
            // "ground" (or anything not a number) is no pressure altitude.
            if let b = a["alt_baro"] as? NSNumber, !TrafficWire.isBool(b) { w["altb_ft"] = b }
            if (a["alt_baro"] as? String) == "ground" { w["gnd"] = 1 }   // taxiing / parked
            w["gs_kt"] = a["gs"]
            w["trk"] = a["track"]
            w["vr_fpm"] = a["geom_rate"] ?? a["baro_rate"]
            w["sq"] = a["squawk"]
            w["em"] = a["emergency"]
            w["age_s"] = a["seen_pos"] ?? a["seen"]
            if let ac = TrafficWire.aircraft(from: w, nowMs: asOfMs) { out.append(ac) }
        }
        return out
    }
}

private struct AdsbSnapshot {
    let aircraft: [TrafficAircraft]
    let asOfMs: Int64
    let reported: Int
}

// MARK: - Where to look

/// The circle the ADS-B query covers (plan §8.5, conflict watch): this Mac
/// and the user's radius (5-30 km, 10 by default); when a live drone is more
/// than 3 km from the Mac, the centre moves and the radius grows so every
/// live drone has at least 9 km around it covered, up to 30 km. Aircraft
/// parsed beyond the radius are dropped.
public struct AdsbArea: Equatable, Sendable {
    public var lat: Double
    public var lon: Double
    public var radiusM: Double
    public var radiusNM: Int { AdsbLol.nm(forM: radiusM) }

    public static let radiusKey = "adsbRadiusKm"
    public static let defaultKm = 10.0, minKm = 5.0, maxKm = 30.0
    public static let droneFarM = 3000.0, droneCoverM = 9000.0

    /// The user's setting, clamped to 5-30 km.
    public static var settingKm: Double {
        let v = UserDefaults.standard.double(forKey: radiusKey)
        return v > 0 ? min(max(v, minKm), maxKm) : defaultKm
    }

    public static func make(mac: CLLocationCoordinate2D?, liveDrones: [CLLocationCoordinate2D],
                            baseKm: Double = settingKm) -> AdsbArea? {
        let base = min(max(baseKm, minKm), maxKm) * 1000
        let cap = maxKm * 1000
        if let m = mac, !liveDrones.contains(where: {
            TrafficRules.distanceM(m.latitude, m.longitude, $0.latitude, $0.longitude) > droneFarM }) {
            return AdsbArea(lat: m.latitude, lon: m.longitude, radiusM: base)
        }
        // Centre: the middle of the box around the Mac (when known) and the
        // live drones, in local metres; radius: each drone plus 9 km.
        let pts = (mac.map { [$0] } ?? []) + liveDrones
        guard let o = pts.first else { return nil }
        var minX = 0.0, maxX = 0.0, minY = 0.0, maxY = 0.0
        for p in pts {
            let d = TrafficRules.offsetM(o.latitude, o.longitude, p.latitude, p.longitude)
            minX = min(minX, d.dx); maxX = max(maxX, d.dx); minY = min(minY, d.dy); maxY = max(maxY, d.dy)
        }
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        let lat = o.latitude + cy / TrafficRules.earthRM / TrafficRules.deg
        var lon = o.longitude + cx / (TrafficRules.earthRM * cos(o.latitude * TrafficRules.deg)) / TrafficRules.deg
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }   // as the Dart port does
        var r = base
        for d in liveDrones {
            r = max(r, TrafficRules.distanceM(lat, lon, d.latitude, d.longitude) + droneCoverM)
        }
        return AdsbArea(lat: lat, lon: lon, radiusM: min(r, cap))
    }
}

// MARK: - The service

@MainActor
@Observable
public final class TrafficService {
    public enum Demand: Equatable {
        case idle
        case map
        case drone

        fileprivate var intervalMs: Int64? {
            switch self {
            case .idle: return nil
            case .map: return 30_000
            case .drone: return TrafficService.intervalMs
            }
        }
    }

    public enum FeedStatus: Equatable {
        /// Not polling: the layer is off, or demo mode supplies the aircraft.
        case off
        /// The layer is enabled and waiting for a drone or a visible map.
        case idle
        /// Polling, but neither this Mac nor any drone has a position yet.
        case noPosition
        case waiting
        case ok
        /// The last fetch failed; the next try is at `retryMs` (backed off).
        case failed(String, retryMs: Int64)
    }

    public enum FeedDataStatus: Equatable {
        case none, empty, noPositions, fresh, stale
    }

    public struct FeedIssue: Equatable {
        public let code: String
        public let message: String
        public let retryAtMs: Int64
    }

    /// The current set, nearest the reference first (<= 32, <= 30 km).
    public private(set) var aircraft: [TrafficAircraft] = []
    /// Effective time of the source set (TrafficRules.nowMs clock); nil: no source.
    public private(set) var dataMs: Int64? = nil
    public private(set) var lastSuccessfulFetchMs: Int64?
    public private(set) var feedIssue: FeedIssue?
    public var feedErrorCode: String? { feedIssue?.code }
    /// The last evaluation, ages rounded to whole seconds so that a tick that
    /// changes nothing on screen publishes nothing.
    public private(set) var result = TrafficResult.empty
    public private(set) var status: FeedStatus = .off

    public nonisolated static let intervalMs: Int64 = 10_000
    public nonisolated static let maxBackoffMs: Int64 = 160_000
    public nonisolated static let pushIntervalMs: Int64 = 10_000

    @ObservationIgnored private var state = TrafficState()
    @ObservationIgnored private let fetcher: any AdsbFetching
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored public private(set) var failures = 0
    @ObservationIgnored public private(set) var nextFetchMs: Int64 = 0
    @ObservationIgnored public private(set) var inFlight = false
    @ObservationIgnored private var demand: Demand = .idle
    @ObservationIgnored private var pollArea: AdsbArea?
    @ObservationIgnored private var lastFetchMs: Int64?
    @ObservationIgnored private var lastFailure: FeedIssue?
    private var lastReplyStatus: FeedDataStatus = .none
    @ObservationIgnored private var lastPushMs: Int64? = nil
    @ObservationIgnored private var pushedDataMs: Int64? = nil
    /// Bumped by clear() and pause(): a fetch that started before must not
    /// install its answer (e.g. real aircraft into a demo set).
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var publishedSecond: Int64 = .min

    public init(fetcher: any AdsbFetching = URLSessionAdsbFetcher(),
                clock: @escaping @Sendable () -> Int64 = { TrafficRules.nowMs() }) {
        self.fetcher = fetcher
        self.clock = clock
    }

    /// The most urgent alert naming this aircraft.
    public func alert(forHex hex: String) -> TrafficAlert? { result.alert(forHex: hex) }

    var watchLabel: String {
        if status == .idle { return "ADS-B waiting for a drone or the visible map" }
        if status == .waiting && dataMs == nil { return "Waiting for ADS-B data" }
        if result.stale { return result.summary }
        switch lastReplyStatus {
        case .empty: return result.summary + " · source reported no contacts in the query area"
        case .noPositions: return result.summary + " · source reported no usable positions"
        default: return result.summary
        }
    }

    public func dataStatus(nowMs: Int64) -> FeedDataStatus {
        guard let dataMs else { return .none }
        return TrafficRules.ageS(seenMs: dataMs, nowMs: nowMs) > TrafficRules.staleS ? .stale : lastReplyStatus
    }

    public func clear() {
        generation += 1
        aircraft = []
        dataMs = nil
        lastSuccessfulFetchMs = nil
        lastReplyStatus = .none
        feedIssue = nil
        result = .empty
        publishedSecond = .min
        state = TrafficState()
        // Reset the display for demo mode, but keep the current source's
        // polling deadline and any rate limit across the preference change.
        demand = .idle
        pollArea = nil
        lastPushMs = nil
        pushedDataMs = nil
        if status != .off { status = .off }
    }

    /// Install a complete set (demo mode); dataMs is when it was received.
    public func updateAircraft(_ list: [TrafficAircraft], dataMs: Int64) {
        if list != aircraft { aircraft = list }
        self.dataMs = dataMs
        let next: FeedDataStatus = list.isEmpty ? .empty : .fresh
        if next != lastReplyStatus { lastReplyStatus = next }
    }

    /// Backed-off delay after `failures` consecutive failures: 20, 40, 80,
    /// 160, 160 ... s (10 s when there were none).
    public nonisolated static func backoffMs(failures: Int) -> Int64 {
        guard failures > 0 else { return intervalMs }
        let shift = min(failures, 5)
        return min(intervalMs << Int64(shift), maxBackoffMs)
    }

    /// The area of the last fetch.
    public private(set) var area: AdsbArea?

    /// Start a due fetch when there is both demand and a position. The first
    /// drone may fetch immediately after a successful map-only request.
    public func pollIfDue(nowMs: Int64, area: AdsbArea?, demand: Demand,
                          firstDrone: Bool = false) {
        let becameLive = demand == .drone && (firstDrone || self.demand != .drone)
        self.demand = demand
        pollArea = area
        updatePollingStatus()
        guard demand != .idle, area != nil, !inFlight,
              nowMs >= nextFetchMs || (becameLive && lastFailure == nil) else { return }
        inFlight = true
        let gen = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard gen == self.generation, self.demand != .idle, let ref = self.pollArea else {
                self.inFlight = false
                return
            }
            await self.fetch(area: ref, generation: gen, scheduled: true)
        }
    }

    /// Stop polling (layer off, or demo mode): data already held ages out.
    public func pause() {
        guard status != .off else { return }
        generation += 1
        demand = .idle
        pollArea = nil
        status = .off
        feedIssue = nil
    }

    /// One explicit fetch, used by tests with an injected source.
    public func fetchNow(area ref: AdsbArea) async {
        guard !inFlight else { return }
        inFlight = true
        await fetch(area: ref, generation: generation, scheduled: false)
    }

    private func updatePollingStatus(explicit: Bool = false) {
        let interval = explicit ? Self.intervalMs : (demand.intervalMs ?? Self.intervalMs)
        let normal = lastFetchMs.map { $0 + interval } ?? 0
        nextFetchMs = max(normal, lastFailure?.retryAtMs ?? 0)
        let nextIssue = lastFailure.map { FeedIssue(code: $0.code, message: $0.message, retryAtMs: nextFetchMs) }
        if nextIssue != feedIssue { feedIssue = nextIssue }
        let nextStatus: FeedStatus
        if !explicit && demand == .idle {
            nextStatus = .idle
        } else if !explicit && pollArea == nil {
            nextStatus = .noPosition
        } else if let failure = lastFailure {
            nextStatus = .failed(failure.message, retryMs: nextFetchMs)
        } else {
            nextStatus = dataMs == nil ? .waiting : .ok
        }
        if status != nextStatus { status = nextStatus }
    }

    private func fetch(area ref: AdsbArea, generation gen: Int, scheduled: Bool) async {
        defer { inFlight = false }
        let started = clock()
        guard let url = AdsbLol.url(template: AdsbLol.template, lat: ref.lat, lon: ref.lon,
                                    radiusNM: ref.radiusNM) else {
            status = .noPosition
            return
        }
        do {
            let download = try await fetcher.download(from: url)
            let rx = clock()
            let snapshot = try AdsbLol.snapshot(download, receivedMs: rx)
            if gen == generation && (!scheduled || (demand != .idle && pollArea != nil)) {
                if let dataMs, snapshot.asOfMs < dataMs { throw AdsbError.staleAnswer }
                install(snapshot.aircraft, receivedMs: snapshot.asOfMs, area: ref, nowMs: rx)
                lastSuccessfulFetchMs = rx
                lastReplyStatus = snapshot.reported == 0 ? .empty : snapshot.aircraft.isEmpty ? .noPositions : .fresh
            }
            lastFetchMs = rx
            lastFailure = nil
            failures = 0
        } catch {
            failures += 1
            let now = max(clock(), started)
            lastFetchMs = now
            let code = (error as? AdsbError)?.code ?? "network"
            let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            var retry = now + Self.backoffMs(failures: failures)
            switch error as? AdsbError {
            case .rateLimited(let header):
                retry = max(retry, AdsbError.retryTime(header, nowMs: now))
            case .http(429):
                retry = max(retry, AdsbError.retryTime(nil, nowMs: now))
            default: break
            }
            lastFailure = FeedIssue(code: code, message: why, retryAtMs: retry)
        }
        if gen == generation { updatePollingStatus(explicit: !scheduled) }
    }

    /// Keep the fresh answer, plus earlier aircraft it no longer lists while
    /// their positions are under 60 s old; then the 32 nearest within the
    /// area's radius (anything beyond it is dropped).
    func install(_ fresh: [TrafficAircraft], receivedMs rx: Int64, area ref: AdsbArea, nowMs: Int64? = nil) {
        area = ref
        var byHex: [String: TrafficAircraft] = [:]
        for a in aircraft where a.ageS(nowMs: nowMs ?? rx) <= TrafficRules.presentS { byHex[a.hex] = a }
        for a in fresh {
            if let old = byHex[a.hex], old.seenMs > a.seenMs { continue }   // keep the newer position
            byHex[a.hex] = a
        }
        var ranked: [(d: Double, a: TrafficAircraft)] = []
        for a in byHex.values {
            let d = TrafficRules.distanceM(ref.lat, ref.lon, a.lat, a.lon)
            if d <= ref.radiusM { ranked.append((d, a)) }
        }
        ranked.sort { l, r in l.d != r.d ? l.d < r.d : l.a.hex < r.a.hex }
        let list: [TrafficAircraft] = ranked.prefix(TrafficRules.maxAircraft).map { $0.a }
        if list != aircraft { aircraft = list }
        dataMs = rx
    }

    /// Evaluate the rules; publishes only when something shown has changed.
    public func tick(nowMs: Int64, observer: TrafficObserver, drones: [TrafficDrone]) {
        // Retention: a position older than 60 s is gone.
        if aircraft.contains(where: { $0.ageS(nowMs: nowMs) > TrafficRules.presentS }) {
            aircraft.removeAll { $0.ageS(nowMs: nowMs) > TrafficRules.presentS }
        }
        // (the observer feeds LOW: aircraft in UAS airspace)
        let r = TrafficRules.evaluate(drones: drones, aircraft: aircraft, observer: observer,
                                      dataMs: dataMs, nowMs: nowMs, state: &state)
        // Publish when an alert, the stale flag or a count changes, and
        // otherwise once per second for the ages: a 2 Hz clock must not
        // redraw every traffic view twice a second (D14).
        let second = Int64(floor(Double(nowMs) / 1000))
        if second != publishedSecond || Self.shape(r) != Self.shape(result) {
            var q = r
            q.dataAgeS = q.dataAgeS.map { floor($0 + 0.5) }
            for i in q.alerts.indices { q.alerts[i].ageS = floor(q.alerts[i].ageS + 0.5) }
            publishedSecond = second
            if q != result { result = q }
        }
    }

    /// What an evaluation says, less the ages and distances that move every tick.
    private static func shape(_ r: TrafficResult) -> [String] {
        [r.haveData ? "d" : "-", r.stale ? "s" : "-", "\(r.aircraftCount)"]
            + r.alerts.map { "\($0.id)|\($0.level.rawValue)|\($0.held)|\($0.text)|\($0.action)" }
    }

    /// The `traffic` / `traffic_done` lines for a receiver, when a push is due:
    /// at once for a set not yet pushed, else every 10 s while the set is
    /// under 60 s old (plan §8.1). nil: nothing to send now.
    public func hostLinesIfDue(nowMs: Int64, unixS: Int64) -> [String]? {
        guard let d = dataMs else { return nil }
        let age = TrafficRules.ageS(seenMs: d, nowMs: nowMs)
        guard age <= TrafficRules.presentS else { return nil }
        let newSet = pushedDataMs != d
        if !newSet, let last = lastPushMs, nowMs - last < Self.pushIntervalMs { return nil }
        lastPushMs = nowMs
        pushedDataMs = d
        let present = aircraft.filter { $0.ageS(nowMs: nowMs) <= TrafficRules.presentS }
        return TrafficWire.hostLines(aircraft: present, nowMs: nowMs, unixS: unixS, dataAgeS: age)
    }

    /// Forget what was pushed (new receiver): the next due check sends at once.
    public func resetPush() {
        lastPushMs = nil
        pushedDataMs = nil
    }
}

// MARK: - Nearest traffic for a drone (the detail card's row)

public struct NearestTraffic: Equatable, Sendable {
    public var aircraft: TrafficAircraft
    public var horizM: Double
    /// Aircraft minus drone, both geometric (WGS-84); nil when either is unknown.
    public var vertM: Double?
    /// true closing, false opening, nil when no velocity is known.
    public var closing: Bool?

    /// "UAL123 B738 · 1.1 km · +90 m · closing"
    public var text: String {
        var parts = [[aircraft.name, aircraft.type].filter { !$0.isEmpty }.joined(separator: " "),
                     "\(TrafficRules.kmText(horizM)) km",
                     vertM.map { v in let i = Int(floor(v + 0.5)); return i >= 0 ? "+\(i) m" : "\(i) m" }
                         ?? "height unknown"]
        if let c = closing { parts.append(c ? "closing" : "opening") }
        return parts.joined(separator: " · ")
    }

    /// The nearest aircraft present (<= 60 s) to a drone position.
    public static func find(lat: Double, lon: Double, altGeoM: Double?, speedMps: Double?,
                            headingDeg: Double?, aircraft: [TrafficAircraft],
                            nowMs: Int64) -> NearestTraffic? {
        var best: NearestTraffic?
        for a in aircraft where a.ageS(nowMs: nowMs) <= TrafficRules.presentS {
            let o = TrafficRules.offsetM(lat, lon, a.lat, a.lon)
            let h = (o.dx * o.dx + o.dy * o.dy).squareRoot()
            if let b = best, b.horizM <= h { continue }
            var vert: Double?
            if let ag = a.altGeomM, ag.isFinite, let dg = altGeoM, dg.isFinite, dg > -999 { vert = ag - dg }
            var closing: Bool?
            if let gs = a.gsMps, gs.isFinite, let trk = a.trackDeg, trk.isFinite {
                let dsp = (speedMps ?? 0).isFinite ? (speedMps ?? 0) : 0
                let dhd = (headingDeg ?? 0).isFinite ? (headingDeg ?? 0) : 0
                let wx = gs * sin(trk * TrafficRules.deg) - dsp * sin(dhd * TrafficRules.deg)
                let wy = gs * cos(trk * TrafficRules.deg) - dsp * cos(dhd * TrafficRules.deg)
                let rr = o.dx * wx + o.dy * wy          // range rate x range
                if abs(rr) > 1e-6 { closing = rr < 0 }
            }
            best = NearestTraffic(aircraft: a, horizM: h, vertM: vert, closing: closing)
        }
        return best
    }
}
