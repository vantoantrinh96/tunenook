import Combine
import SwiftData
import SwiftUI

/// Topics, the tasks they hold by day, and Progress.
struct TasksView: View {
    @Bindable var navigation: WindowNavigation

    @Environment(\.modelContext) private var context
    @Environment(TimerEngine.self) private var engine
    @Query(sort: \Topic.createdAt) private var topics: [Topic]
    @Query(sort: \TodoTask.createdAt) private var allTasks: [TodoTask]
    @State private var editing: TodoTask?
    @State private var showDone = false
    /// Start of the current day; moves at midnight so tasks regroup without a relaunch.
    @State private var today = Calendar.current.startOfDay(for: .now)

    private static let progressID = "progress"

    /// Never a deleted topic, even before `navigation` has caught up.
    private var filter: TopicFilter { navigation.filter.keeping(topics) }

    private var tasks: [TodoTask] {
        switch filter {
        case .all: allTasks
        case .topic(let topic): allTasks.filter { $0.topic == topic }
        }
    }

    var body: some View {
        let groups = TaskGroups(tasks, now: today)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                TopicChips(filter: $navigation.filter, topics: topics)
                NewTaskBar(filter: filter, topics: topics, today: today)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !groups.overdue.isEmpty {
                            header("Overdue (\(groups.overdue.count))")
                            rows(groups.overdue)
                        }
                        header("Today (\(groups.today.count))")
                        rows(groups.today, includeEmpty: true)
                        if groups.today.isEmpty, filter != .all || topics.isEmpty {
                            placeholder(topics.isEmpty ? "Nothing for today." : "Nothing for today. Add a task above.")
                        }
                        header("Tomorrow (\(groups.tomorrow.count))")
                        rows(groups.tomorrow)
                        if groups.tomorrow.isEmpty { placeholder("Nothing planned for tomorrow.") }
                        if !groups.done.isEmpty { done(groups.done) }
                        ProgressSection(isOpen: $navigation.progressOpen)
                            .padding(.top, 20)
                            .id(Self.progressID)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .task {
                    guard navigation.scrollsToProgress else { return }
                    navigation.scrollsToProgress = false
                    // After the first layout, or there is nothing to scroll yet.
                    try? await Task.sleep(for: .milliseconds(50))
                    scroller.scrollTo(Self.progressID, anchor: .top)
                }
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
                .receive(on: RunLoop.main)
        ) { _ in
            // A new day or a new time zone: regroup the tasks.
            NSTimeZone.resetSystemTimeZone()
            today = Calendar.current.startOfDay(for: .now)
        }
        .onAppear { today = Calendar.current.startOfDay(for: .now) }
        .navigationTitle("Tasks")
        .navigationSubtitle(subtitle)
        .sheet(item: $editing) { task in
            TaskEditor(task: task)
        }
        .onChange(of: allTasks.map(\.persistentModelID)) { _, live in
            // The task was deleted elsewhere, by an agent say: close its editor.
            if let task = editing, !live.contains(task.persistentModelID) { editing = nil }
        }
        .onChange(of: topics) { navigation.filter = navigation.filter.keeping(topics) }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.tertiary)
            .padding(.vertical, 6)
    }

    /// Under All the tasks sit below their topic's name; under one topic they are a plain list.
    /// A stack of its own per day: the outer lazy stack drops views whose IDs repeat, and a topic
    /// can appear under several days.
    private func rows(_ tasks: [TodoTask], includeEmpty: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if filter == .all {
                ForEach(TopicTaskGroup.groups(tasks, topics: topics, includeEmpty: includeEmpty)) { group in
                    HStack(spacing: 6) {
                        TopicDot(topic: group.topic)
                        Text(group.topic?.name ?? "No topic")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    Divider()
                    if group.tasks.isEmpty { placeholder("Nothing for today.") }
                    ForEach(group.tasks) { dividedRow($0) }
                }
            } else {
                ForEach(tasks) { dividedRow($0) }
            }
        }
    }

    @ViewBuilder
    private func done(_ tasks: [TodoTask]) -> some View {
        Button {
            withAnimation { showDone.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(showDone ? 90 : 0))
                Text("Done")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showDone ? "Expanded" : "Collapsed")
        .padding(.top, 18)
        .padding(.bottom, 6)
        if showDone {
            ForEach(tasks) { dividedRow($0, showsTopic: filter == .all) }
        }
    }

    private func dividedRow(_ task: TodoTask, showsTopic: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if showsTopic {
                    TopicDot(topic: task.topic)
                        .help(task.topic?.name ?? "No topic")
                        .accessibilityElement()
                        .accessibilityLabel(task.topic?.name ?? "No topic")
                }
                row(task)
            }
            Divider()
        }
    }

    private func row(_ task: TodoTask) -> some View {
        TaskRow(task: task, today: today)
            .contextMenu {
                Button("Edit…") { editing = task }
                if !task.isDone {
                    ForEach(DeadlinePreset.allCases) { preset in
                        if DeadlinePreset.matching(task.deadline, now: today) != preset {
                            Button("Move to \(preset.title)") {
                                task.deadline = preset.date(from: .now)
                                try? context.save()
                            }
                        }
                    }
                }
                Button("Delete", role: .destructive) { delete(task) }
            }
    }

    private var subtitle: String {
        let open = tasks.filter { !$0.isDone }
        let remaining = open.reduce(0) { $0 + max(0, $1.estimatedSessions - $1.actualSessions) }
        return "\(open.count) open · \(remaining) ♪ left"
    }

    private func delete(_ task: TodoTask) {
        if engine.currentTaskID == task.syncID {
            engine.abandon()
            engine.setCurrentTask(nil)
        }
        context.delete(task)
        try? context.save()
    }
}

private struct NewTaskBar: View {
    let filter: TopicFilter
    let topics: [Topic]
    /// Start of the current day, from the list; a new day resets the pick to Today.
    let today: Date

    @Environment(\.modelContext) private var context
    @State private var title = ""
    @State private var estimate = 1
    @State private var day: DeadlinePreset = .today
    @FocusState private var focused: Bool
    @AppStorage(NewTaskTopic.lastKey) private var lastTopicID = ""

    /// The filtered topic, or under All the one picked in the menu.
    private var topic: Topic? {
        if case .topic(let topic) = filter { return topic }
        return NewTaskTopic.pick(from: topics, lastID: lastTopicID)
    }

    var body: some View {
        if let topic {
            bar(topic)
        } else {
            Text("Create a topic with + to start adding tasks.")
                .foregroundStyle(.secondary)
        }
    }

    private func bar(_ topic: Topic) -> some View {
        HStack(spacing: 10) {
            TextField("Add a task…", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(add)
            if filter == .all {
                Picker("Topic", selection: Binding(
                    get: { topic.syncID.uuidString }, set: { lastTopicID = $0 }
                )) {
                    ForEach(topics) { Text($0.name).tag($0.syncID.uuidString) }
                }
                .labelsHidden()
                .frame(width: 130)
                .help("Topic")
            }
            DeadlinePicker(day: $day)
                .help("Deadline")
            Stepper(value: $estimate, in: 1...12) {
                Text("♪ \(estimate)")
                    .monospacedDigit()
            }
            .fixedSize()
            .help("Estimated sessions")
            Button("Add", action: add)
                .disabled(trimmed.isEmpty)
        }
        .onChange(of: today) { day = .today }
    }

    private var trimmed: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func add() {
        guard !trimmed.isEmpty, let topic else { return }
        lastTopicID = topic.syncID.uuidString
        let task = TodoTask(title: trimmed, estimatedSessions: estimate, topic: topic, deadline: day.date(from: .now))
        context.insert(task)
        try? context.save()
        title = ""
        estimate = 1
        focused = true
    }
}

/// Today | Tomorrow: the only deadlines a task can have.
private struct DeadlinePicker: View {
    @Binding var day: DeadlinePreset

    var body: some View {
        Picker("Deadline", selection: $day) {
            ForEach(DeadlinePreset.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

private struct TaskRow: View {
    let task: TodoTask
    let today: Date

    @Environment(TimerEngine.self) private var engine
    @State private var pendingSwitch: TaskSwitch?

    private var isLocked: Bool { task.isLocked(now: today) }

    private var isCurrent: Bool {
        engine.currentTaskID == task.syncID && engine.isActive && engine.phase == .focus
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                // Re-checked here in case the day changed without the list redrawing (e.g. after sleep).
                guard !task.isLocked() else { return }
                withAnimation { task.setDone(!task.isDone) }
            } label: {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.isDone ? Color.green : Color.secondary)
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .disabled(isLocked)
            .help(isLocked ? "Done tasks from a past day can't be reopened" : "")

            VStack(alignment: .leading, spacing: 1) {
                Text(task.title)
                    .strikethrough(task.isDone)
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                // Today and Tomorrow are already the section titles; only show odd deadlines.
                if !task.isDone, DeadlinePreset.matching(task.deadline, now: today) == nil {
                    DueLabel(deadline: task.deadline)
                }
            }

            if isCurrent {
                Label(engine.remaining.clockString, systemImage: "timer")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(SessionKind.focus.tint)
            }

            Spacer()

            SessionBadge(actual: task.actualSessions, estimated: task.estimatedSessions)

            if !task.isDone {
                Button {
                    pendingSwitch = engine.requestSwitch(to: task.timerTask, startNow: true)
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderless)
                .disabled(isCurrent)
                .help(engine.isTaskLocked ? "Switch to this task (resets the timer)" : "Start a focus session on this task")
            }
        }
        .padding(.vertical, 6)
        // The gap between the title and the badge opens the context menu too.
        .contentShape(Rectangle())
        .taskSwitchConfirmation($pendingSwitch, engine: engine)
    }
}

private struct TaskEditor: View {
    @Bindable var task: TodoTask
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var estimate = 1
    /// Nil while the task's deadline is neither today nor tomorrow (overdue, none, legacy):
    /// saving then keeps it unless a day is picked.
    @State private var day: DeadlinePreset?

    var body: some View {
        Form {
            TextField("Title", text: $title)
            Stepper(value: $estimate, in: 1...12) {
                LabeledContent("Estimate", value: "♪ \(estimate)")
            }
            LabeledContent("Done so far", value: "♪ \(task.actualSessions)")
            LabeledContent("Deadline") {
                VStack(alignment: .trailing, spacing: 4) {
                    Picker("Deadline", selection: $day) {
                        ForEach(DeadlinePreset.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    if day == nil, !task.isLocked() {
                        Text("Pick a day to move it")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(task.isLocked())
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .onAppear {
            title = task.title
            estimate = task.estimatedSessions
            day = DeadlinePreset.matching(task.deadline)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    task.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    task.estimatedSessions = estimate
                    if !task.isLocked(), let deadline = DeadlinePreset.deadlineAfterEdit(original: task.deadline, picked: day) {
                        task.deadline = deadline
                    }
                    dismiss()
                }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

/// "Due today", "Due tomorrow", "Due Nov 28"; red once the day has passed or when there is none.
private struct DueLabel: View {
    let deadline: Date?

    var body: some View {
        let calendar = Calendar.current
        if let deadline {
            label(deadline, calendar)
        } else {
            Label("No deadline", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Color.red)
        }
    }

    private func label(_ deadline: Date, _ calendar: Calendar) -> some View {
        let overdue = calendar.startOfDay(for: deadline) < calendar.startOfDay(for: .now)
        return Label(text(deadline, calendar), systemImage: overdue ? "exclamationmark.triangle.fill" : "calendar")
            .font(.caption)
            .foregroundStyle(overdue ? Color.red : Color.secondary)
    }

    private func text(_ deadline: Date, _ calendar: Calendar) -> String {
        if calendar.isDateInToday(deadline) { return "Due today" }
        if calendar.isDateInTomorrow(deadline) { return "Due tomorrow" }
        if calendar.isDateInYesterday(deadline) { return "Overdue · yesterday" }
        let date = deadline.formatted(.dateTime.month(.abbreviated).day())
        return deadline < .now ? "Overdue · \(date)" : "Due \(date)"
    }
}
