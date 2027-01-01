import SwiftUI

/// All, then every topic, then a button for a new one. Picking filters the task list;
/// right-clicking a topic edits, merges or deletes it.
struct TopicChips: View {
    @Environment(TaskStore.self) private var tasks
    @Environment(TimerEngine.self) private var engine

    @State private var editing: TopicDraft?
    @State private var pendingDelete: TopicItem?
    @State private var merging: TopicItem?
    @State private var failure: CommandFailure?

    var body: some View {
        FlowLayout {
            ChipButton(selected: tasks.filter == .all) { tasks.filter = .all } label: { Text("All") }
            ForEach(tasks.topics) { topic in
                ChipButton(selected: tasks.filter == .topic(topic.id)) { tasks.filter = .topic(topic.id) } label: {
                    TopicDot(topic: topic)
                    Text(topic.name)
                    if topic.openTasks > 0 {
                        Text("\(topic.openTasks)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .contextMenu {
                    Button("Edit…") { editing = TopicDraft(topic: topic) }
                    if tasks.topics.count > 1 {
                        Button("Merge into…") { merging = topic }
                    }
                    Button("Delete…", role: .destructive) { pendingDelete = topic }
                }
                .help("Right-click to edit, merge or delete")
            }
            Button { editing = TopicDraft() } label: {
                Image(systemName: "plus")
                    .frame(width: 28, height: 28)
                    .overlay(Circle().strokeBorder(.separator, style: StrokeStyle(dash: [3])))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("New topic")
            .accessibilityLabel("New topic")
        }
        .sheet(item: $editing) { draft in
            TopicEditor(draft: draft, chipsFailure: $failure) { tasks.filter = .topic($0.id) }
        }
        .sheet(item: $merging) { source in
            MergeTopicSheet(source: source) { target in
                merging = nil
                $failure.attempt("Couldn't merge the topics") { try tasks.mergeTopic(source.id, into: target) }
            }
        }
        .onChange(of: tasks.topics) { _, live in
            // Deleted elsewhere, by an agent or sync: close whatever still points at it.
            func current(_ topic: TopicItem?) -> TopicItem? { topic.flatMap { old in live.first { $0.id == old.id } } }
            if let topic = editing?.topic, current(topic) == nil { editing = nil }
            merging = current(merging)
            pendingDelete = current(pendingDelete)
        }
        .failureAlert($failure)
        .confirmationDialog(
            "Delete “\(pendingDelete?.name ?? "")” and all its tasks?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                guard let topic = pendingDelete else { return }
                $failure.attempt("Couldn't delete the topic") {
                    try tasks.deleteTopic(topic.id, stopping: engine)
                }
            }
        } message: {
            Text("Past session history is kept.")
        }
    }
}

struct TopicDot: View {
    let topic: TopicItem?
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(topic.map { Color(hex: $0.colorHex) } ?? Color.secondary)
            .frame(width: size, height: size)
    }
}
