import SwiftUI

/// Topics, the tasks they hold by day, and Progress.
struct TasksView: View {
    @Bindable var navigation: WindowNavigation

    @Environment(TaskStore.self) private var tasks
    @Environment(TimerEngine.self) private var engine
    @State private var showDone = false
    @State private var failure: CommandFailure?

    private static let progressID = "progress"

    var body: some View {
        @Bindable var store = tasks
        let board = tasks.board
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                TopicChips()
                NewTaskBar(failure: $failure)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !board.overdue.isEmpty {
                            header("Overdue (\(board.overdue.count))")
                            rows(board.overdue)
                        }
                        header("Today (\(board.today.count))")
                        rows(board.today, includeEmpty: true)
                        if board.today.isEmpty, tasks.filter != .all || tasks.topics.isEmpty {
                            placeholder(tasks.topics.isEmpty ? "Nothing for today." : "Nothing for today. Add a task above.")
                        }
                        header("Tomorrow (\(board.tomorrow.count))")
                        rows(board.tomorrow)
                        if board.tomorrow.isEmpty { placeholder("Nothing planned for tomorrow.") }
                        if board.doneCount > 0 { done }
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
            .failureAlert($store.doneFailure)
        }
        .navigationTitle("Tasks")
        .navigationSubtitle(subtitle)
        .sheet(item: Binding(get: { tasks.edited }, set: { if $0 == nil { tasks.endEditing() } })) { task in
            TaskEditor(task: task, listFailure: $failure)
        }
        .failureAlert($failure)
        .onAppear {
            // If this view was kept while it was off screen, the list is still unfolded.
            if showDone, tasks.doneTasks.isEmpty { showDone = tasks.loadMoreDone() }
        }
        .onDisappear {
            tasks.endEditing()
            tasks.hideDone()
        }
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
    private func rows(_ rows: [TaskItem], includeEmpty: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if tasks.filter == .all {
                ForEach(TopicTaskGroup.groups(rows, topics: tasks.topics, includeEmpty: includeEmpty)) { group in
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
                ForEach(rows) { dividedRow($0) }
            }
        }
    }

    /// The rows are the lazy stack's own, so the end of them only appears once it is scrolled to.
    @ViewBuilder
    private var done: some View {
        Button {
            withAnimation {
                if showDone {
                    showDone = false
                    tasks.hideDone()
                } else {
                    showDone = tasks.loadMoreDone()
                }
            }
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
            ForEach(tasks.doneTasks) { dividedRow($0, showsTopic: tasks.filter == .all) }
            if let end = tasks.doneEnd {
                // A new view for each end, so it appears again when the list grows or shifts in place.
                Color.clear
                    .frame(height: 1)
                    .id("after \(end)")
                    .onAppear { tasks.doneEndAppeared(end) }
            }
            if tasks.needsDoneRetry {
                HStack {
                    placeholder("Couldn't load these tasks.")
                    Button("Try Again") { tasks.loadMoreDone() }
                }
            }
        }
    }

    private func dividedRow(_ task: TaskItem, showsTopic: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if showsTopic {
                    let topic = tasks.topic(task.topicID)
                    TopicDot(topic: topic)
                        .help(topic?.name ?? "No topic")
                        .accessibilityElement()
                        .accessibilityLabel(topic?.name ?? "No topic")
                }
                row(task)
            }
            Divider()
        }
    }

    private func row(_ task: TaskItem) -> some View {
        TaskRow(task: task, failure: $failure)
            .contextMenu {
                Button("Edit…") {
                    $failure.attempt("Couldn't open the task") { try tasks.edit(task.id) }
                }
                if !task.isDone {
                    ForEach(DeadlinePreset.allCases) { preset in
                        if DeadlinePreset.matching(task.deadline, now: tasks.today, calendar: tasks.calendar) != preset {
                            Button("Move to \(preset.title)") {
                                $failure.attempt("Couldn't move the task") {
                                    try tasks.setDeadline(
                                        preset.date(from: .now, calendar: tasks.calendar), of: task.id)
                                }
                            }
                        }
                    }
                }
                Button("Delete", role: .destructive) {
                    $failure.attempt("Couldn't delete the task") {
                        try tasks.deleteTask(task.id, stopping: engine)
                    }
                }
            }
    }

    private var subtitle: String {
        let board = tasks.board
        let open = board.overdue.count + board.today.count + board.tomorrow.count
        return "\(open) open · \(board.remainingSessions) ♪ left"
    }
}

private struct NewTaskBar: View {
    @Binding var failure: CommandFailure?

    @Environment(TaskStore.self) private var tasks
    @State private var title = ""
    @State private var estimate = 1
    @State private var day: DeadlinePreset = .today
    @FocusState private var focused: Bool
    @AppStorage(NewTaskTopic.lastKey) private var lastTopicID = ""

    /// The filtered topic, or under All the one picked in the menu.
    private var topic: TopicItem? {
        if let id = tasks.filter.topicID { return tasks.topic(id) }
        return NewTaskTopic.pick(from: tasks.topics, lastID: lastTopicID)
    }

    var body: some View {
        if let topic {
            bar(topic)
        } else {
            Text("Create a topic with + to start adding tasks.")
                .foregroundStyle(.secondary)
        }
    }

    private func bar(_ topic: TopicItem) -> some View {
        HStack(spacing: 10) {
            TextField("Add a task…", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(add)
            if tasks.filter == .all {
                Picker("Topic", selection: Binding(
                    get: { topic.id }, set: { lastTopicID = $0.uuidString }
                )) {
                    ForEach(tasks.topics) { Text($0.name).tag($0.id) }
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
        // A new day resets the pick to Today.
        .onChange(of: tasks.today) { day = .today }
    }

    private var trimmed: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func add() {
        guard !trimmed.isEmpty, let topic else { return }
        let isAdded = $failure.attempt("Couldn't add the task") {
            try tasks.addTask(
                title: trimmed, estimatedSessions: estimate, topicID: topic.id,
                deadline: day.date(from: .now, calendar: tasks.calendar))
        }
        // What was typed stays for another try.
        guard isAdded else { return }
        lastTopicID = topic.id.uuidString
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
    let task: TaskItem
    /// Shown by the list, as the row may be gone with the task.
    @Binding var failure: CommandFailure?

    @Environment(TaskStore.self) private var tasks
    @Environment(TimerEngine.self) private var engine
    @State private var pendingSwitch: TaskSwitch?

    private var isCurrent: Bool {
        engine.currentTaskID == task.id && engine.isActive && engine.phase == .focus
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation {
                    _ = $failure.attempt("Couldn't update the task") { try tasks.toggleDone(task) }
                }
            } label: {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.isDone ? Color.green : Color.secondary)
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .disabled(task.isLocked)
            .help(task.isLocked ? "Done tasks from a past day can't be reopened" : "")

            VStack(alignment: .leading, spacing: 1) {
                Text(task.title)
                    .strikethrough(task.isDone)
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                // Today and Tomorrow are already the section titles; only show odd deadlines.
                if !task.isDone, DeadlinePreset.matching(task.deadline, now: tasks.today, calendar: tasks.calendar) == nil {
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
                    $failure.attempt("Couldn't start the timer") {
                        pendingSwitch = try engine.requestSwitch(to: task.timerTask, startNow: true)
                    }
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
        .taskSwitchConfirmation($pendingSwitch, engine: engine, failure: $failure)
    }
}

private struct TaskEditor: View {
    let task: TaskItem
    /// Shown by the list, which outlives this sheet.
    @Binding var listFailure: CommandFailure?

    @Environment(TaskStore.self) private var tasks
    @Environment(\.dismiss) private var dismiss
    @State private var failure: CommandFailure?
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
                    if day == nil, !task.isLocked {
                        Text("Pick a day to move it")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(task.isLocked)
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .onAppear {
            title = task.title
            estimate = task.estimatedSessions
            day = DeadlinePreset.matching(task.deadline, calendar: tasks.calendar)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let failures = SheetFailures(
                        sheet: $failure, parent: $listFailure,
                        goneMessage: "This task no longer exists. It was deleted elsewhere.")
                    if failures.attempt("Couldn't save the task", save) { dismiss() }
                }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .failureAlert($failure)
    }

    private func save() throws {
        var changes = TaskChanges(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines), estimatedSessions: estimate)
        if !task.isLocked,
           let deadline = DeadlinePreset.deadlineAfterEdit(
               original: task.deadline, picked: day, calendar: tasks.calendar) {
            changes.deadline = .set(deadline)
        }
        try tasks.updateTask(task.id, changes)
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
