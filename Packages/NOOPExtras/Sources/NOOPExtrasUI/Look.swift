#if os(iOS)
import StrandDesign
import SwiftUI

/// NOOP's look for our screens. The app's own pieces for this (`card` in HydrationView, `LiquidPressStyle`) live in
/// the app target, which a package can't import, so these repeat their few lines on the same design tokens.
struct LogCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content
    @AppStorage(CardAppearancePrefs.opacityKey) private var opacityPercent = CardAppearancePrefs.defaultPercent

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.gap, content: content)
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NoopPanelSurface(cornerRadius: 22, surfaceOpacity: max(0, min(1, Double(opacityPercent) / 100))))
    }
}

struct LogPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

/// A form on NOOP's canvas with NOOP's card colour behind its rows, instead of Apple's grey.
struct LogForm<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Form {
            Group(content: content).listRowBackground(StrandPalette.surfaceRaised)
        }
        .font(StrandFont.body)
        .scrollContentBackground(.hidden)
        .background(StrandPalette.surfaceBase.ignoresSafeArea())
        .tint(StrandPalette.accent)
        .contentMargins(.top, 8, for: .scrollContent)
        .listSectionSpacing(.compact)
    }
}

/// The small heading above a group, like the ones on NOOP's Today.
struct LogHead: View {
    let title: LocalizedStringKey
    var trailing: String?
    init(_ title: LocalizedStringKey, trailing: String? = nil) { self.title = title; self.trailing = trailing }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(StrandFont.overline).tracking(1.6).textCase(.uppercase)
            Spacer()
            if let trailing { Text(trailing).font(StrandFont.caption).textCase(nil).monospacedDigit() }
        }
        .foregroundStyle(StrandPalette.textTertiary)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A form section under such a heading.
struct LogSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content
    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }
    var body: some View { Section(content: content, header: { LogHead(title) }) }
}

/// A tappable card row: mark, title over a line of detail, value, chevron. The same row as "Your cards" on Today.
struct LogRow<Mark: View>: View {
    let title: String
    let detail: String
    var detailColor: Color = StrandPalette.textTertiary
    var value = ""
    var tint: Color?
    @ViewBuilder let mark: () -> Mark
    let action: () -> Void
    @AppStorage(CardAppearancePrefs.opacityKey) private var opacityPercent = CardAppearancePrefs.defaultPercent

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                mark().frame(width: 30, height: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(StrandFont.overlineScaled(11)).tracking(1.0).textCase(.uppercase)
                        .foregroundStyle(StrandPalette.textPrimary).lineLimit(1)
                    Text(detail).font(StrandFont.caption).foregroundStyle(detailColor).lineLimit(2)
                }
                Spacer(minLength: 8)
                Text(value).font(StrandFont.number(17)).foregroundStyle(StrandPalette.textPrimary)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StrandPalette.textTertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NoopPanelSurface(tint: tint, cornerRadius: 20,
                                         surfaceOpacity: max(0, min(1, Double(opacityPercent) / 100))))
            .contentShape(Rectangle())
        }
        .buttonStyle(LogPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel([title, detail, value].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// A row that leads somewhere, like the rows in NOOP's More tab.
struct LogLink: View {
    let title: LocalizedStringKey
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17)).foregroundStyle(StrandPalette.accent)
                    .frame(width: 26).accessibilityHidden(true)
                Text(title).font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StrandPalette.textTertiary).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(LogPressStyle())
    }
}

/// NOOP's own day picker, on the day our log shows.
struct LogDayBar: View {
    @ObservedObject private var app = ExtrasApp.shared

    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        let offset = Calendar.current.dateComponents([.day], from: app.day, to: today).day ?? 0
        DayNavBar(selectedOffset: max(0, offset), today: today) { app.shiftDay(offset - $0) }
    }
}

/// A small meal photo. Decoded once and off the main thread, so scrolling stays smooth.
struct PhotoThumb: View {
    let photoId: String
    @State private var image: UIImage?
    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        ZStack {
            StrandPalette.surfaceInset
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "camera").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: photoId) {
            if let known = Self.cache.object(forKey: photoId as NSString) { image = known; return }
            let path = ExtrasApp.shared.photos.url(id: photoId).path
            let small = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let full = UIImage(contentsOfFile: path), full.size.width > 0, full.size.height > 0 else { return nil }
                let scale = 90 / min(full.size.width, full.size.height)
                return full.preparingThumbnail(of: CGSize(width: full.size.width * scale, height: full.size.height * scale))
            }.value
            if let small { Self.cache.setObject(small, forKey: photoId as NSString) }
            image = small
        }
    }
}
#endif
