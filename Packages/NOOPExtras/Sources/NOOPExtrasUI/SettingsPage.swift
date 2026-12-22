#if os(iOS)
import NOOPExtras
import SwiftUI

/// Things you set once: the strap, Soma, reminders and food photos. Everything else about NOOP is in classic NOOP.
struct SettingsPage<StrapStatus: View, Devices: View>: View {
    @EnvironmentObject private var model: ExtrasApp
    let strapStatus: () -> StrapStatus
    let devices: () -> Devices
    let openClassic: () -> Void
    @AppStorage("theme.appearance") private var appearance = "system"   // NOOP's own key, so classic NOOP follows
    @State private var signingIn = false
    @State private var signInProblem: String?
    @State private var planModels: [String] = []

    var body: some View {
        Form {
            Section(header: Text("Strap").textCase(nil)) {
                NavigationLink { devices() } label: { strapStatus() }
                    .accessibilityIdentifier("settings-strap")
            }
            .listRowBackground(Color.surface)
            Section(header: Text("Soma").textCase(nil)) {
                ConnectionView()
                if model.hasToken {
                    DisclosureGroup("Missing something?") {
                        Text("On a new or reset iPhone, copy your log back from Soma. It adds what is missing and changes nothing else.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Copy from Soma") { Task { await model.restoreFromSoma() } }
                            .disabled(model.syncing || model.checking || model.hasLocalChanges)
                            .accessibilityIdentifier("copy-from-soma")
                        if model.hasLocalChanges {
                            Text("Wait until everything is sent, then try again.").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listRowBackground(Color.surface)
            Section(header: Text("Appearance").textCase(nil)) {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("appearance")
            }
            .listRowBackground(Color.surface)
            reminders(.medicine)
            reminders(.supplement)
            photos
            Section {
                Button("Open classic NOOP", action: openClassic).accessibilityIdentifier("open-classic")
            } footer: { Text("Trends, the coach, and the rest of NOOP's settings.") }
            .listRowBackground(Color.surface)
            Section(header: Text("Food data").textCase(nil)) {
                Text(GenericFoods.attribution)
                Text(ExtrasResources.openFoodFactsAttribution)
            }
            .font(.footnote).foregroundStyle(.secondary)
            .listRowBackground(Color.surface)
        }
        .logList()
        .navigationTitle("Settings")
    }

    @ViewBuilder private func reminders(_ kind: ProductKind) -> some View {
        let slots = model.reminderSlots(kind)
        if !slots.isEmpty {
            Section {
                ForEach(slots, id: \.self) { slot in ReminderRow(kind: kind, slot: slot) }
            } header: { Text(kind == .medicine ? "Medicine reminders" : "Supplement reminders").textCase(nil) } footer: {
                if kind == .medicine || model.reminderSlots(.medicine).isEmpty {
                    Text("Only when something isn't logged yet. Answer Taken or Skip on the notification.")
                }
            }
            .listRowBackground(Color.surface)
        }
    }

    private var photos: some View {
        Section {
            if model.providerSettings?.kind == .chatgpt {
                Picker("Model", selection: Binding(
                    get: { model.providerSettings?.model ?? ChatGPTProvider.autoModel },
                    set: { model.providerSettings = .init(kind: .chatgpt, model: $0, baseURL: nil) })) {
                    Text("Auto").tag(ChatGPTProvider.autoModel)
                    ForEach(planModels, id: \.self) { Text($0).tag($0) }
                }
                .task { planModels = (try? await model.chatGPT.availableModels()) ?? [] }
                Button("Sign out of ChatGPT", role: .destructive) { Task { await model.signOutOfChatGPT() } }
            } else {
                Button("Sign in with ChatGPT") {
                    signingIn = true
                    signInProblem = nil
                    Task { signInProblem = await model.signInWithChatGPT(); signingIn = false }
                }
                .disabled(signingIn)
                if let signInProblem { Text(signInProblem).foregroundStyle(.red) }
            }
        } header: { Text("Food photos").textCase(nil) } footer: {
            Text("Optional. Photos are sent to ChatGPT, which names the foods; the numbers come from the food table on this phone.")
        }
        .listRowBackground(Color.surface)
    }
}

/// Off by default. Turning it on asks for notifications once and starts at a sensible time for the slot.
private struct ReminderRow: View {
    @EnvironmentObject private var model: ExtrasApp
    let kind: ProductKind
    let slot: String
    @State private var notificationsOff = false

    private var minutes: Int? { model.reminderSettings[kind][slot] }

    var body: some View {
        HStack {
            Toggle(slot.slotTitle, isOn: Binding(get: { minutes != nil }, set: { on in
                if on {
                    Task {
                        notificationsOff = !(await model.reminders.allow())
                        guard !notificationsOff else { return }
                        model.reminderSettings[kind][slot] = ReminderSettings.usualMinutes(slot)
                    }
                } else { model.reminderSettings[kind][slot] = nil }
            }))
            .accessibilityIdentifier("reminder-\(kind.rawValue)-\(slot)")
            if let minutes {
                DatePicker("", selection: Binding(get: {
                    Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes * 60))
                }, set: { d in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                    model.reminderSettings[kind][slot] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                }), displayedComponents: .hourAndMinute)
                .labelsHidden()
            }
        }
        if notificationsOff {
            Text("Notifications are off for NOOP. Turn them on in iPhone Settings.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
#endif
