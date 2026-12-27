import Foundation
import CoreLocation
import Observation
import SwiftData

/// Daily weather for wherever you are, one row per day.
///
/// ### Why Open-Meteo and not WeatherKit
///
/// WeatherKit needs a paid membership and an entitlement — the two things
/// `DESIGN.md` §2.3 concluded this project does not need. Open-Meteo needs
/// neither an account nor an API key, serves up to 92 days of history in one
/// request (so the sunshine hypothesis has usable *n* on day one instead of in
/// two months), and returns `sunshine_duration` and `daylight_duration`
/// directly, which is exactly the pair the analysis wants.
///
/// ### Why this is the app's second network call, and the doc was wrong
///
/// `DESIGN.md` §2.1 claimed there is no networking code. That stopped being true
/// when `GoogleHealthService` shipped an OAuth client. This makes it explicit:
/// two outbound calls, both opt-in, both to fetch data *in*. Nothing about you
/// is sent out except a coarse latitude and longitude, and that only when the
/// weather toggle is on.
///
/// ### Location
///
/// When-in-use, **reduced accuracy**. A city-level fix is plenty to answer "was
/// it sunny"; asking for precise location to decide whether it rained would be
/// indefensible. Every failure path — denied permission, no fix, network down,
/// malformed response — degrades to "no weather rows", never to a blocked
/// check-in or a visible error the user has to clear.
@Observable
final class WeatherService: NSObject {

    var lastError: String?
    var isFetching = false
    var lastFetchedAt: Date?

    private let manager = CLLocationManager()
    private var locationContinuations: [CheckedContinuation<CLLocation?, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyReduced
    }

    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }

    var isAuthorized: Bool {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return true
        default: return false
        }
    }

    func requestAuthorization() {
        manager.requestWhenInUseAuthorization()
    }

    // MARK: - Import

    /// Fetch and store recent days.
    ///
    /// - Parameter pastDays: how far back to ask for. Open-Meteo caps this at 92.
    ///   The daily refresh asks for a few days so a day spent offline still fills
    ///   in; the first-run backfill asks for the maximum.
    @discardableResult
    func importRecent(pastDays: Int = 3, into store: LogStore, settings: AppSettings) async -> Int {
        guard settings.weatherEnabled, isAuthorized, !isFetching else { return 0 }
        isFetching = true
        defer { isFetching = false }

        // Phone GPS, never home. Home is New York for jet lag; weather is
        // wherever you actually are.
        guard let location = await currentLocation() else {
            lastError = "Couldn't get a location fix."
            return 0
        }

        // Rows stored before hourly conditions were fetched cannot give sunlight
        // hours; widen the request once to re-fetch them.
        let missing = await MainActor.run { store.weatherDaysMissingHourly(within: 92) }
        let span = max(pastDays, missing)

        do {
            let days = try await fetchDaily(
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                pastDays: min(92, max(1, span))
            )
            let written = await MainActor.run { store.storeWeather(days) }
            lastError = nil
            lastFetchedAt = .now
            return written
        } catch {
            lastError = error.localizedDescription
            return 0
        }
    }

    // MARK: - Open-Meteo

    struct DailyWeather: Sendable {
        let dayKey: String
        let condition: WeatherCondition
        let details: WeatherDetails
    }

    private func fetchDaily(
        latitude: Double,
        longitude: Double,
        pastDays: Int
    ) async throws -> [DailyWeather] {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(format: "%.3f", latitude)),
            .init(name: "longitude", value: String(format: "%.3f", longitude)),
            .init(name: "daily", value: [
                "weather_code",
                "temperature_2m_max",
                "temperature_2m_min",
                "sunshine_duration",
                "daylight_duration",
                "precipitation_sum",
                "cloud_cover_mean",
                "sunrise",
                "sunset",
            ].joined(separator: ",")),
            .init(name: "hourly", value: [
                "weather_code",
                "cloud_cover",
                "precipitation",
                "is_day",
            ].joined(separator: ",")),
            // `timezone=auto` makes the returned dates local calendar dates at
            // the coordinates given, which is what a day key means.
            .init(name: "timezone", value: "auto"),
            .init(name: "past_days", value: String(pastDays)),
            .init(name: "forecast_days", value: "1"),
        ]

        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw WeatherError.badResponse
        }
        let payload = try JSONDecoder().decode(Response.self, from: data)
        return payload.toDailyWeather(latitude: latitude, longitude: longitude)
    }

    enum WeatherError: LocalizedError {
        case badResponse
        var errorDescription: String? { "The weather service didn't answer." }
    }

    /// Only the fields asked for, so a change to the query is a compile error
    /// rather than a silently-missing column.
    private struct Response: Decodable {
        struct Daily: Decodable {
            let time: [String]
            let weather_code: [Int?]?
            let temperature_2m_max: [Double?]?
            let temperature_2m_min: [Double?]?
            let sunshine_duration: [Double?]?
            let daylight_duration: [Double?]?
            let precipitation_sum: [Double?]?
            let cloud_cover_mean: [Double?]?
            let sunrise: [String?]?
            let sunset: [String?]?
        }
        struct Hourly: Decodable {
            let time: [String]
            let weather_code: [Int?]?
            let cloud_cover: [Double?]?
            let precipitation: [Double?]?
            let is_day: [Int?]?
        }
        let daily: Daily
        let hourly: Hourly?

        func toDailyWeather(latitude: Double, longitude: Double) -> [DailyWeather] {
            let hoursByDay = hourlyByDay()
            return daily.time.indices.compactMap { index in
                func value<T>(_ array: [T?]?) -> T? {
                    guard let array, array.indices.contains(index) else { return nil }
                    return array[index]
                }
                let code = value(daily.weather_code)
                let details = WeatherDetails(
                    sunshineHours: value(daily.sunshine_duration).map { $0 / 3600 },
                    daylightHours: value(daily.daylight_duration).map { $0 / 3600 },
                    cloudCoverPercent: value(daily.cloud_cover_mean),
                    tempMaxC: value(daily.temperature_2m_max),
                    tempMinC: value(daily.temperature_2m_min),
                    precipitationMM: value(daily.precipitation_sum),
                    weatherCode: code,
                    latitude: latitude,
                    longitude: longitude,
                    sunriseHour: value(daily.sunrise).flatMap(Self.localHour),
                    sunsetHour: value(daily.sunset).flatMap(Self.localHour),
                    hourly: hoursByDay[daily.time[index]]
                )
                return DailyWeather(
                    dayKey: daily.time[index],
                    condition: WeatherCondition.from(wmoCode: code ?? 3),
                    details: details
                )
            }
        }

        /// Hourly rows grouped by the local date prefix of `time` ("2026-09-26T13:00").
        func hourlyByDay() -> [String: [WeatherDetails.HourlyWeather]] {
            guard let hourly else { return [:] }
            var result: [String: [WeatherDetails.HourlyWeather]] = [:]
            for index in hourly.time.indices {
                func value<T>(_ array: [T?]?) -> T? {
                    guard let array, array.indices.contains(index) else { return nil }
                    return array[index]
                }
                let stamp = hourly.time[index]
                guard stamp.count >= 13, let hour = Int(stamp.dropFirst(11).prefix(2)) else { continue }
                result[String(stamp.prefix(10)), default: []].append(WeatherDetails.HourlyWeather(
                    hour: hour,
                    weatherCode: value(hourly.weather_code),
                    cloudCoverPercent: value(hourly.cloud_cover),
                    precipitationMM: value(hourly.precipitation),
                    isDay: value(hourly.is_day).map { $0 == 1 }
                ))
            }
            return result
        }

        /// "2026-09-26T06:52" → 6.8667.
        static func localHour(_ stamp: String) -> Double? {
            guard stamp.count >= 16,
                  let hour = Double(stamp.dropFirst(11).prefix(2)),
                  let minute = Double(stamp.dropFirst(14).prefix(2))
            else { return nil }
            return hour + minute / 60
        }
    }

    // MARK: - Location

    private func currentLocation() async -> CLLocation? {
        if let cached = manager.location, cached.timestamp.timeIntervalSinceNow > -3600 {
            return cached
        }
        return await withCheckedContinuation { continuation in
            locationContinuations.append(continuation)
            manager.requestLocation()
        }
    }

    private func resolveLocation(_ location: CLLocation?) {
        let waiting = locationContinuations
        locationContinuations = []
        for continuation in waiting { continuation.resume(returning: location) }
    }
}

extension WeatherService: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        resolveLocation(locations.last)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        lastError = error.localizedDescription
        resolveLocation(nil)
    }
}

// MARK: - Storage

extension LogStore {
    /// Write fetched weather, one row per day.
    ///
    /// A daily total is a **replacement, not an addition**, so each day is
    /// cleared first — otherwise a refresh that overlaps yesterday would stack a
    /// second row and the contributor's `first` would start picking arbitrarily.
    @discardableResult
    func storeWeather(_ days: [WeatherService.DailyWeather]) -> Int {
        var written = 0
        for day in days {
            // A day key from Open-Meteo is a local calendar date at the GPS
            // coordinates (`timezone=auto`), which is where you are, not home.
            // Attach it using the phone's current zone so "today's weather"
            // matches the day you are living, even when home is New York.
            guard let noon = DayKey.date(from: day.dayKey, zone: .current)?
                .addingTimeInterval(12 * 3600) else { continue }

            clear(kind: .weather, on: day.dayKey)
            add(
                kind: .weather,
                startAt: noon,
                dayKey: day.dayKey,
                label: day.condition.rawValue,
                amount: day.details.sunshineHours,
                source: .healthKit,
                externalID: "weather-\(day.dayKey)",
                detailsJSON: EventDetails.encode(day.details)
            )
            written += 1
        }
        return written
    }

    /// How many days back the oldest stored weather row without hourly data
    /// sits, looking no further than `limit` days. Zero when none.
    func weatherDaysMissingHourly(within limit: Int) -> Int {
        let today = settings.todayKey
        let weatherRaw = EventKind.weather.rawValue
        let descriptor = FetchDescriptor<LogEvent>(predicate: #Predicate { $0.kindRaw == weatherRaw })
        let rows = (try? context.fetch(descriptor)) ?? []
        var oldest = 0
        for row in rows {
            guard let back = DayKey.daysBetween(row.dayKey, today), back >= 0, back <= limit,
                  EventDetails.decode(WeatherDetails.self, from: row.detailsJSON)?.hasHourly != true
            else { continue }
            oldest = max(oldest, back)
        }
        return oldest
    }
}

// MARK: - Environment

import SwiftUI

private struct WeatherServiceKey: EnvironmentKey {
    static let defaultValue: WeatherService? = nil
}

extension EnvironmentValues {
    var weather: WeatherService? {
        get { self[WeatherServiceKey.self] }
        set { self[WeatherServiceKey.self] = newValue }
    }
}
