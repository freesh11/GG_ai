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
    static func attributed(_ text: String, actionColor: Color) -> AttributedString {
        var result = AttributedString()
        var buffer = ""
        var inAction = false

        func flush() {
            guard !buffer.isEmpty else { return }
            var part = AttributedString(buffer)
            if inAction {
                part.font = .body.italic()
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
    }
}

extension Int64 {
    var gbString: String { String(format: "%.1f GB", Double(self) / 1_073_741_824) }
}
