#if os(iOS) && DEBUG
import NOOPExtras
import UIKit

/// Made-up meals for screenshots in the simulator (`--demo-food`). Not in the app people install.
enum DemoFood {
    static func seed(store: ExtrasStore, photos: PhotoStore) {
        let now = Date()
        guard (try? store.entries(on: now))?.isEmpty == true else { return }
        func item(_ query: String, _ name: String, _ grams: Double) -> EntryItem {
            var i = GenericFoods.shared.search(query).first?.item(grams: grams)
                ?? EntryItem(name: name, grams: grams, nutrients: Nutrients(kcal: grams))
            i.name = name
            return i
        }
        try? store.save(Targets(kcal: 2200, proteinG: 140, carbsG: 230, fatG: 70))
        try? store.save(FoodEntry.new(at: now, meal: .breakfast, method: .search, items: [item("oats", "Oats", 60), item("milk whole", "Milk", 250)]))
        try? store.save(FoodEntry.new(at: now, meal: .lunch, method: .search, items: [item("salmon cooked", "Salmon", 150), item("potatoes boiled", "Potatoes", 220)]))
        guard let png = ExtrasResources.samplePNG(), let jpeg = UIImage(data: png)?.jpegData(compressionQuality: 0.7),
              let photo = try? photos.save(jpeg: jpeg) else { return }
        var draft = FoodEntry.new(at: now, meal: .dinner, method: .photo_ai, status: .pending)
        draft.photoId = photo
        draft.items = [item("chicken breast roasted", "Chicken breast", 160), item("rice white cooked", "Rice", 200),
                       EntryItem(name: "Brown sauce", grams: 60, nutrients: Nutrients(kcal: 70, proteinG: 1, carbsG: 5, fatG: 5))]
        draft.confidence = .medium
        draft.aiOriginal = FoodEstimate(items: draft.items.map {
            .init(name: $0.name, grams: $0.grams ?? 0, kcal: $0.nutrients.kcal, proteinG: $0.nutrients.proteinG,
                  carbsG: $0.nutrients.carbsG, fatG: $0.nutrients.fatG)
        }, confidence: .medium, note: "")
        try? store.save(draft)
    }
}
#endif
