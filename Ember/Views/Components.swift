import SwiftUI
import UIKit

struct AvatarView: View {
    @EnvironmentObject var store: DataStore
    let characterID: UUID
    let name: String
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let img = store.avatarImage(characterID) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Theme.scarlet, Theme.violet], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.45, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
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

struct MultilineField: View {
    let title: String
    @Binding var text: String
    var minLines = 2
    var prompt: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(prompt, text: $text, axis: .vertical)
                .lineLimit(minLines...14)
        }
        .cardRowPadding()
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

// MARK: - Card pages (design A): Settings, Models and their sub-pages

/// Scrolling page of round cards over the stars, with room for the floating tab bar.
struct CardPage<Content: View>: View {
    /// Off in sheets, which cover the tab bar.
    var barRoom = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22, content: content)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if barRoom { Color.clear.frame(height: PillTabBar.room).allowsHitTesting(false) }
        }
        .spaceBackground()
    }
}

/// A titled round card; put rows inside and `CardDivider()` between them.
struct CardGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title.uppercased()).font(.caption.weight(.bold)).tracking(0.8)
                    .foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.5))
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }
        }
    }
}

struct CardDivider: View {
    var body: some View { Rectangle().fill(Theme.cardBorder).frame(height: 0.5).padding(.leading, 18) }
}

extension View {
    /// Padding for one row inside a CardGroup.
    func cardRowPadding() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
    }
}

/// Button filling a whole CardGroup row, so tapping anywhere on the row works, not just the words.
struct CardRowButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red : Theme.scarlet)
            .cardRowPadding()
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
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
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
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
            Picker(title, selection: $selection, content: options).labelsHidden().pickerStyle(.menu)
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: 50)
    }
}

/// Labelled slider with its value shown.
struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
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
