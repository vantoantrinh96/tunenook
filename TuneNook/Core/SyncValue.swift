/// A value of a synced setting, as it travels in a file: a bare JSON primitive.
enum SyncValue: Equatable, Sendable {
    case int(Int), bool(Bool), string(String), null
}
