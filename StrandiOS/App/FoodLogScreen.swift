// fork: the Food tab (EXTRAS_PATCHES.md). Our log in NOOP's own page frame, sky and rings, which only the app
// target can reach. Everything else is in Packages/NOOPExtras.
import NOOPExtrasUI
import StrandDesign
import SwiftUI

struct FoodLogScreen: View {
    var body: some View {
        ScreenScaffold(title: nil,
                       onRefresh: { await ExtrasApp.shared.sync(force: true) },
                       topBackground: liquidScaffoldSky()) {
            FoodLogContent { ring in
                if ring.showsNumber {
                    LiquidScoreGauge(score: ring.value, tint: ring.tint, diameter: ring.diameter, animated: true,
                                     maxValue: ring.goal > 0 ? ring.goal : .greatestFiniteMagnitude)
                } else {
                    LiquidVessel(value: ring.goal > 0 ? ring.value / ring.goal : 0, tint: ring.tint, animated: false,
                                 tapPassesThrough: true)
                }
            }
        }
    }
}
