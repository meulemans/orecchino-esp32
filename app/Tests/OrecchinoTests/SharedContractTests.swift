// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Orecchino

private let vectors = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("tests/vectors")

@Suite struct SharedDroneguideContractTests {
    private struct Scenarios: Decodable {
        struct Step: Decodable {
            let at: Date
            let stale: Bool
            let activeIds: [String]
            let unknownIds: [String]
        }

        let snapshotAt: Date
        let zoneIds: [String]
        let unknownAltitudeCount: Int
        let live: [Step]
        let imported: [Step]

        init() throws {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            self = try decoder.decode(Self.self, from: Data(contentsOf: vectors.appendingPathComponent("droneguide/scenarios.json")))
        }
    }

    private struct LiveCache: Encodable {
        struct Record: Encodable {
            let raw: Data
            let loadedAt: Date
            let snapshotAt: Date
        }
        let version = 1
        let liveEnabled = true
        let live: Record
    }

    private let input = vectors.appendingPathComponent("droneguide/snapshot.geojson")

    @MainActor @Test func liveSnapshotExpiresAtThirtyMinutes() throws {
        let fixture = try Scenarios()
        let name = "Orecchino-contract-\(UUID().uuidString)"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file)
        }

        let record = LiveCache.Record(raw: try Data(contentsOf: input),
                                      loadedAt: fixture.snapshotAt, snapshotAt: fixture.snapshotAt)
        try JSONEncoder().encode(LiveCache(live: record)).write(to: file)
        let service = DroneguideService(cacheURL: file, defaults: defaults)
        service.start()
        // The main actor switches live off before the scheduled refresh starts.
        defer { service.setLive(false) }
        #expect(service.source == .live)
        check(service, fixture, fixture.live)
    }

    @MainActor @Test func importEvaluatesValidityInsteadOfSnapshotFlags() async throws {
        let fixture = try Scenarios()
        let name = "Orecchino-contract-\(UUID().uuidString)"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file)
        }

        let service = DroneguideService(cacheURL: file, defaults: defaults)
        await service.importFile(input)
        #expect(service.source == .imported && service.actionError == nil)
        check(service, fixture, fixture.imported)
    }

    @MainActor private func check(_ service: DroneguideService, _ fixture: Scenarios, _ steps: [Scenarios.Step]) {
        #expect(service.zones.map(\.id) == fixture.zoneIds)
        #expect(service.unknownAltitudeCount == fixture.unknownAltitudeCount)
        service.activeOnly = true
        for step in steps {
            #expect(service.stale(at: step.at) == step.stale)
            let active = service.zones.filter { service.includes($0, at: step.at) }
            let unknown = service.zones.filter { service.activity(for: $0, at: step.at) == .unknown }
            #expect(active.map(\.id) == step.activeIds, "at \(step.at)")
            #expect(unknown.map(\.id) == step.unknownIds, "at \(step.at)")
        }
    }
}

@Suite struct SharedReceiverContractTests {
    @MainActor @Test func tracksOptionalCountersAndLogEpoch() throws {
        let raw = try String(contentsOf: vectors.appendingPathComponent("protocol/receiver.ndjson"), encoding: .utf8)
        let lines = raw.split(separator: "\n").map(String.init)
        try #require(lines.count == 6)

        let model = AppModel(startServices: false)
        model.ingest(line: lines[0])
        #expect(model.stats.uptimeMs == 1000 && model.stats.usbDrop == nil && model.stats.ridPaused == nil && model.receiverCaps == nil)

        model.ingest(line: lines[1])
        #expect(model.stats.uptimeMs == 2000 && model.stats.usbDrop == 12 &&
                model.stats.bleDrop == 3 && model.stats.bleRxDrop == 1 && model.stats.ridPaused == true)
        #expect(model.receiverCaps == ["log", "log_since"])

        model.ingest(line: lines[2])
        #expect(model.stats.uptimeMs == 3000 && model.stats.usbDrop == nil &&
                model.stats.bleDrop == nil && model.stats.bleRxDrop == nil && model.stats.ridPaused == false)

        let log = model.deviceLog
        log.phase = .fetching
        model.ingest(line: lines[3])
        #expect(log.entries.isEmpty)
        model.ingest(line: lines[4])
        #expect(log.phase == .done && log.totalEver == 8 && log.cursor == 8)
        #expect(log.entries.map(\.index) == [7] && log.entries.first?.displayName == "SYNTHETIC-01")
        model.ingest(line: lines[5])
        #expect(log.entries.count == 1 && log.clearedSinceRead && log.cursor == 0)
    }
}

@Suite struct SharedADSBSnapshotContractTests {
    @Test func validatesCountsBeforeFilteringAircraft() throws {
        let data = try Data(contentsOf: vectors.appendingPathComponent("net/adsb_lol_snapshot_contract.json"))
        let fixture = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let received = try #require(fixture["receivedMs"] as? Int64)
        let cases = try #require(fixture["cases"] as? [[String: Any]])
        for item in cases {
            let name = try #require(item["name"] as? String)
            let body = try #require(item["body"] as? [String: Any])
            let raw = try JSONSerialization.data(withJSONObject: body)
            if item["reject"] as? Bool == true {
                #expect(throws: AdsbError.self, "\(name)") {
                    try AdsbLol.parse(raw, receivedMs: received)
                }
            } else {
                let aircraft = try AdsbLol.parse(raw, receivedMs: received)
                #expect(aircraft.map(\.hex) == item["ids"] as? [String], "\(name)")
                #expect(aircraft.map { received - $0.seenMs } == item["agesMs"] as? [Int64], "\(name)")
            }
        }
    }
}
