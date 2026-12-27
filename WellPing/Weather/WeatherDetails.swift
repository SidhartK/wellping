import Foundation

/// One day's weather, as stored in `LogEvent.detailsJSON`.
///
/// Six numbers rather than six columns on a table shared by thirteen signals —
/// see `LogEvent.detailsJSON` for why that trade was made.
struct WeatherDetails: Codable, Hashable, Sendable {
    var sunshineHours: Double?
    var daylightHours: Double?
    var cloudCoverPercent: Double?
    var tempMaxC: Double?
    var tempMinC: Double?
    var precipitationMM: Double?
    /// WMO code, kept raw so a future build can re-bucket old rows.
    var weatherCode: Int?
    var latitude: Double?
    var longitude: Double?
    /// Local fractional hours (6.87 = 06:52). Nil on rows stored before hourly data.
    var sunriseHour: Double?
    var sunsetHour: Double?
    /// One entry per local clock hour. Nil on rows stored before hourly data.
    var hourly: [HourlyWeather]?

    struct HourlyWeather: Codable, Hashable, Sendable {
        /// Local clock hour, 0–23.
        var hour: Int
        var weatherCode: Int?
        var cloudCoverPercent: Double?
        var precipitationMM: Double?
        var isDay: Bool?

        /// "Not rainy or cloudy": no measurable precipitation, no fog/rain/snow
        /// code, and cloud cover below 50% (at most 4 oktas — "partly cloudy").
        /// Without a cloud-cover reading, WMO codes 0–2 stand in for it.
        var isSunny: Bool {
            if let precipitationMM, precipitationMM >= 0.1 { return false }
            if let weatherCode {
                switch WeatherCondition.from(wmoCode: weatherCode) {
                case .rain, .snow, .fog: return false
                case .clear, .cloudy: break
                }
            }
            if let cloudCoverPercent { return cloudCoverPercent < 50 }
            if let weatherCode { return weatherCode <= 2 }
            return false
        }
    }

    /// Share of each clock hour that was daylight *and* sunny, 0–1, 24 entries.
    ///
    /// Daylight comes from sunrise/sunset when known so the edge hours count
    /// fractionally; otherwise from the hourly `is_day` flag.
    var sunlightByHour: [Double]? {
        guard let hourly, !hourly.isEmpty else { return nil }
        var weights = Array(repeating: 0.0, count: 24)
        for entry in hourly where (0..<24).contains(entry.hour) && entry.isSunny {
            weights[entry.hour] = daylightShare(ofHour: entry.hour, isDay: entry.isDay)
        }
        return weights
    }

    /// Daylight hours that were not rainy or cloudy.
    var sunlightHours: Double? {
        sunlightByHour?.reduce(0, +)
    }

    /// Sunlight, or — on rows stored before hourly data — Open-Meteo's
    /// `sunshine_duration`, the nearest daily equivalent.
    var sunlightHoursOrEstimate: Double? {
        sunlightHours ?? sunshineHours
    }

    var hasHourly: Bool { !(hourly ?? []).isEmpty }

    private func daylightShare(ofHour hour: Int, isDay: Bool?) -> Double {
        if let sunriseHour, let sunsetHour, sunsetHour > sunriseHour {
            let lo = max(Double(hour), sunriseHour)
            let hi = min(Double(hour + 1), sunsetHour)
            return max(0, min(1, hi - lo))
        }
        return isDay == true ? 1 : 0
    }

    /// Sunshine as a share of the daylight available.
    ///
    /// This, not `sunshineHours`, is the predictor the sunshine hypothesis uses:
    /// eight sunny hours out of nine in December is a brilliant day, eight out of
    /// sixteen in June is a mediocre one, and raw hours cannot tell them apart.
    var sunshineFraction: Double? {
        guard let sunshineHours, let daylightHours, daylightHours > 0 else { return nil }
        return min(1, max(0, sunshineHours / daylightHours))
    }
}

/// Coarse weather buckets, from a WMO code.
///
/// Deliberately five categories rather than the full WMO table: with a few weeks
/// of days, "was it sunny" is answerable and "was it light drizzle versus
/// moderate drizzle" is not.
enum WeatherCondition: String, CaseIterable, Codable, Sendable {
    case clear
    case cloudy
    case fog
    case rain
    case snow

    var label: String { rawValue }

    var symbol: String {
        switch self {
        case .clear:  return "sun.max.fill"
        case .cloudy: return "cloud.fill"
        case .fog:    return "cloud.fog.fill"
        case .rain:   return "cloud.rain.fill"
        case .snow:   return "cloud.snow.fill"
        }
    }

    /// WMO 4677 weather codes, as returned by Open-Meteo's `weather_code`.
    static func from(wmoCode code: Int) -> WeatherCondition {
        switch code {
        case 0, 1:              return .clear      // clear, mainly clear
        case 2, 3:              return .cloudy     // partly cloudy, overcast
        case 45, 48:            return .fog
        case 51...67, 80...82:  return .rain       // drizzle, rain, showers
        case 71...77, 85, 86:   return .snow
        case 95...99:           return .rain       // thunderstorm
        default:                return .cloudy
        }
    }
}
