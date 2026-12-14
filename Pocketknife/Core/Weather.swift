import Foundation
import Observation
import PocketknifeKit

/// Current weather for the menu header, from Open-Meteo (free, no account or API key).
///
/// Location is a city name set in Settings ▸ Appearance ▸ Weather (default Kathmandu), not
/// Location Services: Pocketknife promises macOS it never shares your location, so only the
/// city you type is ever sent. Refreshes at most every 15 minutes, when the menu opens.
@Observable
@MainActor
final class WeatherService {
    static let shared = WeatherService()

    enum Unit: String, CaseIterable, Identifiable {
        case celsius
        case fahrenheit

        var id: String { rawValue }
        var title: String { self == .celsius ? "°C" : "°F" }
    }

    struct Place: Codable, Equatable {
        var name: String
        var region: String?
        var country: String?
        var latitude: Double
        var longitude: Double

        var displayName: String {
            [name, region == name ? nil : region, country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    struct Conditions: Equatable {
        var temperature: Double
        var feelsLike: Double
        var high: Double
        var low: Double
        var humidity: Int
        var windSpeed: Double
        var code: Int
        var isDay: Bool
        var fetchedAt: Date

        var symbol: String { WeatherCode.symbol(code, isDay: isDay) }
        var description: String { WeatherCode.description(code) }
    }

    enum Status: Equatable {
        case idle
        case loading
        case failed(String)
    }

    // MARK: Settings

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            if isEnabled { refreshIfStale() }
        }
    }

    var unit: Unit {
        didSet {
            guard unit != oldValue else { return }
            UserDefaults.standard.set(unit.rawValue, forKey: Keys.unit)
            refresh()
        }
    }

    /// The city as the user typed it. Resolved to `place` by `setCity(_:)`.
    private(set) var cityQuery: String

    private(set) var place: Place? {
        didSet {
            if let place, let data = try? JSONEncoder().encode(place) {
                UserDefaults.standard.set(data, forKey: Keys.place)
            }
        }
    }

    // MARK: State

    private(set) var conditions: Conditions?
    private(set) var status: Status = .idle

    private static let staleAfter: TimeInterval = 15 * 60
    private static let defaultCity = "Kathmandu"

    private enum Keys {
        static let enabled = "weather.enabled"
        static let unit = "weather.unit"
        static let city = "weather.city"
        static let place = "weather.place"
    }

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        unit = Unit(rawValue: defaults.string(forKey: Keys.unit) ?? "") ?? .celsius
        cityQuery = defaults.string(forKey: Keys.city) ?? Self.defaultCity
        if let data = defaults.data(forKey: Keys.place) {
            place = try? JSONDecoder().decode(Place.self, from: data)
        }
    }

    // MARK: Actions

    /// Looks the city up and, if found, switches the weather to it.
    /// Returns an error message to show next to the field, or nil on success.
    @discardableResult
    func setCity(_ query: String) async -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Enter a city name." }
        do {
            guard let found = try await Self.geocode(trimmed) else {
                return "Couldn't find “\(trimmed)”."
            }
            cityQuery = trimmed
            UserDefaults.standard.set(trimmed, forKey: Keys.city)
            place = found
            conditions = nil
            await load()
            return nil
        } catch {
            return "Couldn't reach the weather service."
        }
    }

    /// Call when the menu opens: fetches only if the reading is missing or older than 15 minutes.
    func refreshIfStale() {
        guard isEnabled, status != .loading else { return }
        if let conditions, Date.now.timeIntervalSince(conditions.fetchedAt) < Self.staleAfter { return }
        refresh()
    }

    func refresh() {
        guard isEnabled else { return }
        Task { await load() }
    }

    private func load() async {
        status = .loading
        do {
            if place == nil {
                place = try await Self.geocode(cityQuery)
            }
            guard let place else {
                status = .failed("Couldn't find “\(cityQuery)”. Change the city in Settings.")
                return
            }
            conditions = try await Self.forecast(for: place, unit: unit)
            status = .idle
        } catch {
            status = .failed("Weather unavailable. Check your connection.")
        }
    }

    func formatted(_ value: Double) -> String {
        "\(Int(value.rounded()))°"
    }

    var windUnit: String { unit == .celsius ? "km/h" : "mph" }

    // MARK: Open-Meteo

    private static func geocode(_ query: String) async throws -> Place? {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "name", value: query),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json"),
        ]
        struct Response: Decodable {
            struct Result: Decodable {
                let name: String
                let latitude: Double
                let longitude: Double
                let country: String?
                let admin1: String?
            }
            let results: [Result]?
        }
        let response: Response = try await fetch(components.url!)
        guard let first = response.results?.first else { return nil }
        return Place(name: first.name, region: first.admin1, country: first.country,
                     latitude: first.latitude, longitude: first.longitude)
    }

    private static func forecast(for place: Place, unit: Unit) async throws -> Conditions {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,is_day,wind_speed_10m"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "forecast_days", value: "1"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "temperature_unit", value: unit.rawValue),
            URLQueryItem(name: "wind_speed_unit", value: unit == .celsius ? "kmh" : "mph"),
        ]
        struct Response: Decodable {
            struct Current: Decodable {
                let temperature_2m: Double
                let apparent_temperature: Double
                let relative_humidity_2m: Int
                let weather_code: Int
                let is_day: Int
                let wind_speed_10m: Double
            }
            struct Daily: Decodable {
                let temperature_2m_max: [Double]
                let temperature_2m_min: [Double]
            }
            let current: Current
            let daily: Daily
        }
        let response: Response = try await fetch(components.url!)
        let current = response.current
        return Conditions(
            temperature: current.temperature_2m,
            feelsLike: current.apparent_temperature,
            high: response.daily.temperature_2m_max.first ?? current.temperature_2m,
            low: response.daily.temperature_2m_min.first ?? current.temperature_2m,
            humidity: current.relative_humidity_2m,
            windSpeed: current.wind_speed_10m,
            code: current.weather_code,
            isDay: current.is_day == 1,
            fetchedAt: .now
        )
    }

    private static func fetch<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// WMO weather interpretation codes, as returned by Open-Meteo.
enum WeatherCode {
    static func symbol(_ code: Int, isDay: Bool) -> String {
        switch code {
        case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51, 53, 55, 56, 57: "cloud.drizzle.fill"
        case 61, 63, 66, 80, 81: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 65, 67, 82: "cloud.heavyrain.fill"
        case 71, 73, 75, 77, 85, 86: "cloud.snow.fill"
        case 95: "cloud.bolt.rain.fill"
        case 96, 99: "cloud.bolt.fill"
        default: "cloud.fill"
        }
    }

    static func description(_ code: Int) -> String {
        switch code {
        case 0: "Clear"
        case 1: "Mostly clear"
        case 2: "Partly cloudy"
        case 3: "Overcast"
        case 45, 48: "Fog"
        case 51, 53, 55: "Drizzle"
        case 56, 57: "Freezing drizzle"
        case 61: "Light rain"
        case 63: "Rain"
        case 65: "Heavy rain"
        case 66, 67: "Freezing rain"
        case 71: "Light snow"
        case 73: "Snow"
        case 75: "Heavy snow"
        case 77: "Snow grains"
        case 80, 81: "Rain showers"
        case 82: "Heavy showers"
        case 85, 86: "Snow showers"
        case 95: "Thunderstorm"
        case 96, 99: "Thunderstorm with hail"
        default: "Unknown"
        }
    }
}
