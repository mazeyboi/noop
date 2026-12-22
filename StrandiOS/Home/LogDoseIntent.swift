// fork: "Log medicine" and "Log supplement" in the Shortcuts app (EXTRAS_PATCHES.md). Put them on an NFC tag on the
// pill box, or on the Action button.
import AppIntents
import NOOPExtras
import NOOPExtrasUI

struct LogDoseIntent: AppIntent {
    static let title: LocalizedStringResource = "Log medicine"
    static let description = IntentDescription("Logs one dose without opening the app. A planned dose already logged today isn't logged twice.")
    static let openAppWhenRun = false

    @Parameter(title: "Medicine") var medicine: MedicineEntity

    static var parameterSummary: some ParameterSummary { Summary("Log \(\.$medicine)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: ExtrasApp.shared.logFromShortcut(medicine.id)))
    }
}

struct LogSupplementIntent: AppIntent {
    static let title: LocalizedStringResource = "Log supplement"
    static let description = IntentDescription("Logs one supplement without opening the app. A planned one already logged today isn't logged twice.")
    static let openAppWhenRun = false

    @Parameter(title: "Supplement") var supplement: SupplementEntity

    static var parameterSummary: some ParameterSummary { Summary("Log \(\.$supplement)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: ExtrasApp.shared.logFromShortcut(supplement.id)))
    }
}

struct MedicineEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Medicine"
    static let defaultQuery = MedicineQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MedicineQuery: EntityQuery {
    /// Looks in both lists: a shortcut made before the two were split may point at a supplement.
    @MainActor func entities(for identifiers: [String]) async throws -> [MedicineEntity] {
        ExtrasApp.shared.products(nil).filter { identifiers.contains($0.id) }.map { MedicineEntity(id: $0.id, name: $0.name) }
    }
    @MainActor func suggestedEntities() async throws -> [MedicineEntity] {
        ExtrasApp.shared.products(.medicine).map { MedicineEntity(id: $0.id, name: $0.name) }
    }
}

struct SupplementEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Supplement"
    static let defaultQuery = SupplementQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SupplementQuery: EntityQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [SupplementEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
    @MainActor func suggestedEntities() async throws -> [SupplementEntity] {
        ExtrasApp.shared.products(.supplement).map { SupplementEntity(id: $0.id, name: $0.name) }
    }
}
