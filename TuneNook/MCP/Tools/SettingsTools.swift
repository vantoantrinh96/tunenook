import Foundation

struct GoalDTO: Codable, Equatable {
    let kind: String
    let target: Int
}

struct StationDTO: Encodable {
    let id: String
    let name: String
}

struct AllowedDTO: Encodable {
    let dailyGoalKind: [String]
    let breakMusic: [String]
    let celebrations: [String]
    let idlePauseMinutes: [Int]
    let stations: [StationDTO]
}

struct SettingsDTO: Encodable {
    let focusMinutes: Int
    let shortBreakMinutes: Int
    let longBreakMinutes: Int
    let longBreakInterval: Int
    let autoStartBreaks: Bool
    let autoStartFocus: Bool
    let dailyGoal: GoalDTO
    let dayStartHour: Int
    let breakMusic: String
    let breakStationId: String?
    let celebrations: String
    let pauseOnLock: Bool
    let idlePauseMinutes: Int
    let allowed: AllowedDTO

    enum CodingKeys: String, CodingKey {
        case focusMinutes, shortBreakMinutes, longBreakMinutes, longBreakInterval
        case autoStartBreaks, autoStartFocus, dailyGoal, dayStartHour, breakMusic
        case breakStationId, celebrations, pauseOnLock, idlePauseMinutes, allowed
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(focusMinutes, forKey: .focusMinutes)
        try c.encode(shortBreakMinutes, forKey: .shortBreakMinutes)
        try c.encode(longBreakMinutes, forKey: .longBreakMinutes)
        try c.encode(longBreakInterval, forKey: .longBreakInterval)
        try c.encode(autoStartBreaks, forKey: .autoStartBreaks)
        try c.encode(autoStartFocus, forKey: .autoStartFocus)
        try c.encode(dailyGoal, forKey: .dailyGoal)
        try c.encode(dayStartHour, forKey: .dayStartHour)
        try c.encode(breakMusic, forKey: .breakMusic)
        try c.encode(breakStationId, forKey: .breakStationId)
        try c.encode(celebrations, forKey: .celebrations)
        try c.encode(pauseOnLock, forKey: .pauseOnLock)
        try c.encode(idlePauseMinutes, forKey: .idlePauseMinutes)
        try c.encode(allowed, forKey: .allowed)
    }
}

struct UpdateSettingsArgs: Decodable {
    enum StationChange { case keep, clear, set(String) }

    var focusMinutes: Int?
    var shortBreakMinutes: Int?
    var longBreakMinutes: Int?
    var longBreakInterval: Int?
    var autoStartBreaks: Bool?
    var autoStartFocus: Bool?
    var dailyGoal: GoalDTO?
    var breakMusic: String?
    var breakStation: StationChange = .keep
    var celebrations: String?
    var pauseOnLock: Bool?
    var idlePauseMinutes: Int?
    var hasDayStartHour = false

    enum CodingKeys: String, CodingKey {
        case focusMinutes, shortBreakMinutes, longBreakMinutes, longBreakInterval
        case autoStartBreaks, autoStartFocus, dailyGoal, dayStartHour, breakMusic
        case breakStationId, celebrations, pauseOnLock, idlePauseMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hasDayStartHour = c.contains(.dayStartHour)
        focusMinutes = try c.decodeIfPresent(Int.self, forKey: .focusMinutes)
        shortBreakMinutes = try c.decodeIfPresent(Int.self, forKey: .shortBreakMinutes)
        longBreakMinutes = try c.decodeIfPresent(Int.self, forKey: .longBreakMinutes)
        longBreakInterval = try c.decodeIfPresent(Int.self, forKey: .longBreakInterval)
        autoStartBreaks = try c.decodeIfPresent(Bool.self, forKey: .autoStartBreaks)
        autoStartFocus = try c.decodeIfPresent(Bool.self, forKey: .autoStartFocus)
        dailyGoal = try c.decodeIfPresent(GoalDTO.self, forKey: .dailyGoal)
        breakMusic = try c.decodeIfPresent(String.self, forKey: .breakMusic)
        if c.contains(.breakStationId) {
            breakStation = try c.decodeNil(forKey: .breakStationId) ? .clear : .set(c.decode(String.self, forKey: .breakStationId))
        }
        celebrations = try c.decodeIfPresent(String.self, forKey: .celebrations)
        pauseOnLock = try c.decodeIfPresent(Bool.self, forKey: .pauseOnLock)
        idlePauseMinutes = try c.decodeIfPresent(Int.self, forKey: .idlePauseMinutes)
    }
}

extension TuneNookTools {
    func getSettings() throws -> SettingsDTO {
        settingsDTO(try store.settings(), goal: try store.goal())
    }

    private func settingsDTO(_ settings: SyncedSettings, goal: DailyGoal) -> SettingsDTO {
        SettingsDTO(
            focusMinutes: settings.focusMinutes, shortBreakMinutes: settings.shortBreakMinutes,
            longBreakMinutes: settings.longBreakMinutes,
            // As the timer takes it: an import may bring any number.
            longBreakInterval: max(1, settings.longBreakInterval),
            autoStartBreaks: settings.autoStartBreaks, autoStartFocus: settings.autoStartFocus,
            dailyGoal: GoalDTO(kind: goal.kind.rawValue, target: goal.target),
            dayStartHour: settings.dayStartHour,
            breakMusic: settings.breakAction.rawValue, breakStationId: settings.breakStationID,
            celebrations: settings.celebrationLevel.rawValue,
            pauseOnLock: settings.pauseOnLock, idlePauseMinutes: settings.idleMinutes,
            allowed: AllowedDTO(
                dailyGoalKind: DailyGoal.Kind.allCases.map(\.rawValue),
                breakMusic: MusicRules.BreakAction.allCases.map(\.rawValue),
                celebrations: CelebrationLevel.allCases.map(\.rawValue),
                idlePauseMinutes: AwayPolicy.idleChoices,
                stations: stations.map { StationDTO(id: $0.id, name: $0.name) }))
    }

    private func inRange(_ value: Int?, _ range: ClosedRange<Int>, _ field: String) throws -> Int? {
        guard let value else { return nil }
        guard range.contains(value) else {
            throw ToolError("\(field) must be between \(range.lowerBound) and \(range.upperBound).")
        }
        return value
    }

    func updateSettings(_ args: UpdateSettingsArgs) throws -> SettingsDTO {
        if args.hasDayStartHour {
            throw ToolError("day_start_hour can only be changed in TuneNook's Settings.")
        }
        // Validate everything first; nothing is written unless every field is good.
        let focus = try inRange(args.focusMinutes, 5...90, "focus_minutes")
        let short = try inRange(args.shortBreakMinutes, 1...30, "short_break_minutes")
        let long = try inRange(args.longBreakMinutes, 5...60, "long_break_minutes")
        let interval = try inRange(args.longBreakInterval, 2...8, "long_break_interval")

        var goal: DailyGoal?
        if let dto = args.dailyGoal {
            guard let kind = DailyGoal.Kind(rawValue: dto.kind) else {
                throw ToolError("daily_goal.kind must be one of: \(DailyGoal.Kind.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            switch kind {
            case .minutes:
                guard (15...600).contains(dto.target), dto.target % 15 == 0 else {
                    throw ToolError("daily_goal.target for minutes must be a multiple of 15 between 15 and 600.")
                }
            case .sessions:
                guard (1...16).contains(dto.target) else {
                    throw ToolError("daily_goal.target for sessions must be between 1 and 16.")
                }
            }
            goal = DailyGoal(kind: kind, target: dto.target)
        }

        var action: MusicRules.BreakAction?
        if let raw = args.breakMusic {
            guard let value = MusicRules.BreakAction(rawValue: raw) else {
                throw ToolError("break_music must be one of: \(MusicRules.BreakAction.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            action = value
        }
        if case .set(let id) = args.breakStation, !stations.contains(where: { $0.id == id }) {
            throw ToolError("break_station_id must be one of the ids in allowed.stations, or null.")
        }
        var level: CelebrationLevel?
        if let raw = args.celebrations {
            guard let value = CelebrationLevel(rawValue: raw) else {
                throw ToolError("celebrations must be one of: \(CelebrationLevel.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            level = value
        }
        var idle: Int?
        if let value = args.idlePauseMinutes {
            guard AwayPolicy.idleChoices.contains(value) else {
                throw ToolError("idle_pause_minutes must be one of: \(AwayPolicy.idleChoices.map(String.init).joined(separator: ", ")).")
            }
            idle = value
        }

        var changes: [SettingKey: SyncValue] = [:]
        changes[.focusMinutes] = focus.map { .int($0) }
        changes[.shortBreakMinutes] = short.map { .int($0) }
        changes[.longBreakMinutes] = long.map { .int($0) }
        changes[.longBreakInterval] = interval.map { .int($0) }
        changes[.autoStartBreaks] = args.autoStartBreaks.map { .bool($0) }
        changes[.autoStartFocus] = args.autoStartFocus.map { .bool($0) }
        changes[.breakAction] = action.map { .string($0.rawValue) }
        switch args.breakStation {
        case .keep: break
        case .clear: changes[.breakStationId] = .null
        case .set(let id): changes[.breakStationId] = .string(id)
        }
        changes[.celebrationLevel] = level.map { .string($0.rawValue) }
        changes[.pauseOnLock] = args.pauseOnLock.map { .bool($0) }
        changes[.idleMinutes] = idle.map { .int($0) }
        guard !changes.isEmpty || goal != nil else { throw ToolError("Nothing to change.") }

        let now = self.now()
        // Answers with what the store returns: once the change is saved, nothing may fail any more.
        let saved = try write { store throws(CoreStoreError) in
            try store.setSettings(changes, goal: goal, now: now)
        }
        return settingsDTO(saved.settings, goal: saved.goal)
    }
}
