import SwiftUI
import UIKit

/// Fonts you can pick in Settings. Bundled ones are open-source (licenses in Fonts/Licenses).
enum AppFont: String, CaseIterable, Identifiable, Codable {
    case system, rounded, serif, mono
    case adwaita, nunito, quicksand, lexend, fredoka, outfit
    case avenir, futura, georgia, chalkboard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System (SF Pro)"
        case .rounded: return "SF Rounded"
        case .serif: return "New York (serif)"
        case .mono: return "SF Mono"
        case .adwaita: return "Adwaita Sans"
        case .nunito: return "Nunito"
        case .quicksand: return "Quicksand"
        case .lexend: return "Lexend"
        case .fredoka: return "Fredoka"
        case .outfit: return "Outfit"
        case .avenir: return "Avenir Next"
        case .futura: return "Futura"
        case .georgia: return "Georgia"
        case .chalkboard: return "Chalkboard"
        }
    }

    /// PostScript names: regular, bold, italic (nil = slant the regular one).
    private var faces: (regular: String, bold: String, italic: String?)? {
        switch self {
        case .system, .rounded, .serif, .mono: return nil
        case .adwaita: return ("AdwaitaSans-Regular", "AdwaitaSans-Bold", "AdwaitaSans-Italic")
        case .nunito: return ("Nunito-Regular", "Nunito-Bold", "Nunito-Italic")
        case .quicksand: return ("Quicksand-Regular", "Quicksand-Bold", nil)
        case .lexend: return ("Lexend-Regular", "Lexend-Bold", nil)
        case .fredoka: return ("Fredoka-Regular", "Fredoka-Bold", nil)
        case .outfit: return ("Outfit-Regular", "Outfit-Bold", nil)
        case .avenir: return ("AvenirNext-Regular", "AvenirNext-DemiBold", "AvenirNext-Italic")
        case .futura: return ("Futura-Medium", "Futura-Bold", "Futura-MediumItalic")
        case .georgia: return ("Georgia", "Georgia-Bold", "Georgia-Italic")
        case .chalkboard: return ("ChalkboardSE-Regular", "ChalkboardSE-Bold", nil)
        }
    }

    private var design: Font.Design {
        switch self {
        case .rounded: return .rounded
        case .serif: return .serif
        case .mono: return .monospaced
        default: return .default
        }
    }

    /// Default point size for each text style (scales with the text size setting).
    static func baseSize(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: return 34
        case .title: return 28
        case .title2: return 22
        case .title3: return 20
        case .headline, .body: return 17
        case .callout: return 16
        case .subheadline: return 15
        case .footnote: return 13
        case .caption: return 12
        case .caption2: return 11
        default: return 17
        }
    }

    func font(_ style: Font.TextStyle = .body, bold: Bool = false) -> Font {
        guard let f = faces else {
            let base = Font.system(style, design: design)
            return bold || style == .headline ? base.weight(.semibold) : base
        }
        let name = bold || style == .headline ? f.bold : f.regular
        return .custom(name, size: AppFont.baseSize(style), relativeTo: style)
    }

    func italic(_ style: Font.TextStyle = .body) -> Font {
        guard let f = faces else { return Font.system(style, design: design).italic() }
        if let it = f.italic { return .custom(it, size: AppFont.baseSize(style), relativeTo: style) }
        return Font.custom(f.regular, size: AppFont.baseSize(style), relativeTo: style).italic()
    }

    /// Headings: wide and heavy in the system font, bold in the others.
    func display(_ style: Font.TextStyle) -> Font {
        if let f = faces { return .custom(f.bold, size: AppFont.baseSize(style), relativeTo: style) }
        let base = Font.system(style, design: design, weight: .heavy)
        return self == .system ? base.width(.expanded) : base
    }

    /// Big numbers, at a fixed size.
    func number(_ size: CGFloat) -> Font {
        if let f = faces { return .custom(f.bold, fixedSize: size) }
        let base = Font.system(size: size, weight: .heavy, design: design)
        return self == .system ? base.width(.expanded) : base
    }

    /// UIKit version, used for navigation bar titles.
    func uiFont(size: CGFloat, bold: Bool) -> UIFont {
        if let f = faces, let font = UIFont(name: bold ? f.bold : f.regular, size: size) { return font }
        let weight: UIFont.Weight = bold ? .bold : .regular
        if self == .system, bold { return .systemFont(ofSize: size, weight: .heavy, width: .expanded) }
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let uiDesign: UIFontDescriptor.SystemDesign
        switch self {
        case .rounded: uiDesign = .rounded
        case .serif: uiDesign = .serif
        case .mono: uiDesign = .monospaced
        default: return base
        }
        if let d = base.fontDescriptor.withDesign(uiDesign) { return UIFont(descriptor: d, size: size) }
        return base
    }

    /// Makes navigation bar titles use this font (applies to screens opened after the change).
    func applyToNavigationBars() {
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: uiFont(size: 17, bold: true)]
        UINavigationBar.appearance().titleTextAttributes = titleAttrs
    }
}

extension EnvironmentValues {
    /// The font picked in Settings, set once by RootView.
    @Entry var appFont: AppFont = .system
}

/// Settings screen to choose the font, with a live sample in each one.
struct FontPickerView: View {
    @Environment(DataStore.self) private var store

    var body: some View {
        CardPage {
            CardGroup {
                ForEach(Array(AppFont.allCases.enumerated()), id: \.element) { index, f in
                    if index > 0 { CardDivider() }
                    Button {
                        store.settings.appFont = f
                        f.applyToNavigationBars()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(f.title).font(f.font(.headline))
                                (Text("hehe~ ").font(f.font(.subheadline))
                                 + Text("smiles softly").font(f.italic(.subheadline))
                                 + Text(" hey you, missed me?").font(f.font(.subheadline)))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            CheckMark(on: store.settings.appFont == f)
                        }
                        .foregroundStyle(.primary)
                        .cardRowPadding()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(store.settings.appFont == f ? .isSelected : [])
                }
            }
        }
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
    }
}
