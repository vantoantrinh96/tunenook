import Combine
import SwiftData
import SwiftUI

struct TaskListView: View {
    let topic: Topic

    @Environment(\.modelContext) private var context
    @Environment(TimerEngine.self) private var engine
    @State private var editing: TodoTask?
    @State private var showDone = false
    /// Start of the current day; moves at midnight so tasks regroup without a relaunch.
    @State private var today = Calendar.current.startOfDay(for: .now)

    var body: some View {
        let groups = TaskGroups(topic.tasks, now: today)
        VStack(spacing: 0) {
            NewTaskBar(topic: topic, today: today)
            Divider()
            List {
                if !groups.overdue.isEmpty {
                    Section("Overdue (\(groups.overdue.count))") {
                        ForEach(groups.overdue) { row($0) }
                    }
                }
                Section("Today (\(groups.today.count))") {
                    if groups.today.isEmpty {
                        Text("Nothing for today. Add a task above.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(groups.today) { row($0) }
                }
                Section("Tomorrow (\(groups.tomorrow.count))") {
                    if groups.tomorrow.isEmpty {
                        Text("Nothing planned for tomorrow.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(groups.tomorrow) { row($0) }
                }
                if !groups.done.isEmpty {
                    Section {
                        DisclosureGroup("Done", isExpanded: $showDone) {
                            ForEach(groups.done) { row($0) }
                        }
                    }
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
        .navigationTitle(topic.name)
        .navigationSubtitle(subtitle)
        .sheet(item: $editing) { task in
            TaskEditor(task: task)
        }
        .onChange(of: topic.tasks.map(\.persistentModelID)) { _, live in
            // The task was deleted (or moved away) elsewhere, by an agent say: close its editor.
            if let task = editing, !live.contains(task.persistentModelID) { editing = nil }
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
        let open = topic.openTasks
        let remaining = open.reduce(0) { $0 + max(0, $1.estimatedSessions - $1.actualSessions) }
        return "\(open.count) open · \(remaining) ♪ left"
    }

    private func delete(_ task: TodoTask) {
        if engine.currentTask == task {
            engine.abandon()
            engine.currentTask = nil
        }
        context.delete(task)
        try? context.save()
    }
}

private struct NewTaskBar: View {
    let topic: Topic
    /// Start of the current day, from the list; a new day resets the pick to Today.
    let today: Date

    @Environment(\.modelContext) private var context
    @State private var title = ""
    @State private var estimate = 1
    @State private var day: DeadlinePreset = .today
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            TextField("Add a task…", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(add)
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
        .padding(12)
        .onChange(of: today) { day = .today }
    }

    private var trimmed: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func add() {
        guard !trimmed.isEmpty else { return }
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
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var pendingSwitch: TaskSwitch?

    private var isLocked: Bool { task.isLocked(now: today) }

    private var isCurrent: Bool {
        engine.currentTask == task && engine.isActive && engine.phase == .focus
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
                    pendingSwitch = engine.requestSwitch(to: task, startNow: true)
                    if pendingSwitch == nil { dismissWindow(id: WindowID.main) }
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderless)
                .disabled(isCurrent)
                .help(engine.isTaskLocked ? "Switch to this task (resets the timer)" : "Start a focus session on this task")
            }
        }
        .padding(.vertical, 2)
        .taskSwitchConfirmation($pendingSwitch, engine: engine) {
            dismissWindow(id: WindowID.main)
        }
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
