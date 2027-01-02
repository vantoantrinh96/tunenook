import SwiftUI

/// Every topic's stats, folded away until asked for.
struct ProgressSection: View {
    @Binding var isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation { isOpen.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chart.bar.xaxis").foregroundStyle(ProgressPalette.accent)
                    Text("Progress").font(.headline)
                    Text("streak · history · deadlines · estimates")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                StatsView()
                    .padding([.horizontal, .bottom], 14)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }
}

private struct StatsView: View {
    @Environment(ProgressStore.self) private var store
    @Environment(TaskStore.self) private var tasks

    var body: some View {
        let progress = store.progress
        let days = store.heatmap
        VStack(alignment: .leading, spacing: 20) {
            tiles(progress)
            card("Focus history") {
                // Show as many weeks as the window has room for.
                ViewThatFits(in: .horizontal) {
                    FocusHeatmap(days: days, weeks: ProgressStore.heatmapWeeks, calendar: store.calendar)
                    FocusHeatmap(days: days, weeks: 39, calendar: store.calendar)
                    FocusHeatmap(days: days, weeks: 26, calendar: store.calendar)
                    FocusHeatmap(days: days, weeks: 13, calendar: store.calendar)
                }
                .onAppear { store.heatmapAppeared() }
            }
            card("Focus by week") {
                WeeklyFocusChart(weeks: store.weeklyTotals)
            }
            deadlines(today: progress.today)
            EstimateCard()
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Tiles

    private func tiles(_ progress: ProgressSummary) -> some View {
        let goal = progress.goal
        let total = progress.todayTotal
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), spacing: 12)], spacing: 12) {
            StatTile(title: "Today") {
                HStack(spacing: 10) {
                    GoalRing(progress: goal.progress(total), lineWidth: 5)
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(goal.achieved(total))")
                            .font(.title2.weight(.semibold).monospacedDigit())
                        Text("of \(goal.target) \(goal.unit)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            StatTile(title: "Current streak") {
                VStack(alignment: .leading, spacing: 2) {
                    Label("\(progress.currentStreak) days", systemImage: "flame.fill")
                        .font(.title2.weight(.semibold).monospacedDigit())
                    Text(progress.todayMet ? "Today counted" : "Meet today's goal to extend")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            StatTile(title: "Best streak") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(progress.longestStreak) days")
                        .font(.title2.weight(.semibold).monospacedDigit())
                    Text("\(progress.achievements.goalDays) goal days total")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            StatTile(title: "Streak freezes") {
                VStack(alignment: .leading, spacing: 2) {
                    Label("\(progress.freezesAvailable)", systemImage: "snowflake")
                        .font(.title2.weight(.semibold).monospacedDigit())
                    Text("Earn 1 per \(FocusStats.freezeEvery)-day streak")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            StatTile(title: "Last 7 days") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(progress.lastSevenDays.hoursMinutes)
                        .font(.title2.weight(.semibold).monospacedDigit())
                    Text("focused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Deadlines

    @ViewBuilder
    private func deadlines(today: Date) -> some View {
        // Of every topic, whatever the list above shows.
        let dated = TopicTaskGroup.byDeadline(tasks.openTasks, topics: tasks.topics)
        if !dated.isEmpty {
            card("Deadlines") {
                VStack(spacing: 10) {
                    ForEach(dated) { task in
                        DeadlineRow(task: task, topic: tasks.topic(task.topicID), calendar: store.calendar, today: today)
                        if task.id != dated.last?.id { Divider() }
                    }
                }
            }
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct StatTile<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct DeadlineRow: View {
    let task: TaskItem
    let topic: TopicItem?
    let calendar: FocusCalendar
    let today: Date

    var body: some View {
        let deadline = task.deadline ?? today
        let remaining = max(0, task.estimatedSessions - task.actualSessions)
        let daysLeft = calendar.daysBetween(today, deadline) + 1
        HStack {
            Circle()
                .fill(Color(hex: topic?.colorHex ?? TopicPalette.colors.last!))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                Text("\(topic.map { "\($0.name) · " } ?? "")Due \(deadline.formatted(date: .abbreviated, time: .omitted)) · \(remaining) ♪ left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if daysLeft <= 0 {
                Label("Overdue", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            } else {
                let perDay = Int((Double(remaining) / Double(daysLeft)).rounded(.up))
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(perDay) ♪/day")
                        .font(.callout.monospacedDigit())
                    Text(daysLeft == 1 ? "1 day left" : "\(daysLeft) days left")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
