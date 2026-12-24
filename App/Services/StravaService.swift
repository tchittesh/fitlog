import AuthenticationServices
import FitnessCore
import SwiftData
import UIKit

@MainActor @Observable
final class StravaService: NSObject, ASWebAuthenticationPresentationContextProviding {
    private(set) var isConnected = Secret.stravaToken.value != nil
    private var session: ASWebAuthenticationSession?

    func connect() async throws {
        let (id, secret) = try credentials()
        let state = UUID().uuidString
        let callback: URL = try await withCheckedThrowingContinuation { done in
            let s = ASWebAuthenticationSession(url: Strava.authorizeURL(clientID: id, state: state), callbackURLScheme: Strava.scheme) { url, error in
                if let url { done.resume(returning: url) } else { done.resume(throwing: error ?? AppError("Strava sign-in failed.")) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() { done.resume(throwing: AppError("Couldn't open Strava sign-in.")) }
        }
        guard let code = Strava.code(from: callback, state: state) else { throw AppError("Strava access was not granted.") }
        try await store(Strava.tokenRequest(clientID: id, secret: secret, code: code))
        isConnected = true
    }

    func disconnect() {
        Secret.stravaToken.value = nil
        isConnected = false
    }

    /// Returns how many new activities were added.
    func sync(into context: ModelContext) async throws -> Int {
        let token = try await freshToken()
        let existing = ((try? context.fetch(FetchDescriptor<Activity>())) ?? []).filter { $0.source == .strava }
        var known = Dictionary(existing.compactMap { a in a.externalID.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
        // Look back two weeks past the newest one, to pick up edits and late uploads.
        let after = existing.map(\.start).max()?.addingTimeInterval(-14 * 86_400) ?? Date.now.addingTimeInterval(-2 * 365 * 86_400)
        var added = 0
        for page in 1...50 {
            let data = try await fetch(Strava.activitiesRequest(token: token, after: after, page: page, perPage: 100))
            let batch = try JSONDecoder().decode([StravaActivity].self, from: data)
            if batch.isEmpty { break }  // Strava can return short pages before the last one
            for a in batch {
                guard let start = a.start else { continue }
                let key = String(a.id)
                let row: Activity
                if let old = known[key] { row = old } else {
                    row = Activity(type: a.sport_type, title: a.name, start: start, seconds: 0, source: .strava, externalID: key)
                    context.insert(row)
                    known[key] = row
                    added += 1
                }
                row.title = a.name; row.type = a.sport_type; row.start = start
                row.seconds = Double(a.moving_time); row.meters = a.distance; row.heartRate = a.average_heartrate
            }
        }
        // A run that Health imported before Strava was connected is the same run.
        for h in ((try? context.fetch(FetchDescriptor<Activity>())) ?? []) where h.source == .health {
            if known.values.contains(where: { $0.overlaps(h.start, h.start.addingTimeInterval(h.seconds)) }) { context.delete(h) }
        }
        try context.save()
        return added
    }

    private func credentials() throws -> (String, String) {
        guard let id = Secret.stravaClientID.value, let secret = Secret.stravaClientSecret.value else {
            throw AppError("Add your Strava client ID and secret first.")
        }
        return (id, secret)
    }

    private func freshToken() async throws -> String {
        guard let saved = Secret.stravaToken.value,
              let token = try? JSONDecoder().decode(StravaToken.self, from: Data(saved.utf8)) else { throw AppError("Connect Strava in Settings first.") }
        guard token.needsRefresh() else { return token.access_token }
        let (id, secret) = try credentials()
        return try await store(Strava.tokenRequest(clientID: id, secret: secret, refreshToken: token.refresh_token)).access_token
    }

    @discardableResult
    private func store(_ request: URLRequest) async throws -> StravaToken {
        let token = try JSONDecoder().decode(StravaToken.self, from: try await fetch(request))
        Secret.stravaToken.value = String(data: try JSONEncoder().encode(token), encoding: .utf8)
        return token
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 401: throw AppError("Strava rejected the sign-in. Reconnect it in Settings, and allow access to activities.")
        case 402, 403: throw AppError("Strava refused access. Check that your subscription and API app are active.")
        case 429: throw AppError("Strava's rate limit was reached. Try again in 15 minutes.")
        case let code: throw AppError("Strava returned an error (\(code)).")
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}
