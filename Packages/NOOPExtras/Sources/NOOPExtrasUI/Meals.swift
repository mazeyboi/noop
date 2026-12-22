#if os(iOS)
import AVFoundation
import NOOPExtras
import PhotosUI
import SwiftUI
import UIKit

/// What the food rows and sheets are doing. Kept by the page, like `MedicineState`.
struct FoodState {
    var adding = false
    var picked: PhotosPickerItem?
    var checking: FoodEntry?
    var reading = false
    var deleting: FoodEntry?
    /// A row was tapped: check it, or read its photo.
    var opening: FoodEntry?
    var waitingForPhoto = false
    var waitingEntry: FoodEntry?
    var signingIn = false
    var checkIn = false
    var followUp: AddFollowUp?
    var barcodeMeal: MealType?
    var quickMeal: MealType?
    var choosing = false
    /// The meal a photo in progress was started from.
    var photoMeal: MealType?
}

extension FoodEntry {
    var canReview: Bool { !deleted && (status == .logged || (needsReview && !items.isEmpty)) }
}

/// The day's meals in order. Nothing from a photo counts before you have checked it.
struct MealsSection: View {
    @EnvironmentObject private var model: ExtrasApp
    let plan: DayPlan
    @Binding var state: FoodState

    var body: some View {
        if state.reading {
            Section { HStack(spacing: 12) { ProgressView(); Text("Reading your meal...").foregroundStyle(.secondary) } }
                .listRowBackground(Color.surface)
        }
        if !model.earlierUnlogged.isEmpty {
            Section(header: Text("Not logged yet").textCase(nil)) {
                ForEach(model.earlierUnlogged) { e in mealRow(e, showDay: true) }
            }
            .listRowBackground(Color.surface)
        }
        let entries = plan.sections.flatMap(\.entries)
        Section(header: Text("Meals").textCase(nil)) {
            ForEach(entries) { e in mealRow(e, showDay: false) }
            if entries.isEmpty {
                Text("Nothing logged yet.").foregroundStyle(.secondary).accessibilityIdentifier("day-empty")
            }
        }
        .listRowBackground(Color.surface)
    }

    private func mealRow(_ e: FoodEntry, showDay: Bool) -> some View {
        Button { state.opening = e } label: { row(e, showDay: showDay) }
            .swipeActions { Button("Delete", role: .destructive) { state.deleting = e } }
            .accessibilityIdentifier("meal-\(e.meal.rawValue)")
    }

    private func row(_ e: FoodEntry, showDay: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.items.isEmpty ? "Photo" : e.items.map(\.name).joined(separator: ", ")).lineLimit(2)
                Text([e.meal.title, showDay ? dayName(e.at) : nil, e.at.formatted(date: .omitted, time: .shortened)]
                    .compactMap { $0 }.joined(separator: ", "))
                    .font(.subheadline).foregroundStyle(.secondary)
                if e.isCounted, e.somaTotals != nil { CorrectedMark() }
            }
            Spacer()
            switch e.isCounted ? EntryStatus.logged : e.status {
            case .logged: Text("\(Int(e.shownTotals.kcal.rounded())) kcal").monospacedDigit()
            case .pending where e.canReview: Text("Check it").foregroundStyle(Color.logAccent)
            case .failed, .pending:
                if model.canEstimate {
                    Text("Tap to retry").foregroundStyle(Color.logAccent)
                } else if model.demo {
                    Text("Not read yet").foregroundStyle(.secondary)
                } else {
                    Text("Sign in to read").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The sheets behind the food rows and the Food button.
struct FoodSheets: ViewModifier {
    @EnvironmentObject private var model: ExtrasApp
    @Binding var state: FoodState
    private let hasCamera = AVCaptureDevice.default(for: .video) != nil

    init(state: Binding<FoodState>) { _state = state }

    func body(content: Content) -> some View {
        content
        .onChange(of: state.opening) { _, e in
            guard let e else { return }
            state.opening = nil
            open(e)
        }
        .sheet(item: $state.checking) { entry in MealReview(entry: entry) }
        .sheet(isPresented: $state.adding, onDismiss: runFollowUp) {
            AddFoodHome(hasCamera: hasCamera) { state.followUp = $0 }
        }
        .sheet(isPresented: $state.checkIn) { if let coach = model.coach { CheckInSheet(coach: coach) } }
        .sheet(item: $state.barcodeMeal) { meal in BarcodeSheet(meal: meal) }
        .sheet(item: $state.quickMeal) { meal in QuickAddSheet(meal: meal).presentationDetents([.medium, .large]) }
        .photosPicker(isPresented: $state.choosing, selection: $state.picked, matching: .images)
        .alert((!model.canEstimate || state.waitingEntry?.errorText == nil) ? "Photo waiting" : "Couldn't read the photo", isPresented: $state.waitingForPhoto) {
            if !model.demo, !model.canEstimate || state.waitingEntry?.errorNeedsSignIn == true {
                Button("Sign in with ChatGPT", action: signIn)
                    .disabled(state.signingIn)
            }
            if model.canEstimate, let e = state.waitingEntry {
                Button("Try again") { open(e) }
            }
            if let e = state.waitingEntry {
                Button("Delete photo", role: .destructive) { state.deleting = e }
            }
            Button("OK", role: .cancel) {}
        } message: {
            if model.canEstimate, let why = state.waitingEntry?.errorText {
                // The provider's own reason, never a guess about the connection; the raw status is the small second line.
                Text(why + (state.waitingEntry?.errorDetail.map { "\n\nDetails: " + $0 } ?? ""))
            } else if model.canEstimate {
                Text("Try again, or choose another photo.")
            } else if model.demo {
                Text("This photo is still waiting to be read.")
            } else {
                Text("Sign in with ChatGPT to read your saved photo.")
            }
        }
        .confirmationDialog("Delete this meal?", isPresented: Binding(get: { state.deleting != nil }, set: { if !$0 { state.deleting = nil } }),
                            titleVisibility: .visible, presenting: state.deleting) { e in
            Button("Delete", role: .destructive) { model.deleteFood(e) }
        } message: { _ in Text("It is removed here and in Soma.") }
        .task(id: state.picked) {
            guard let item = state.picked else { return }
            let data = try? await item.loadTransferable(type: Data.self)
            state.picked = nil
            if let data, let image = UIImage(data: data) { read(image, takenAt: PhotoTime.taken(data), meal: state.photoMeal) }
            else { model.banner = "Couldn't read this photo. Choose another." }
        }
    }

    private func runFollowUp() {
        guard let next = state.followUp else { return }
        state.followUp = nil
        switch next {
        case .photo(let image, let meal): read(image, meal: meal)
        case .library(let meal): state.photoMeal = meal; state.choosing = true
        case .barcode(let meal): state.barcodeMeal = meal
        case .quick(let meal): state.quickMeal = meal
        }
    }

    private func signIn() {
        guard !state.signingIn else { return }
        state.signingIn = true
        Task {
            if let why = await model.signInWithChatGPT() { model.banner = why }
            state.signingIn = false
        }
    }

    private func read(_ image: UIImage, takenAt: Date? = nil, meal: MealType? = nil) {
        state.reading = true
        Task {
            let entry = await model.logPhoto(image, takenAt: takenAt, meal: meal)
            state.reading = false
            if let entry, entry.canReview { state.checking = entry }
            else if let entry, model.canEstimate, entry.errorText != nil { state.waitingEntry = entry; state.waitingForPhoto = true }  // say why now, not on the next tap
        }
    }


    private func open(_ e: FoodEntry) {
        if e.canReview {
            state.checking = e
            return
        }
        guard !state.reading else { return }
        state.waitingEntry = e
        guard model.canEstimate else {
            state.waitingForPhoto = true
            return
        }
        state.reading = true
        Task {
            await model.retry(e)
            state.reading = false
            guard let updated = try? model.store?.entry(id: e.id), !updated.deleted else { return }
            if updated.canReview {
                state.checking = updated
            } else {
                state.waitingEntry = updated
                state.waitingForPhoto = true
            }
        }
    }
}
#endif
