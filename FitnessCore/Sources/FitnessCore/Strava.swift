import Foundation

public struct StravaToken: Codable, Equatable, Sendable {
    public var access_token: String
    public var refresh_token: String
    public var expires_at: Int
    public var scope: String?
    public func needsRefresh(now: Date = .now) -> Bool { Double(expires_at) - now.timeIntervalSince1970 < 300 }
}

public struct StravaActivity: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String
    public var sport_type: String
    public var start_date: String
    public var distance: Double        // metres
    public var moving_time: Int        // seconds
    public var total_elevation_gain: Double?
    public var average_heartrate: Double?
    public var start: Date? { ISO8601DateFormatter().date(from: start_date) }
}

public enum Strava {
    public static let scheme = "fitlog"
    /// The Strava app's callback domain must be set to "localhost".
    static let redirect = "fitlog://localhost/strava"

    public static func authorizeURL(clientID: String, state: String) -> URL {
        var c = URLComponents(string: "https://www.strava.com/oauth/mobile/authorize")!
        c.queryItems = [.init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
                        .init(name: "response_type", value: "code"), .init(name: "approval_prompt", value: "auto"),
                        .init(name: "scope", value: "activity:read_all"), .init(name: "state", value: state)]
        return c.url!
    }

    /// Returns the code only if the callback carries the state we sent.
    public static func code(from url: URL, state: String) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { items.first { $0.name == n }?.value }
        return value("state") == state ? value("code") : nil
    }

    public static func tokenRequest(clientID: String, secret: String, code: String? = nil, refreshToken: String? = nil) -> URLRequest {
        var fields = ["client_id": clientID, "client_secret": secret]
        if let code { fields["code"] = code; fields["grant_type"] = "authorization_code" }
        if let refreshToken { fields["refresh_token"] = refreshToken; fields["grant_type"] = "refresh_token" }
        var r = URLRequest(url: URL(string: "https://www.strava.com/oauth/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        r.httpBody = Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.sorted().joined(separator: "&").utf8)
        return r
    }

    public static func activitiesRequest(token: String, after: Date, page: Int, perPage: Int) -> URLRequest {
        var c = URLComponents(string: "https://www.strava.com/api/v3/athlete/activities")!
        c.queryItems = [.init(name: "after", value: String(Int(after.timeIntervalSince1970))),
                        .init(name: "page", value: String(page)), .init(name: "per_page", value: String(perPage))]
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return r
    }
}
