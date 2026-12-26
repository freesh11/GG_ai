import SwiftUI
import UIKit

struct AvatarView: View {
    @Environment(DataStore.self) private var store
    let characterID: UUID
    let name: String
    var size: CGFloat = 44
    @State private var loaded: UIImage?

    /// Soft tones for characters without a picture; each name keeps its own.
    private static let tones: [Color] = [
        Color(red: 0.91, green: 0.63, blue: 0.68), Color(red: 0.66, green: 0.71, blue: 0.77),
        Color(red: 0.85, green: 0.75, blue: 0.56), Color(red: 0.66, green: 0.78, blue: 0.71),
        Color(red: 0.74, green: 0.69, blue: 0.84),
    ]

    var body: some View {
        Group {
            if let img = store.cachedAvatar(characterID) ?? loaded {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    AvatarView.tones[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % AvatarView.tones.count]
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.4, weight: .heavy).width(.expanded))
                        .foregroundStyle(Theme.ground)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: store.avatarVersion) { loaded = await store.loadAvatar(characterID) }
    }
}

/// Renders roleplay text: *actions* in italics and dimmed, everything else normal.
enum RPText {
    static func attributed(_ text: String, actionColor: Color, font: AppFont = .system) -> AttributedString {
        var result = AttributedString()
        var buffer = ""
        var inAction = false

        func flush() {
            guard !buffer.isEmpty else { return }
            var part = AttributedString(buffer)
            part.font = font.font(.body)
            if inAction {
                part.font = font.italic(.body)
                part.foregroundColor = actionColor
            }
            result += part
            buffer = ""
        }

        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                // Treat "**" like "*" so bold markdown doesn't leave stray stars.
                flush()
                inAction.toggle()
                if i + 1 < chars.count, chars[i + 1] == "*" { i += 1 }
            } else {
                buffer.append(c)
            }
            i += 1
        }
        flush()
        return result
    }
}

/// A text box with its name above, so it's still clear what it is once it's filled in.
struct FieldRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
            content().accessibilityLabel(title)
        }
        .cardRowPadding()
    }
}

struct MultilineField: View {
    let title: String
    @Binding var text: String
    var minLines = 2
    var prompt: String = ""

    var body: some View {
        FieldRow(title: title) {
            TextField(prompt, text: $text, axis: .vertical).lineLimit(minLines...14)
        }
    }
}

extension Int64 {
    var gbString: String { String(format: "%.1f GB", Double(self) / 1_073_741_824) }
}

/// A file to hand to the iOS share sheet.
struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL

    /// Writes data to a temporary file with a friendly name, ready to share.
    static func file(named name: String, data: Data) -> ShareItem? {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe)
        do { try data.write(to: url, options: .atomic) } catch { return nil }
        return ShareItem(url: url)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension GenerationSettings {
    var chatDynamicType: DynamicTypeSize {
        switch chatTextSize {
        case 0: return .medium
        case 2: return .xLarge
        case 3: return .xxxLarge
        default: return .large
        }
    }
}

// MARK: - Pages: tab pages, their sub-pages and sheets

/// Scrolling page with room for the floating tab bar. Sections are built as they scroll in, so pages open fast.
struct CardPage<Content: View>: View {
    /// Big title, for tab pages (they have no navigation bar).
    var title: String? = nil
    /// Off in sheets, which cover the tab bar.
    var barRoom = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                if let title { PageTitle(title: title) }
                content()
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if barRoom { Color.clear.frame(height: PillTabBar.room).allowsHitTesting(false) }
        }
        .pageBackground()
        .statusBarCover()
    }
}

struct PageTitle: View {
    @Environment(\.appFont) private var font
    let title: String
    var body: some View {
        Text(title).font(font.display(.largeTitle)).lineLimit(1).minimumScaleFactor(0.6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The one big number on a page.
struct Metric: View {
    @Environment(\.appFont) private var font
    let value: String
    let unit: String
    var size: CGFloat = 64

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(font.number(size)).monospacedDigit().contentTransition(.numericText())
            Text(unit).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A titled section; put rows inside and `CardDivider()` between them.
struct CardGroup<Content: View>: View {
    @Environment(\.appFont) private var font
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(font.display(.title3)).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct CardDivider: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

extension View {
    /// Padding for one row inside a CardGroup.
    func cardRowPadding() -> some View {
        padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
    }
}

/// Button filling a whole row, so tapping anywhere on it works, not just the words.
struct CardRowButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(Theme.scarlet)
            .cardRowPadding()
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
    }
}

/// Round-ended button: scarlet for the page's main action, grey for the rest.
struct PillButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var main = true
    var wide = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 18)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: 46)
            .foregroundStyle(main ? Theme.ground : Color.primary)
            .background(main ? Theme.scarlet : Theme.raised, in: Capsule())
            .contentShape(Capsule())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

/// 44 pt round icon.
struct RoundIcon: View {
    let icon: String
    var main = false
    var size: CGFloat = 44
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(main ? Theme.ground : Color.primary)
            .frame(width: size, height: size)
            .background(main ? Theme.scarlet : Theme.raised, in: Circle())
            .contentShape(Circle())
    }
}

/// Filled circle when chosen, empty ring when not.
struct CheckMark: View {
    let on: Bool
    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(on ? Theme.ground : Color.secondary, Theme.scarlet)
            .accessibilityHidden(true)
    }
}

/// Text box that hands its text over when you pause, leave it or close the page.
/// Saving every letter straight into the settings redrew the whole app while typing.
struct DraftField: View {
    let prompt: String
    @Binding var text: String
    var lines: ClosedRange<Int> = 1...1
    @State private var draft: String
    @State private var saved: String
    @FocusState private var focused: Bool

    init(_ prompt: String, text: Binding<String>, lines: ClosedRange<Int> = 1...1) {
        self.prompt = prompt
        _text = text
        self.lines = lines
        _draft = State(initialValue: text.wrappedValue)
        _saved = State(initialValue: text.wrappedValue)
    }

    var body: some View {
        TextField(prompt, text: $draft, axis: lines.upperBound > 1 ? .vertical : .horizontal)
            .lineLimit(lines)
            .focused($focused)
            .task(id: draft) {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if !Task.isCancelled { save() }
            }
            .onChange(of: focused) { _, on in if !on { save() } }
            .onDisappear(perform: save)
            .onChange(of: text) { _, new in
                if new != saved { draft = new; saved = new } // changed from outside (pasted, reset, found)
            }
    }

    private func save() {
        guard draft != saved else { return }
        saved = draft
        text = draft
    }
}

/// Row that opens a sub-page.
struct NavRow<Destination: View>: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var icon: String? = nil
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        NavigationLink { destination() } label: {
            HStack(spacing: 12) {
                if let icon { Image(systemName: icon).foregroundStyle(Theme.scarlet).frame(width: 22) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .cardRowPadding()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Title on the left, menu picker on the right.
struct PickerRow<T: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: T
    @ViewBuilder var options: () -> Options

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: $selection, content: options).labelsHidden().pickerStyle(.menu).tint(Color.primary)
                .padding(.trailing, -12) // the menu's own padding, so its arrow lines up with the page edge
        }
        .frame(maxWidth: .infinity, minHeight: 52)
    }
}

/// Labelled slider with its value shown.
struct SliderRow: View {
    @Environment(\.appFont) private var font
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value)).font(font.display(.body)).monospacedDigit()
            }
            // Rounded here rather than with `step:`, which draws a row of tick dots under the slider.
            Slider(value: Binding(get: { value }, set: { new in
                let v = (new / step).rounded() * step
                if v != value { value = v }
            }), in: range) { Text(title) }
        }
        .cardRowPadding()
    }
}

/// Title, value and − / + buttons.
struct StepperRow: View {
    @Environment(\.appFont) private var font
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    /// Shown instead of 0.
    var zero = "0"

    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            HStack {
                Text(title)
                Spacer()
                Text(value == 0 ? zero : "\(value)").font(font.display(.body)).monospacedDigit()
            }
            .padding(.trailing, 6)
        }
        .cardRowPadding()
    }
}

/// Title and a value, read-only.
struct ValueRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .cardRowPadding()
    }
}
