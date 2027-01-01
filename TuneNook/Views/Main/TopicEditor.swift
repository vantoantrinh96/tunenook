import SwiftUI

/// Editable copy of a topic, so Cancel leaves the stored topic untouched.
struct TopicDraft: Identifiable {
    let id = UUID()
    var topic: TopicItem?
    var name: String
    var colorHex: String

    init(topic: TopicItem? = nil) {
        self.topic = topic
        self.name = topic?.name ?? ""
        self.colorHex = topic?.colorHex ?? TopicPalette.colors.randomElement() ?? TopicPalette.colors[0]
    }
}

struct TopicEditor: View {
    @State var draft: TopicDraft
    /// Shown by the chips, which outlive this sheet.
    @Binding var chipsFailure: CommandFailure?
    /// Called for a new topic only.
    var onCreate: (TopicItem) -> Void

    @Environment(TaskStore.self) private var tasks
    @Environment(\.dismiss) private var dismiss
    @State private var failure: CommandFailure?

    var body: some View {
        Form {
            TextField("Name", text: $draft.name, prompt: Text("e.g. Reading, Side project"))

            LabeledContent("Color") {
                HStack(spacing: 8) {
                    ForEach(TopicPalette.colors, id: \.self) { hex in
                        Button {
                            draft.colorHex = hex
                        } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 18, height: 18)
                                .overlay {
                                    if draft.colorHex == hex {
                                        Circle().strokeBorder(.primary, lineWidth: 2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(draft.topic == nil ? "Create" : "Save", action: save)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .failureAlert($failure)
    }

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        let failures = SheetFailures(
            sheet: $failure, parent: $chipsFailure,
            goneMessage: "This topic no longer exists. It was deleted elsewhere.")
        let closes = failures.attempt("Couldn't save the topic") {
            if let topic = draft.topic {
                try tasks.updateTopic(topic.id, name: trimmedName, colorHex: draft.colorHex)
            } else {
                onCreate(try tasks.addTopic(name: trimmedName, colorHex: draft.colorHex))
            }
        }
        if closes { dismiss() }
    }
}
