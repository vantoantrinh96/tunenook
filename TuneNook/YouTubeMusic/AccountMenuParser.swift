import Foundation

struct YTMAccount: Equatable, Sendable {
    let name: String
    let photoURL: URL?
}

/// Reads the signed-in account's name and photo from the `account/account_menu` response.
enum AccountMenuParser {
    static func parse(_ data: Data) -> YTMAccount? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let actions = root["actions"] as? [[String: Any]],
              let header = (((((actions.first?["openPopupAction"] as? [String: Any])?["popup"]
                as? [String: Any])?["multiPageMenuRenderer"] as? [String: Any])?["header"]
                as? [String: Any])?["activeAccountHeaderRenderer"] as? [String: Any]),
              let runs = (header["accountName"] as? [String: Any])?["runs"] as? [[String: Any]],
              let name = runs.first?["text"] as? String, !name.isEmpty
        else { return nil }
        let thumbs = (header["accountPhoto"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
        let photo = (thumbs?.first?["url"] as? String).flatMap(URL.init(string:))
        return YTMAccount(name: name, photoURL: photo)
    }
}
