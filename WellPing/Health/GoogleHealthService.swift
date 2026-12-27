import Foundation
import AuthenticationServices
import CryptoKit
import Observation
import Security

/// Reads steps and exercise from Google Health (where Fitbit data lives).
///
/// Uses the Google Fit REST API with OAuth 2.0 + PKCE. No third-party SDK
/// needed — just `ASWebAuthenticationSession` for sign-in and `URLSession`
/// for the API calls. Data is only read, never written.
///
/// ## One-time setup
///
/// 1. Go to https://console.cloud.google.com
/// 2. Create a project (or use an existing one)
/// 3. **Enable the Fitness API** (APIs & Services -> Library -> search "Fitness API")
/// 4. **Configure the OAuth consent screen** (APIs & Services -> OAuth consent screen):
///    - User type: External
///    - Add your Google account as a test user
///    - Add scope: `.../auth/fitness.activity.read`
/// 5. **Create credentials** (APIs & Services -> Credentials -> Create -> OAuth client ID):
///    - Application type: **iOS**
///    - Bundle ID: your app's bundle identifier
/// 6. Copy the **client ID** into the constant below.
///
/// The consent screen can stay in "testing" mode — it only needs to work for
/// your own Google account, no verification required.
@Observable
final class GoogleHealthService {

    // ┌──────────────────────────────────────────────────────┐
    // │  Paste your Google Cloud OAuth client ID below.      │
    // │  It looks like: 123456789-xyz.apps.googleusercontent.com  │
    // └──────────────────────────────────────────────────────┘
    static let clientID = ""

    // MARK: - Public state

    var isConnected: Bool { storedRefreshToken != nil }
    var isConfigured: Bool { !Self.clientID.isEmpty }
    var lastError: String?

    // MARK: - Private state

    private var accessToken: String?
    private var tokenExpiry: Date = .distantPast

    // MARK: - Sign in / out

    /// Opens a browser for Google sign-in and requests fitness read access.
    @MainActor
    func signIn() async -> Bool {
        guard isConfigured else {
            lastError = "Set your client ID in GoogleHealthService.swift first."
            return false
        }
        lastError = nil

        let verifier = Self.makeCodeVerifier()
        let challenge = Self.makeCodeChallenge(from: verifier)

        var components = URLComponents(string: Endpoint.auth)!
        components.queryItems = [
            .init(name: "client_id",             value: Self.clientID),
            .init(name: "redirect_uri",          value: Endpoint.redirectURI),
            .init(name: "response_type",         value: "code"),
            .init(name: "scope",                 value: Endpoint.fitnessScope),
            .init(name: "code_challenge",        value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type",           value: "offline"),
            .init(name: "prompt",                value: "consent"),
        ]

        guard let url = components.url,
              let callback = await presentAuthSession(url: url) else {
            lastError = "Sign-in was cancelled."
            return false
        }

        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            lastError = "No authorization code received."
            return false
        }

        return await exchangeCode(code, verifier: verifier)
    }

    func disconnect() {
        storedRefreshToken = nil
        accessToken = nil
        tokenExpiry = .distantPast
        lastError = nil
    }

    // MARK: - Import

    /// Fetches recent steps and exercise from Google Health and writes them
    /// to the store. Returns the number of new events created.
    ///
    /// Safe to call repeatedly — events are keyed by a synthetic external ID
    /// (`gfit-steps-{dayKey}` / `gfit-exercise-{dayKey}`) so reimports are
    /// idempotent.
    @discardableResult
    func importRecent(days: Int = 7, into store: LogStore, settings: AppSettings) async -> Int {
        guard isConnected else { return 0 }
        guard let token = await validAccessToken() else { return 0 }

        let cal = Calendar(identifier: .gregorian)
        let todayStart = cal.startOfDay(for: .now)
        let rangeStart = todayStart.addingTimeInterval(-Double(days) * 86400)
        let rangeEnd   = todayStart.addingTimeInterval(86400)

        let dailySteps = await fetchSteps(from: rangeStart, to: rangeEnd, token: token, settings: settings)
        let dailyExercise = await fetchExerciseMinutes(from: rangeStart, to: rangeEnd, token: token, settings: settings)

        return await MainActor.run {
            var count = 0

            // Steps
            if let dailySteps {
                for (dayKey, steps) in dailySteps where steps > 0 {
                    let extID = "gfit-steps-\(dayKey)"
                    guard !store.hasEvent(withExternalID: extID) else { continue }
                    guard let dayDate = DayKey.date(from: dayKey) else { continue }
                    store.add(
                        kind: .steps,
                        startAt: dayDate.addingTimeInterval(12 * 3600),
                        dayKey: dayKey,
                        amount: steps,
                        source: .healthKit,   // reuse so StepsContributor handles it
                        externalID: extID
                    )
                    count += 1
                }
            }

            // Exercise (active minutes from non-sedentary segments)
            if let dailyExercise {
                for (dayKey, minutes) in dailyExercise where minutes > 0 {
                    let extID = "gfit-exercise-\(dayKey)"
                    guard !store.hasEvent(withExternalID: extID) else { continue }
                    guard let dayDate = DayKey.date(from: dayKey) else { continue }
                    store.add(
                        kind: .exercise,
                        startAt: dayDate.addingTimeInterval(12 * 3600),
                        dayKey: dayKey,
                        amount: minutes,
                        source: .healthKit,
                        externalID: extID
                    )
                    count += 1
                }
            }

            return count
        }
    }

    // MARK: - Google Fit aggregate API

    private func fetchSteps(
        from start: Date, to end: Date, token: String, settings: AppSettings
    ) async -> [(String, Double)]? {
        let body: [String: Any] = [
            "aggregateBy": [["dataTypeName": "com.google.step_count.delta"]],
            "bucketByTime": ["durationMillis": 86_400_000],
            "startTimeMillis": Int64(start.timeIntervalSince1970 * 1000),
            "endTimeMillis":   Int64(end.timeIntervalSince1970 * 1000),
        ]

        guard let response = await postAggregate(body: body, token: token) else { return nil }

        return response.bucket.compactMap { bucket in
            let bucketDate = Date(timeIntervalSince1970: Double(bucket.startTimeMillis) / 1000)
            let noon = bucketDate.addingTimeInterval(12 * 3600)
            let dayKey = settings.dayKey(for: noon)

            let steps = bucket.dataset
                .flatMap(\.point)
                .compactMap { $0.value.first?.intVal.map(Double.init) }
                .reduce(0, +)

            return steps > 0 ? (dayKey, steps) : nil
        }
    }

    private func fetchExerciseMinutes(
        from start: Date, to end: Date, token: String, settings: AppSettings
    ) async -> [(String, Double)]? {
        let body: [String: Any] = [
            "aggregateBy": [["dataTypeName": "com.google.activity.segment"]],
            "bucketByTime": ["durationMillis": 86_400_000],
            "startTimeMillis": Int64(start.timeIntervalSince1970 * 1000),
            "endTimeMillis":   Int64(end.timeIntervalSince1970 * 1000),
        ]

        guard let response = await postAggregate(body: body, token: token) else { return nil }

        // Activity types that don't count as exercise.
        let sedentary: Set<Int> = [
            0,   // in vehicle
            3,   // still
            4,   // unknown
            5,   // tilting
            72,  // sleeping
            109, // light sleep
            110, // deep sleep
            112, // REM sleep
        ]

        return response.bucket.compactMap { bucket in
            let bucketDate = Date(timeIntervalSince1970: Double(bucket.startTimeMillis) / 1000)
            let noon = bucketDate.addingTimeInterval(12 * 3600)
            let dayKey = settings.dayKey(for: noon)

            var activeMinutes: Double = 0
            for point in bucket.dataset.flatMap(\.point) {
                let activityType = point.value.first?.intVal ?? 4
                if sedentary.contains(activityType) { continue }
                let seconds = Double(point.endTimeNanos - point.startTimeNanos) / 1_000_000_000
                if seconds > 0 { activeMinutes += seconds / 60 }
            }

            return activeMinutes > 0 ? (dayKey, activeMinutes) : nil
        }
    }

    // MARK: - HTTP

    private func postAggregate(body: [String: Any], token: String) async -> AggregateResponse? {
        guard let url = URL(string: Endpoint.aggregate) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json",  forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                lastError = "Google Health API error (HTTP \(code))"
                if code == 401 || code == 403 {
                    // Token may have been revoked.
                    accessToken = nil
                    tokenExpiry = .distantPast
                }
                return nil
            }
            return try JSONDecoder().decode(AggregateResponse.self, from: data)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    // MARK: - Token management

    private func validAccessToken() async -> String? {
        if let accessToken, tokenExpiry > Date.now.addingTimeInterval(60) {
            return accessToken
        }
        return await refreshAccessToken()
    }

    private func exchangeCode(_ code: String, verifier: String) async -> Bool {
        await tokenRequest([
            "client_id":     Self.clientID,
            "code":          code,
            "code_verifier": verifier,
            "grant_type":    "authorization_code",
            "redirect_uri":  Endpoint.redirectURI,
        ])
    }

    private func refreshAccessToken() async -> String? {
        guard let refresh = storedRefreshToken else { return nil }
        let ok = await tokenRequest([
            "client_id":     Self.clientID,
            "refresh_token": refresh,
            "grant_type":    "refresh_token",
        ])
        return ok ? accessToken : nil
    }

    @discardableResult
    private func tokenRequest(_ params: [String: String]) async -> Bool {
        guard let url = URL(string: Endpoint.token) else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = params.map { key, value in
            let v = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(key)=\(v)"
        }.joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                lastError = "Google token exchange failed."
                return false
            }
            let token = try JSONDecoder().decode(TokenResponse.self, from: data)
            accessToken  = token.access_token
            tokenExpiry  = Date.now.addingTimeInterval(Double(token.expires_in ?? 3600))
            if let r = token.refresh_token { storedRefreshToken = r }
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    // MARK: - OAuth UI

    @MainActor
    private func presentAuthSession(url: URL) async -> URL? {
        await withCheckedContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Endpoint.redirectScheme
            ) { url, _ in
                continuation.resume(returning: url)
            }
            session.prefersEphemeralWebBrowserSession = true
            session.presentationContextProvider = AuthAnchorProvider.shared
            session.start()
        }
    }

    // MARK: - PKCE helpers

    private static func makeCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncoded
    }

    private static func makeCodeChallenge(from verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
    }

    // MARK: - Keychain (refresh token)

    private static let keychainKey = "com.wellping.gfit-refresh-token"

    private var storedRefreshToken: String? {
        get {
            let query: [String: Any] = [
                kSecClass       as String: kSecClassGenericPassword,
                kSecAttrAccount as String: Self.keychainKey,
                kSecReturnData  as String: true,
            ]
            var ref: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess,
                  let data = ref as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            let deleteQuery: [String: Any] = [
                kSecClass       as String: kSecClassGenericPassword,
                kSecAttrAccount as String: Self.keychainKey,
            ]
            SecItemDelete(deleteQuery as CFDictionary)

            guard let newValue, let data = newValue.data(using: .utf8) else { return }
            let addQuery: [String: Any] = [
                kSecClass       as String: kSecClassGenericPassword,
                kSecAttrAccount as String: Self.keychainKey,
                kSecValueData   as String: data,
            ]
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    // MARK: - Constants

    private enum Endpoint {
        static let auth      = "https://accounts.google.com/o/oauth2/v2/auth"
        static let token     = "https://oauth2.googleapis.com/token"
        static let aggregate = "https://www.googleapis.com/fitness/v1/users/me/dataset:aggregate"

        static let fitnessScope  = "https://www.googleapis.com/auth/fitness.activity.read"
        static let redirectScheme = "wellping"
        static let redirectURI    = "wellping://oauth2callback"
    }
}

// MARK: - Response types

private struct TokenResponse: Decodable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int?
}

/// Google Fit aggregate endpoint response. Time fields come back as strings,
/// hence the custom decoding.
private struct AggregateResponse: Decodable {
    let bucket: [Bucket]

    struct Bucket: Decodable {
        let startTimeMillis: Int64
        let endTimeMillis: Int64
        let dataset: [Dataset]

        enum CodingKeys: String, CodingKey {
            case startTimeMillis, endTimeMillis, dataset
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            startTimeMillis = try Self.decodeFlexInt64(c, key: .startTimeMillis)
            endTimeMillis   = try Self.decodeFlexInt64(c, key: .endTimeMillis)
            dataset         = try c.decode([Dataset].self, forKey: .dataset)
        }
        private static func decodeFlexInt64(
            _ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys
        ) throws -> Int64 {
            if let s = try? c.decode(String.self, forKey: key) { return Int64(s) ?? 0 }
            return try c.decode(Int64.self, forKey: key)
        }
    }

    struct Dataset: Decodable { let point: [Point] }

    struct Point: Decodable {
        let startTimeNanos: Int64
        let endTimeNanos: Int64
        let value: [Value]

        enum CodingKeys: String, CodingKey {
            case startTimeNanos, endTimeNanos, value
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            startTimeNanos = Self.flex(c, .startTimeNanos)
            endTimeNanos   = Self.flex(c, .endTimeNanos)
            value          = (try? c.decode([Value].self, forKey: .value)) ?? []
        }
        private static func flex(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> Int64 {
            if let s = try? c.decode(String.self, forKey: k) { return Int64(s) ?? 0 }
            return (try? c.decode(Int64.self, forKey: k)) ?? 0
        }
    }

    struct Value: Decodable {
        let intVal: Int?
        let fpVal: Double?
    }
}

// MARK: - Base64-URL encoding (no padding, URL-safe alphabet)

private extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Presentation anchor for ASWebAuthenticationSession

private final class AuthAnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = AuthAnchorProvider()
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? ASPresentationAnchor()
    }
}

// MARK: - Environment

import SwiftUI

private struct GoogleHealthServiceKey: EnvironmentKey {
    static let defaultValue: GoogleHealthService? = nil
}

extension EnvironmentValues {
    var googleHealth: GoogleHealthService? {
        get { self[GoogleHealthServiceKey.self] }
        set { self[GoogleHealthServiceKey.self] = newValue }
    }
}
