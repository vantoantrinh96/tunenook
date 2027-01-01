import SwiftUI

/// GitHub-style grid: one column per week, one cell per focus day.
struct FocusHeatmap: View {
    /// The focus days up to today, the first being the first day of its week.
    let days: [HeatmapDay]
    /// How many of the last weeks to show.
    var weeks = 26
    let calendar: FocusCalendar

    private let cell: CGFloat = 13
    private let gap: CGFloat = 3

    var body: some View {
        let columns = Self.columns(of: days, weeks: weeks)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: gap) {
                weekdayLabels
                ForEach(Array(columns.enumerated()), id: \.offset) { index, week in
                    VStack(spacing: gap) {
                        Text(monthLabel(for: week, at: index, in: columns))
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .frame(width: cell, height: 12, alignment: .leading)
                        ForEach(week) { dayCell($0) }
                        // The rest of this week is still to come.
                        ForEach(week.count..<7, id: \.self) { _ in
                            Color.clear.frame(width: cell, height: cell)
                        }
                    }
                }
            }
            legend
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Focus heatmap, last \(weeks) weeks")
    }

    private func dayCell(_ day: HeatmapDay) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(ProgressPalette.color(forLevel: day.level))
            .frame(width: cell, height: cell)
            .overlay {
                if day.isFrozen {
                    Image(systemName: "snowflake")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(ProgressPalette.accent)
                }
                if day.id == days.last?.id {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(.primary.opacity(0.6), lineWidth: 1)
                }
            }
            .help(tooltip(day))
            .accessibilityLabel(tooltip(day))
    }

    private func tooltip(_ day: HeatmapDay) -> String {
        let date = day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        var parts = [date, "\(day.total.minutes) min", "\(day.total.sessions) sessions"]
        if day.isMet {
            parts.append("goal met")
        } else if day.isFrozen {
            parts.append("streak freeze used")
        }
        return parts.joined(separator: " · ")
    }

    private var weekdayLabels: some View {
        let symbols = calendar.calendar.shortWeekdaySymbols
        let first = calendar.calendar.firstWeekday - 1
        return VStack(alignment: .trailing, spacing: gap) {
            Color.clear.frame(width: 24, height: 12)
            ForEach(0..<7, id: \.self) { row in
                // Label every other row, like GitHub, to keep it light.
                Text(row % 2 == 1 ? symbols[(first + row) % 7] : "")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: cell, alignment: .trailing)
            }
        }
    }

    private var legend: some View {
        HStack(spacing: gap) {
            Spacer()
            Text("Less").font(.caption2).foregroundStyle(.secondary)
            ForEach(0...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 3)
                    .fill(ProgressPalette.color(forLevel: level))
                    .frame(width: cell, height: cell)
            }
            Text("Goal met").font(.caption2).foregroundStyle(.secondary)
            Image(systemName: "snowflake")
                .font(.caption2)
                .foregroundStyle(ProgressPalette.accent)
                .padding(.leading, 8)
            Text("Freeze used").font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// The last `weeks` weeks of `days`, which start with a whole one, as columns of 7 days. The last ends
    /// with today.
    static func columns(of days: [HeatmapDay], weeks: Int) -> [[HeatmapDay]] {
        stride(from: 0, to: days.count, by: 7)
            .map { Array(days[$0..<min($0 + 7, days.count)]) }
            .suffix(weeks)
    }

    private func monthLabel(for week: [HeatmapDay], at index: Int, in columns: [[HeatmapDay]]) -> String {
        guard let first = week.first?.day else { return "" }
        let calendar = self.calendar.calendar
        let month = calendar.component(.month, from: first)
        if index > 0, let previous = columns[index - 1].first?.day,
           calendar.component(.month, from: previous) == month {
            return ""
        }
        // Skip a label squeezed into the very first column if the next starts a new month.
        if index == 0, columns.count > 1, let next = columns[1].first?.day,
           calendar.component(.month, from: next) != month {
            return ""
        }
        return first.formatted(.dateTime.month(.abbreviated))
    }
}
