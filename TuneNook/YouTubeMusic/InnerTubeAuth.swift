import CryptoKit
import Foundation

/// SAPISIDHASH authorization for music.youtube.com's InnerTube API.
enum InnerTubeAuth {
    static let origin = "https://music.youtube.com"

    private static func youTubeCookies(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
        cookies.filter {
            let domain = $0.domain.hasPrefix(".") ? String($0.domain.dropFirst()) : $0.domain
            return domain == "youtube.com" || domain.hasSuffix(".youtube.com")
        }
    }

    static func sapisid(in cookies: [HTTPCookie]) -> String? {
        let scoped = youTubeCookies(cookies)
        for name in ["SAPISID", "__Secure-3PAPISID"] {
            if let value = scoped.first(where: { $0.name == name })?.value, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    static func authorization(sapisid: String, timestamp: Int) -> String {
        let digest = Insecure.SHA1.hash(data: Data("\(timestamp) \(sapisid) \(origin)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(hex)"
    }

    static func cookieHeader(_ cookies: [HTTPCookie]) -> String {
        youTubeCookies(cookies).map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}
