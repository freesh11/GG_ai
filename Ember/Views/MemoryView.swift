import SwiftUI

/// What the character remembers about this chat, to read, edit and pin.
struct MemoryView: View {
    @Environment(\.dismiss) private var dismiss
    let chat: Chat
    private let before: Draft
    @State private var draft: Draft

    private struct Person: Identifiable, Equatable {
        let id = UUID()
        var text: String
    }

    private struct Draft: Equatable {
        var moments: [ChatMemory.Moment]
        var people: [Person]
        var summary: String
        var user: String, relationship: String, plot: String
    }

    init(chat: Chat) {
        self.chat = chat
        let m = MemoryKeeper.shared.memory(for: chat)
        let d = Draft(moments: m.moments ?? [], people: (m.people ?? []).map { Person(text: $0) }, summary: m.summary,
                      user: m.facts.user.joined(separator: "\n"), relationship: m.facts.relationship.joined(separator: "\n"),
                      plot: m.facts.plot.joined(separator: "\n"))
        before = d
        _draft = State(initialValue: d)
    }

    var body: some View {
        NavigationStack {
            CardPage(barRoom: false) {
                CardGroup(title: "Key moments", footer: "The character reads every pinned one and the 8 newest others. They carry over to a new chat.") {
                    ForEach($draft.moments) { $moment in
                        HStack(alignment: .top, spacing: 0) {
                            iconButton(moment.pinned ? "pin.fill" : "pin", moment.pinned ? "Unpin" : "Pin") { moment.pinned.toggle() }
                            TextField("What happened", text: $moment.text, axis: .vertical).padding(.vertical, 12)
                            iconButton("trash", "Delete") { draft.moments.removeAll { $0.id == moment.id } }
                        }
                        CardDivider()
                    }
                    Button("Add a moment") { draft.moments.append(.init(text: "", pinned: true)) }.buttonStyle(CardRowButton())
                }
                CardGroup(title: "Side characters", footer: "Who they are, how they feel and what they did or didn't hear.") {
                    ForEach($draft.people) { $person in
                        HStack(alignment: .top, spacing: 0) {
                            TextField("Name (who): …", text: $person.text, axis: .vertical).padding(.vertical, 12)
                            iconButton("trash", "Delete") { draft.people.removeAll { $0.id == person.id } }
                        }
                        CardDivider()
                    }
                    Button("Add a person") { draft.people.append(Person(text: "")) }.buttonStyle(CardRowButton())
                }
                field("Story so far", "Written every 15 messages", $draft.summary)
                field("About you", "One fact per line", $draft.user)
                field("The two of you", "One fact per line", $draft.relationship)
                field("Open plans", "One per line", $draft.plot)
            }
            .navigationTitle("Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(); dismiss() } }
            }
        }
    }

    private func iconButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private func field(_ title: String, _ hint: String, _ text: Binding<String>) -> some View {
        CardGroup(title: title) {
            TextField(hint, text: text, axis: .vertical).lineLimit(2...12).cardRowPadding()
        }
    }

    /// Writes only what you changed, so anything remembered while this was open stays.
    private func save() {
        guard draft != before else { return }
        func lines(_ s: String) -> [String] {
            s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        MemoryKeeper.shared.edit(chat) { m in
            if draft.moments != before.moments { m.moments = draft.moments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty } }
            if draft.people != before.people { m.people = draft.people.map(\.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
            if draft.summary != before.summary { m.summary = draft.summary }
            if draft.user != before.user { m.facts.user = lines(draft.user) }
            if draft.relationship != before.relationship { m.facts.relationship = lines(draft.relationship) }
            if draft.plot != before.plot { m.facts.plot = lines(draft.plot) }
        }
    }
}
