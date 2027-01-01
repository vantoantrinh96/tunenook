import SwiftUI

/// Picks the topic that a topic is folded into. The merge itself is left to `onChoose`. The sheet goes
/// on telling of the source as it was when it opened.
struct MergeTopicSheet: View {
    let source: TopicItem
    var onChoose: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(TaskStore.self) private var tasks

    @State private var sourceName: String
    @State private var taskCount: Int
    @State private var chosen: UUID?

    init(source: TopicItem, onChoose: @escaping (UUID) -> Void) {
        self.source = source
        self.onChoose = onChoose
        _sourceName = State(initialValue: source.name)
        _taskCount = State(initialValue: source.openTasks + source.doneTasks)
    }

    private var others: [TopicItem] { tasks.topics.filter { $0.id != source.id } }

    static func summary(taskCount: Int, sourceName: String) -> String {
        let tasks = taskCount == 1 ? "1 task" : "\(taskCount) tasks"
        return "Moves \(tasks) and their history into the topic you pick, then deletes “\(sourceName)”."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Merge “\(sourceName)” into…")
                .font(.headline)
            List(others, selection: $chosen) { topic in
                HStack {
                    Circle()
                        .fill(Color(hex: topic.colorHex))
                        .frame(width: 10, height: 10)
                    Text(topic.name)
                        .lineLimit(1)
                }
            }
            .frame(height: 200)
            Text(Self.summary(taskCount: taskCount, sourceName: sourceName))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Merge") {
                    guard let target = chosen else { return }
                    dismiss()
                    onChoose(target)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
