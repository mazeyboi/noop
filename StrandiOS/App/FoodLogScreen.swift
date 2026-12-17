// fork: the Food tab (EXTRAS_PATCHES.md). Our log in NOOP's own page frame, sky and liquid gauge, which only the
// app target can reach. Everything else is in Packages/NOOPExtras.
import NOOPExtrasUI
import StrandDesign
import SwiftUI

struct FoodLogScreen: View {
    var body: some View {
        ScreenScaffold(title: "Food",
                       subtitle: "What you eat and drink",
                       onRefresh: { await ExtrasApp.shared.sync(force: true) },
                       topBackground: liquidScaffoldSky()) {
            FoodLogContent { LiquidVessel(value: $0, tint: StrandPalette.accent, animated: true) }
        }
    }
}
