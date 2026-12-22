#if os(iOS)
import NOOPExtras
import SwiftUI

struct HealthReviewButton: View {
    let id: String
    @State private var review = false

    var body: some View {
        Button("Review sync issue") { review = true }
            .buttonStyle(.borderless)
            .sheet(isPresented: $review) { HealthReviewSheet(entryID: id) }
    }
}

struct HealthReviewSheet: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    var entryID: String?

    var body: some View {
        let issues = model.healthReview.filter { entryID == nil || $0.id == entryID }
        NavigationStack {
            List {
                if model.syncStateUnavailable {
                    Text("Couldn't read the latest sync status.")
                }
                ForEach(issues) { issue in
                    let entry = issue.entry
                    Section {
                        if let version = entry.rejectedVersion, !entry.corrected {
                            Text(version == 0 ? "Soma rejected this version." : "Soma has version \(version). Its value is unavailable here.")
                        } else {
                            valueRow(issue.hiddenInSoma ? "Soma: Hidden" : "Soma: \(value(entry.value))", at: entry.value.at)
                        }
                        valueRow(entry.source.deleted ? "This iPhone: Deleted · \(value(entry.source.data))" :
                                    "This iPhone: \(value(entry.source.data))", at: entry.source.data.at)
                    } header: {
                        Text(heading(entry.value)).textCase(nil)
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Soma's value counts. The iPhone value is kept in history.")
                            Link("Open this entry in Soma", destination: model.dayURL(dayString(entry.value)))
                        }
                    }
                    .listRowBackground(Color.surface)
                }
                if entryID == nil {
                    ForEach(model.refused) { item in
                        Section {
                            Text(item.reason)
                            Button("Keep on phone") { model.decideRefused(item.id, delete: false) }
                            Button("Delete", role: .destructive) { model.decideRefused(item.id, delete: true) }
                        } header: {
                            Text("Soma didn't accept: \(title(item.entry.data))").textCase(nil)
                        }
                        .listRowBackground(Color.surface)
                    }
                }
                if entryID == nil, model.rejectedSyncCount > 0 {
                    Section {
                        Text("\(model.rejectedSyncCount) uploads were rejected. The entries are still on this iPhone.")
                    }
                    .listRowBackground(Color.surface)
                } else if issues.isEmpty, !model.syncStateUnavailable {
                    Text("No entries need review.")
                }
            }
            .logList()
            .navigationTitle("Sync issues")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(.accentColor)
    }

    /// Symptoms say which day they belong to; other types keep their plain title.
    private func heading(_ data: HealthData) -> String {
        guard data.type == .migraine || data.type == .illness else { return title(data) }
        var date = data.at
        if let day = data.day {
            let p = day.split(separator: "-").compactMap { Int($0) }
            if p.count == 3, let d = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12)) { date = d }
        }
        return "\(title(data)), \(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))"
    }

    private func dayString(_ data: HealthData) -> String {
        if let day = data.day { return day }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: data.at)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func title(_ data: HealthData) -> String {
        switch data.type {
        case .dose: data.name ?? "Dose"
        case .migraine: "Migraine"
        case .illness: "Sick"
        case .note: "Note"
        case .weight: "Weight"
        }
    }

    private func value(_ data: HealthData) -> String {
        switch data.type {
        case .dose:
            [data.status == .skipped ? "Skipped" : "Taken", data.amount, data.slot?.slotTitle, data.note]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .migraine, .illness:
            data.severity.map { "\($0)/10" } ?? "No severity"
        case .note: data.text ?? ""
        case .weight: data.kg.map { "\($0.formatted()) kg" } ?? "No weight"
        }
    }

    private func valueRow(_ label: String, at: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
            Text(at.formatted(date: .abbreviated, time: .shortened))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
#endif
