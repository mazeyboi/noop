#if os(iOS)
import NOOPExtras
import StrandDesign
import SwiftUI

/// The log's colours. Change them here and every screen follows. Canvas, cards and accent are NOOP's own.
extension Color {
    static let logBackground = StrandPalette.surfaceBase
    static let surface = StrandPalette.surfaceRaised
    /// What you typed, and what you can tap.
    static var logAccent: Color { StrandPalette.accent }
    /// Text on the accent colour.
    static let onAccent = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white })
    /// What the strap or the scale measured.
    static var measured: Color { StrandPalette.effortColor }
    /// Soma's colour for "corrected in Soma" (#b49be6), the same on the web.
    static let somaViolet = Color(red: 0xb4 / 255, green: 0x9b / 255, blue: 0xe6 / 255)
}

/// "Corrected in Soma": the words, then Soma's violet square. VoiceOver reads the words only.
struct CorrectedMark: View {
    var body: some View {
        HStack(spacing: 6) {
            Text("Corrected in Soma")
            Rectangle().fill(Color.somaViolet).frame(width: 8, height: 8).accessibilityHidden(true)
        }
        .font(.subheadline).foregroundStyle(.secondary)
    }
}

extension View {
    /// The canvas for every List and Form. Rows use `Color.surface`.
    func logList() -> some View {
        scrollContentBackground(.hidden).background(Color.logBackground)
    }
}

extension View {
    /// Typing replaces the number already in the field, instead of adding digits to it.
    func replacesOnTyping() -> some View {
        onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            // On the next turn: UIKit places the cursor after this notification.
            DispatchQueue.main.async { (note.object as? UITextField)?.selectAll(nil) }
        }
    }
}

/// Side by side; at the largest text sizes each one gets its own line instead of being squeezed.
struct Measures<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    @ViewBuilder let content: Content

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout { content }
    }
}

/// A row's value with a quiet label under it.
struct Measure: View {
    let label: LocalizedStringKey
    let value: String?
    var unit = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "\u{2013}").font(.title3.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(value == nil ? .secondary : .primary)
                if value != nil, !unit.isEmpty { Text(unit).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(value.map { $0 + (unit.isEmpty ? "" : " " + unit) } ?? "No data")
    }
}

/// "Today", "Yesterday", else "Thu 18 Dec".
func dayName(_ date: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(date) { return "Today" }
    if cal.isDateInYesterday(date) { return "Yesterday" }
    return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
}

func clock(_ at: Date) -> String { at.formatted(date: .omitted, time: .shortened) }
func kiloText(_ kg: Double) -> String { kg.formatted(.number.precision(.fractionLength(1))) }
#endif
