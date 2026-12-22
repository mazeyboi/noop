#if os(iOS)
import NOOPExtras
import SwiftUI

/// One quiet line at the end of Food and Health: when it last synced. Orange only when something failed.
struct SyncFooter: View {
    @EnvironmentObject private var model: ExtrasApp

    private struct Line {
        var icon: String
        var title: LocalizedStringKey
        var detail: LocalizedStringKey?
        var failed = false
        var retry = false
    }

    private var state: Line? {
        if !model.hasToken { return Line(icon: "icloud.slash", title: "Not connected to Soma") }
        if let error = model.syncError {
            if error == .unauthorized { return Line(icon: "exclamationmark.icloud", title: "Soma access expired", detail: "Open Settings to reconnect", failed: true) }
            if error == .unreachable || model.connection == .offline {
                return Line(icon: "exclamationmark.icloud", title: "Couldn't reach Soma",
                             detail: model.hasLocalChanges ? "Will send when online" : nil, failed: true, retry: true)
            }
            if error == .http(409) && !model.healthReview.isEmpty {
                return Line(icon: "exclamationmark.icloud", title: "Some changes need review", failed: true)
            }
            return Line(icon: "exclamationmark.icloud", title: "Couldn't sync", failed: true, retry: true)
        }
        if model.syncing { return Line(icon: "arrow.triangle.2.circlepath", title: "Sending to Soma...") }
        // Refused or set-aside entries are never sent again by themselves: say so here, not only in Settings.
        if !model.healthReview.isEmpty || model.rejectedSyncCount > 0 || !model.refused.isEmpty {
            return Line(icon: "exclamationmark.icloud", title: "Some changes need review", detail: "Open Settings to check", failed: true)
        }
        if model.hasLocalChanges { return Line(icon: "icloud.and.arrow.up", title: "Changes waiting to send") }
        if let done = model.lastSync?.finishedAt {
            return Line(icon: "checkmark.icloud", title: "Synced \(done.formatted(date: .omitted, time: .shortened))")
        }
        return nil
    }

    var body: some View {
        if let state {
            let tint: Color = state.failed ? .red : .secondary
            HStack(spacing: 8) {
                Button { model.wantsSettings = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: state.icon).foregroundStyle(tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.title).fontWeight(.semibold).foregroundStyle(tint)
                            if let detail = state.detail { Text(detail).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Opens Settings")
                .accessibilityIdentifier("sync-footer")
                if state.retry {
                    Button("Retry") { Task { await model.sync(force: true) } }
                        .buttonStyle(.borderless).foregroundStyle(Color.logAccent).fontWeight(.semibold)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("sync-retry")
                }
            }
            .font(.footnote)
            .multilineTextAlignment(.leading)
        }
    }
}

struct ConnectionView: View {
    @EnvironmentObject private var model: ExtrasApp
    @State private var review = false
    @State private var code = ""
    var showActions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.checking {
                HStack {
                    ProgressView()
                    Text("Checking connection to Soma...")
                }
                if showActions { Button("Cancel", action: model.cancelConnection).buttonStyle(.borderless) }
            } else {
                switch model.connection {
                case .connected, .existing:
                    if model.syncError != .unauthorized {
                        Text(model.connection == .connected ? "Connected to Soma" : "Already connected to Soma")
                            .fontWeight(.semibold)
                    }
                    syncStatus
                case .denied:
                    status("Soma didn't accept that code", "Make a new one in Soma and paste it here.")
                    codeField
                case .offline:
                    status("Soma is offline", "Try again when your phone can reach Soma.")
                    retryActions
                case .failed:
                    status("Couldn't connect to Soma", "Try again, or paste a new code.")
                    retryActions
                    codeField
                case .cancelled, nil:
                    if model.hasToken {
                        syncStatus
                    } else if showActions {
                        status("Not connected", "Everything is saved on this phone. Paste this phone's code from Soma to send it there.")
                        codeField
                    } else {
                        Text("Saved on this phone.")
                    }
                }
            }
            if !model.refused.isEmpty {
                Button("\(model.refused.count) \(model.refused.count == 1 ? "entry" : "entries") Soma didn't accept - tap to see") { review = true }
                    .buttonStyle(.borderless).tint(.logAccent).foregroundStyle(Color.logAccent)
            }
            if !model.healthReview.isEmpty || model.rejectedSyncCount > 0 {
                Button("Review sync issues") { review = true }.buttonStyle(.borderless).tint(.logAccent).foregroundStyle(Color.logAccent)
            }
            if let last = model.lastDelivery {
                Text("Last delivery \(last.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .textCase(nil)
        .sheet(isPresented: $review) { HealthReviewSheet() }
    }

    @ViewBuilder private var syncStatus: some View {
        if model.syncError == .unauthorized {
            status("Soma access expired", "Make a new code in Soma and paste it here.")
            codeField
        } else if model.syncing {
            Text("Sending to Soma...")
        } else if let error = model.syncError, error != .http(409) || model.healthReview.isEmpty {
            switch error {
            case .unreachable:
                Text("Soma is unreachable. Unsynced entries stay on this phone.")
            default:
                Text("Couldn't sync with Soma. Unsynced entries stay on this phone.")
            }
            if showActions {
                Button("Send") { Task { await model.sync(force: true) } }
                    .buttonStyle(.borderless).foregroundStyle(Color.logAccent).fontWeight(.semibold)
                    .accessibilityIdentifier("settings-send")
            }
        } else if model.syncStateUnavailable {
            Text("Couldn't read the sync status on this phone.")
        } else if !model.healthReview.isEmpty || model.rejectedSyncCount > 0 {
            Text("Some changes need review.")
        } else if model.hasLocalChanges {
            HStack {
                Text("Changes waiting to send")
                if showActions {
                    Spacer()
                    Button("Send") { Task { await model.sync(force: true) } }
                        .buttonStyle(.borderless).foregroundStyle(Color.logAccent).fontWeight(.semibold)
                        .accessibilityIdentifier("settings-send")
                }
            }
        } else if let at = model.lastSync?.finishedAt {
            Text("All sent to Soma · \(at, format: .relative(presentation: .named))")
        } else {
            Text(showActions ? "Your medicine and supplements arrive with the first sync." : "Waiting to sync with Soma.")
        }
    }

    private func status(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// The code is checked with Soma before it is kept, and only a code Soma has turned down is replaced.
    @ViewBuilder private var codeField: some View {
        if showActions {
            HStack {
                SecureField("Code from Soma", text: $code)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("soma-code")
                Button("Connect") {
                    model.connect(code.trimmingCharacters(in: .whitespacesAndNewlines))
                    code = ""
                }
                .buttonStyle(.borderless).foregroundStyle(trimmedCode.isEmpty ? Color.secondary : Color.logAccent).fontWeight(.semibold)
                .disabled(trimmedCode.isEmpty)
            }
            .frame(minHeight: 44)
        }
    }

    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    @ViewBuilder private var retryActions: some View {
        if showActions {
            Button("Retry", action: model.retryConnection).buttonStyle(.borderless).tint(.logAccent).foregroundStyle(Color.logAccent)
            Button("Cancel", action: model.cancelConnection).buttonStyle(.borderless).tint(.logAccent).foregroundStyle(Color.logAccent)
        }
    }
}
#endif
