import Foundation

/// The IDs of topics and tasks as agents see them: UUIDs, the same on every Mac.
///
/// Up to 0.17 they were the base64url of a SwiftData `PersistentIdentifier`. An agent that kept one learns
/// that nothing has that ID, like for any other text, and has to list the topics or tasks again.
enum EntityID {
    static func encode(_ id: UUID) -> String { id.uuidString }

    /// Nil for anything but a whole UUID, in either case.
    static func decode(_ string: String) -> UUID? {
        // `UUID` stops reading at a null character.
        string.utf8.count == 36 ? UUID(uuidString: string) : nil
    }
}
