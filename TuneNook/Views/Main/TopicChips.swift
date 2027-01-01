import SwiftData
import SwiftUI

/// All, then every topic, then a button for a new one. Picking filters the task list;
/// right-clicking a topic edits, merges or deletes it.
struct TopicChips: View {
    @Binding var filter: TopicFilter
    let topics: [Topic]

    @Environment(\.modelContext) private var context
    @Environment(TimerEngine.self) private var engine

    @State private var editing: TopicDraft?
    @State private var pendingDelete: Topic?
    @State private var merging: Topic?
    @State private var mergeError: String?

    var body: some View {
        FlowLayout {
            ChipButton(selected: filter == .all) { filter = .all } label: { Text("All") }
            ForEach(topics) { topic in
                ChipButton(selected: filter == .topic(topic)) { filter = .topic(topic) } label: {
                    TopicDot(topic: topic)
                    Text(topic.name)
                    let open = topic.openTasks.count
                    if open > 0 {
                        Text("\(open)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .contextMenu {
                    Button("Edit…") { editing = TopicDraft(topic: topic) }
                    if topics.count > 1 {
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
            TopicEditor(draft: draft) { saved in
                if draft.topic == nil { filter = .topic(saved) }
            }
        }
        .sheet(item: $merging) { source in
            MergeTopicSheet(source: source) { target in merge(source, into: target) }
        }
        .onChange(of: topics) { _, live in
            // Deleted elsewhere, by an agent or sync: close whatever still points at it.
            func gone(_ topic: Topic?) -> Bool {
                topic.map { topic in !live.contains { $0.persistentModelID == topic.persistentModelID } } ?? false
            }
            if gone(editing?.topic) { editing = nil }
            if gone(merging) { merging = nil }
            if gone(pendingDelete) { pendingDelete = nil }
        }
        .alert("Couldn't merge the topics", isPresented: Binding(
            get: { mergeError != nil }, set: { if !$0 { mergeError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(mergeError ?? "")
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.name ?? "")” and all its tasks?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let topic = pendingDelete { delete(topic) }
            }
        } message: {
            Text("Past session history is kept.")
        }
    }

    /// Closes the sheet and moves the filter off the source first, so nothing
    /// on screen reads the source once the merge has deleted it.
    private func merge(_ source: Topic, into target: Topic) {
        merging = nil
        let wasSelected = filter == .topic(source)
        if wasSelected { filter = .topic(target) }
        do {
            try TopicMerger.merge(source, into: target, context: context, defaults: .standard)
        } catch {
            if wasSelected { filter = .topic(source) }
            mergeError = error.localizedDescription
        }
    }

    private func delete(_ topic: Topic) {
        if topic.tasks.contains(where: { $0.syncID == engine.currentTaskID }) {
            engine.abandon()
            engine.setCurrentTask(nil)
        }
        if filter == .topic(topic) { filter = .all }
        context.delete(topic)
        try? context.save()
        pendingDelete = nil
    }
}

struct TopicDot: View {
    let topic: Topic?

    var body: some View {
        Circle()
            .fill(topic.map { Color(hex: $0.colorHex) } ?? Color.secondary)
            .frame(width: 9, height: 9)
    }
}
