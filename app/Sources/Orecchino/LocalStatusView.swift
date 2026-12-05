import SwiftUI

/// Local diagnostics deliberately display ages and state without coordinates.
@MainActor struct LocalStatusView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Local Status").font(.title2.bold())
            row("Receiver", receiverStatus)
            row("Location", locationStatus)
            row("ADS-B", trafficStatus)
            row("Droneguide", droneguideStatus)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 470)
    }

    private func row(_ title: LocalizedStringKey, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(lines.joined(separator: "\n"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private var receiverStatus: [String] {
        if model.demoMode { return ["Simulation active"] }
        let health = model.receiverHealth
        var lines = [model.receiverStatusText]
        if health == .receiving {
            lines.append(model.stats.ridPaused == nil ? "Detection status unavailable from this firmware" : "Remote ID listening")
        }
        if let message = model.receiverLastMessage {
            lines.append("Last message \(age(of: message)) ago")
        }
        return lines
    }

    private var locationStatus: [String] {
        let location = model.location
        if let fix = location.currentLocation {
            var line = "Last fix \(age(of: fix.timestamp)) ago"
            if fix.horizontalAccuracy.isFinite && fix.horizontalAccuracy >= 0 {
                let accuracy = fix.horizontalAccuracy.formatted(.number.precision(.fractionLength(0)))
                line += " · ±\(accuracy) m"
            }
            return [line] + (location.lastError.map { [$0] } ?? [])
        }
        return [(location.problem ?? "No location fix").capitalized, location.problemHelp]
    }

    private var trafficStatus: [String] {
        if model.demoMode { return ["Simulated traffic"] }
        if !model.showTraffic { return ["Off"] }
        let traffic = model.traffic
        let nowMs = TrafficRules.nowMs(model.now)
        var lines: [String]
        switch traffic.dataStatus(nowMs: nowMs) {
        case .none: lines = ["No traffic data received"]
        case .empty: lines = ["Current data · No aircraft reported in range"]
        case .noPositions: lines = ["Current data · No usable aircraft positions"]
        case .fresh: lines = ["Current traffic data"]
        case .stale: lines = ["Traffic data is out of date"]
        }
        if let dataMs = traffic.dataMs {
            lines.append("Data age \(age(of: Date(timeIntervalSince1970: Double(dataMs) / 1000)))")
        }
        if let reception = traffic.lastSuccessfulFetchMs {
            let date = Date(timeIntervalSince1970: Double(reception) / 1000)
            lines.append("Last valid reply \(age(of: date)) ago")
        }
        switch traffic.status {
        case .off, .ok, .failed: break
        case .idle: lines.append("Waiting for a drone or for the map to be visible")
        case .noPosition: lines.append("Waiting for a position")
        case .waiting: lines.append("Fetching traffic")
        }
        if let issue = traffic.feedIssue {
            lines.append(issue.message)
            if issue.retryAtMs > nowMs {
                let retry = Date(timeIntervalSince1970: Double(issue.retryAtMs) / 1000)
                lines.append("Retry after \(retry.formatted(date: .abbreviated, time: .shortened))")
            }
        }
        return lines
    }

    private var droneguideStatus: [String] {
        let service = model.droneguide
        var lines: [String]
        switch service.source {
        case nil: lines = [service.liveEnabled ? "Waiting for data from skeyes" : "No geozones loaded"]
        case .imported: lines = ["Imported geozones · Activity follows the published schedules"]
        case .live:
            lines = [service.stale(at: model.now) ? "Cached geozones · Activity unconfirmed" : "Latest geozones from skeyes"]
        }
        if let date = service.snapshotAt ?? service.loadedAt {
            lines.append("\(service.source == .live ? "Snapshot" : "Imported") \(date.formatted(date: .abbreviated, time: .shortened))")
        }
        if let error = service.refreshError ?? service.actionError { lines.append(error) }
        return lines
    }

    private func age(of date: Date) -> String {
        fmtAge(max(0, model.now.timeIntervalSince(date)))
    }
}
