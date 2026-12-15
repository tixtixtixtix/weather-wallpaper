import Foundation
import WeatherCore

/// Open-Meteo's public, keyless endpoint for eligible non-commercial use.
/// Data: CC BY 4.0. Commercial distribution must use an appropriately licensed endpoint.
actor WeatherClient {
    static let allowedHost = "api.open-meteo.com"
    static let maxResponseBytes = 512 * 1024
    static let maxHourlyCount = 48

    private let session: URLSession
    private let ownsSession: Bool
    private var unsupportedLayerCities: Set<String> = []

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            self.session = Self.makeHardenedSession()
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    static func makeHardenedConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.waitsForConnectivity = false
        return config
    }

    static func makeHardenedSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let config = makeHardenedConfiguration()
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        return URLSession(
            configuration: config,
            delegate: WeatherSessionDelegate(),
            delegateQueue: nil
        )
    }

    static func isAllowedResponseURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        let raw = url.absoluteString
        guard !raw.isEmpty,
              !raw.contains("\\"),
              raw.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        guard url.scheme?.lowercased() == "https",
              components.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              components.user == nil, components.password == nil else {
            return false
        }
        if let port = url.port ?? components.port, port != 443 {
            return false
        }
        guard let urlHost = url.host,
              let compHost = components.host,
              urlHost.lowercased() == allowedHost,
              compHost.lowercased() == allowedHost,
              !urlHost.hasSuffix(".") else {
            return false
        }
        let decodedPath = components.path.removingPercentEncoding ?? components.path
        if decodedPath.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
            return false
        }
        return components.path.hasPrefix("/v1/")
    }

    static func requestURL(for city: City, includeCloudLayers: Bool = true) throws -> URL {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        let layers = includeCloudLayers ? ",cloud_cover_low,cloud_cover_mid,cloud_cover_high" : ""
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(city.latitude)),
            URLQueryItem(name: "longitude", value: String(city.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,precipitation,weather_code,cloud_cover,wind_speed_10m,wind_direction_10m,visibility,is_day" + layers),
            URLQueryItem(name: "hourly", value: "temperature_2m,precipitation_probability,weather_code,is_day" + layers),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            URLQueryItem(name: "temperature_unit", value: "celsius"),
            URLQueryItem(name: "wind_speed_unit", value: "ms"),
            URLQueryItem(name: "precipitation_unit", value: "mm"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "timezone", value: "GMT"),
            URLQueryItem(name: "forecast_days", value: "6"),
            URLQueryItem(name: "forecast_hours", value: "7"),
            URLQueryItem(name: "past_hours", value: "1")
        ]
        guard let url = components.url else { throw WeatherFailure.invalidResponse }
        return url
    }

    func fetch(for city: City) async throws -> WeatherSnapshot {
        try await fetch(for: city, includeCloudLayers: !unsupportedLayerCities.contains(city.id))
    }

    private func fetch(for city: City, includeCloudLayers: Bool) async throws -> WeatherSnapshot {
        var request = URLRequest(url: try Self.requestURL(for: city, includeCloudLayers: includeCloudLayers))
        request.timeoutInterval = 25
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse,
              Self.isAllowedResponseURL(response.url) else {
            throw WeatherFailure.invalidResponse
        }
        if (300..<400).contains(response.statusCode) {
            throw WeatherFailure.invalidResponse
        }
        if response.expectedContentLength > Int64(Self.maxResponseBytes) {
            throw WeatherFailure.invalidResponse
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(response.expectedContentLength), Self.maxResponseBytes))
        }
        for try await byte in bytes {
            guard data.count < Self.maxResponseBytes else {
                throw WeatherFailure.invalidResponse
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        if response.statusCode == 400 && includeCloudLayers && Self.isUnsupportedCloudLayerResponse(data) {
            // Specialist fields must never prevent the core weather request from succeeding.
            unsupportedLayerCities.insert(city.id)
            return try await fetch(for: city, includeCloudLayers: false)
        }
        guard (200..<300).contains(response.statusCode) else { throw WeatherFailure.http(response.statusCode) }
        return try Self.decode(data, for: city, fetchedAt: Date())
    }

    static func isUnsupportedCloudLayerResponse(_ data: Data) -> Bool {
        struct APIError: Decodable { let reason: String }
        guard let error = try? JSONDecoder().decode(APIError.self, from: data) else { return false }
        return ["cloud_cover_low", "cloud_cover_mid", "cloud_cover_high"].contains { error.reason.contains($0) }
    }

    /// Single-pass JSON decode off the main thread; malformed optional cloud-layer fields
    /// are ignored lossily without discarding valid weather data.
    static func decode(_ data: Data, for city: City, fetchedAt now: Date) throws -> WeatherSnapshot {
        guard data.count <= Self.maxResponseBytes else { throw WeatherFailure.invalidResponse }
        let response = try JSONDecoder().decode(ForecastResponse.self, from: data)
        let current = response.current
        let hours = response.hourly
        guard (60...3600).contains(current.interval),
              current.time.isFinite, abs(current.time) < 1e12,
              current.temperature_2m.isFinite, (-120...100).contains(current.temperature_2m),
              current.cloud_cover.isFinite,
              current.precipitation.isFinite,
              current.wind_speed_10m.isFinite, current.wind_speed_10m <= 200,
              current.wind_direction_10m.isFinite,
              current.visibility.map({ $0.isFinite && $0 <= 1_000_000 }) ?? true,
              hours.time.count <= Self.maxHourlyCount,
              hours.time.count == hours.temperature_2m.count,
              hours.time.count == hours.weather_code.count,
              hours.time.count == hours.precipitation_probability.count,
              hours.time.count == hours.is_day.count else { throw WeatherFailure.invalidResponse }
        let precipitationRate = max(0, current.precipitation) * 3600 / Double(current.interval)
        guard precipitationRate.isFinite, precipitationRate <= 2_000 else {
            throw WeatherFailure.invalidResponse
        }
        let code = WeatherCode(current.weather_code)
        let currentDate = Date(timeIntervalSince1970: current.time)
        var cloudLayers = current.layerCoverage(at: currentDate)
        if cloudLayers == nil {
            // Only an hour at/before the current condition's valid time may describe its sky.
            for i in hours.time.indices.reversed() where hours.time[i].isFinite && abs(hours.time[i]) < 1e12 && hours.time[i] <= current.time && current.time - hours.time[i] <= 3600 {
                if let value = hours.layerCoverage(at: Date(timeIntervalSince1970: hours.time[i]), index: i) {
                    cloudLayers = value; break
                }
            }
        }
        var outlook: [HourlyOutlook] = []
        outlook.reserveCapacity(6)
        for i in hours.time.indices where outlook.count < 6 {
            guard hours.time[i].isFinite, abs(hours.time[i]) < 1e12 else {
                throw WeatherFailure.invalidResponse
            }
            let date = Date(timeIntervalSince1970: hours.time[i])
            guard date > now, let temperature = hours.temperature_2m[i],
                  temperature.isFinite, (-120...100).contains(temperature),
                  let rawCode = hours.weather_code[i] else { continue }
            let condition = WeatherCode(rawCode)
            let rawProbability = hours.precipitation_probability[i] ?? 0
            let chance = rawProbability.isFinite ? max(0, min(1, rawProbability / 100)) : 0
            outlook.append(HourlyOutlook(date: date, kind: condition.kind,
                symbolName: condition.symbol(isDaylight: hours.is_day[i] != 0),
                temperatureCelsius: temperature,
                precipitationChance: chance))
        }
        let defaultVisibility: Double = code.kind == .fog ? 1000 : 10_000
        let safeVisibility = min(100_000, max(0, current.visibility ?? defaultVisibility))
        let dailyRange = response.daily?.validatedRange(for: currentDate, in: city.timeZone)
        let dailyForecast = response.daily?.validatedOutlooks(startingAt: currentDate, in: city.timeZone, limit: 5)
        return WeatherSnapshot(
            cityID: city.id, observedAt: currentDate, fetchedAt: now,
            expiresAt: now.addingTimeInterval(15 * 60), kind: code.kind,
            conditionDescription: code.description, symbolName: code.symbol(isDaylight: current.is_day != 0),
            temperatureCelsius: current.temperature_2m, cloudCover: max(0, min(1, current.cloud_cover / 100)),
            // Current sums cover `interval` seconds (usually 900), not a full hour.
            precipitationMillimetersPerHour: precipitationRate,
            windMetersPerSecond: max(0, current.wind_speed_10m), windDirectionDegrees: current.wind_direction_10m,
            visibilityMeters: safeVisibility,
            hourly: outlook, provider: .openMeteo, cloudLayers: cloudLayers, weatherCode: current.weather_code,
            dailyHighCelsius: dailyRange?.high, dailyLowCelsius: dailyRange?.low,
            daily: dailyForecast?.isEmpty == false ? dailyForecast : nil
        )
    }
}

private final class WeatherSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              WeatherClient.isAllowedResponseURL(targetURL) else {
            completionHandler(nil)
            return
        }
        var sanitized = URLRequest(url: targetURL)
        sanitized.httpMethod = "GET"
        sanitized.timeoutInterval = request.timeoutInterval
        sanitized.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        sanitized.setValue("application/json", forHTTPHeaderField: "Accept")
        completionHandler(sanitized)
    }
}

private struct ForecastResponse: Decodable {
    let current: Current
    let hourly: Hourly
    let daily: Daily?

    private enum CodingKeys: String, CodingKey {
        case current, hourly, daily
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        current = try c.decode(Current.self, forKey: .current)
        hourly = try c.decode(Hourly.self, forKey: .hourly)
        // Daily extremes decode lossily so malformed optional fields never break core weather.
        daily = try? c.decodeIfPresent(Daily.self, forKey: .daily)
    }

    struct Daily: Decodable {
        let time: [Double]?
        let weather_code: [Int?]?
        let temperature_2m_max: [Double?]?
        let temperature_2m_min: [Double?]?
        let precipitation_probability_max: [Double?]?

        private enum CodingKeys: String, CodingKey {
            case time, weather_code, temperature_2m_max, temperature_2m_min, precipitation_probability_max
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = try? c.decodeIfPresent([Double].self, forKey: .time)
            weather_code = try? c.decodeIfPresent([Int?].self, forKey: .weather_code)
            temperature_2m_max = try? c.decodeIfPresent([Double?].self, forKey: .temperature_2m_max)
            temperature_2m_min = try? c.decodeIfPresent([Double?].self, forKey: .temperature_2m_min)
            precipitation_probability_max = try? c.decodeIfPresent([Double?].self, forKey: .precipitation_probability_max)
        }

        private func matchingStartIndex(for currentDate: Date, in timeZone: TimeZone, count: Int) -> Int {
            guard let times = time, times.count >= count else { return 0 }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let targetDay = calendar.dateComponents([.year, .month, .day], from: currentDate)
            for idx in 0..<count where times[idx].isFinite && abs(times[idx]) < 1e12 {
                // Open-Meteo daily timestamps mark 00:00 of the requested day; offset +12h
                // avoids boundary skew when matching against the city's local calendar day.
                let midday = Date(timeIntervalSince1970: times[idx] + 12 * 3600)
                let day = calendar.dateComponents([.year, .month, .day], from: midday)
                if day == targetDay {
                    return idx
                }
            }
            return 0
        }

        func validatedRange(for currentDate: Date, in timeZone: TimeZone) -> (high: Double, low: Double)? {
            guard let maxValues = temperature_2m_max, let minValues = temperature_2m_min else {
                return nil
            }
            let count = min(maxValues.count, minValues.count)
            guard count > 0 else { return nil }

            let targetIndex = matchingStartIndex(for: currentDate, in: timeZone, count: count)
            guard let rawHigh = maxValues[targetIndex],
                  let rawLow = minValues[targetIndex],
                  rawHigh.isFinite, (-120...100).contains(rawHigh),
                  rawLow.isFinite, (-120...100).contains(rawLow) else {
                return nil
            }
            return (max(rawHigh, rawLow), min(rawHigh, rawLow))
        }

        func validatedOutlooks(startingAt currentDate: Date, in timeZone: TimeZone, limit: Int) -> [DailyOutlook] {
            guard let maxValues = temperature_2m_max, let minValues = temperature_2m_min else {
                return []
            }
            let count = min(maxValues.count, minValues.count)
            guard count > 0, limit > 0 else { return [] }

            let startIndex = matchingStartIndex(for: currentDate, in: timeZone, count: count)
            var outlooks: [DailyOutlook] = []
            outlooks.reserveCapacity(min(limit, count - startIndex))

            for idx in startIndex..<count where outlooks.count < limit {
                guard let rawHigh = maxValues[idx],
                      let rawLow = minValues[idx],
                      rawHigh.isFinite, (-120...100).contains(rawHigh),
                      rawLow.isFinite, (-120...100).contains(rawLow) else {
                    continue
                }
                let dayDate: Date
                if let times = time, times.indices.contains(idx), times[idx].isFinite, abs(times[idx]) < 1e12 {
                    dayDate = Date(timeIntervalSince1970: times[idx] + 12 * 3600)
                } else {
                    dayDate = currentDate.addingTimeInterval(Double(idx - startIndex) * 86_400)
                }
                let rawCode = (weather_code?.indices.contains(idx) == true ? weather_code?[idx] : nil) ?? 2
                let condition = WeatherCode(rawCode)
                let rawPrecip = (precipitation_probability_max?.indices.contains(idx) == true ? precipitation_probability_max?[idx] : nil) ?? 0
                let precipChance = rawPrecip.isFinite ? max(0, min(1, rawPrecip / 100)) : 0
                outlooks.append(DailyOutlook(
                    date: dayDate,
                    kind: condition.kind,
                    symbolName: condition.symbol(isDaylight: true),
                    highCelsius: rawHigh,
                    lowCelsius: rawLow,
                    precipitationChance: precipChance
                ))
            }
            return outlooks
        }
    }

    struct Current: Decodable {
        let time: Double
        let interval: Int
        let temperature_2m: Double
        let precipitation: Double
        let weather_code: Int
        let cloud_cover: Double
        let wind_speed_10m: Double
        let wind_direction_10m: Double
        let visibility: Double?
        let is_day: Int
        let cloud_cover_low: Double?
        let cloud_cover_mid: Double?
        let cloud_cover_high: Double?

        private enum CodingKeys: String, CodingKey {
            case time, interval, temperature_2m, precipitation, weather_code, cloud_cover
            case wind_speed_10m, wind_direction_10m, visibility, is_day
            case cloud_cover_low, cloud_cover_mid, cloud_cover_high
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = try c.decode(Double.self, forKey: .time)
            interval = try c.decode(Int.self, forKey: .interval)
            temperature_2m = try c.decode(Double.self, forKey: .temperature_2m)
            precipitation = try c.decode(Double.self, forKey: .precipitation)
            weather_code = try c.decode(Int.self, forKey: .weather_code)
            cloud_cover = try c.decode(Double.self, forKey: .cloud_cover)
            wind_speed_10m = try c.decode(Double.self, forKey: .wind_speed_10m)
            wind_direction_10m = try c.decode(Double.self, forKey: .wind_direction_10m)
            visibility = try c.decodeIfPresent(Double.self, forKey: .visibility)
            is_day = try c.decode(Int.self, forKey: .is_day)
            // Specialist cloud-layer fields decode lossily so malformed types never fail core weather.
            cloud_cover_low = try? c.decode(Double.self, forKey: .cloud_cover_low)
            cloud_cover_mid = try? c.decode(Double.self, forKey: .cloud_cover_mid)
            cloud_cover_high = try? c.decode(Double.self, forKey: .cloud_cover_high)
        }

        func layerCoverage(at date: Date) -> CloudLayerCoverage? {
            let value = CloudLayerCoverage(
                validAt: date,
                low: cloud_cover_low.map { $0 / 100 },
                middle: cloud_cover_mid.map { $0 / 100 },
                high: cloud_cover_high.map { $0 / 100 }
            )
            return value.hasKnownLayer ? value : nil
        }
    }

    struct Hourly: Decodable {
        let time: [Double]
        let temperature_2m: [Double?]
        let precipitation_probability: [Double?]
        let weather_code: [Int?]
        let is_day: [Int?]
        let cloud_cover_low: [Double?]?
        let cloud_cover_mid: [Double?]?
        let cloud_cover_high: [Double?]?

        private enum CodingKeys: String, CodingKey {
            case time, temperature_2m, precipitation_probability, weather_code, is_day
            case cloud_cover_low, cloud_cover_mid, cloud_cover_high
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = try c.decode([Double].self, forKey: .time)
            temperature_2m = try c.decode([Double?].self, forKey: .temperature_2m)
            precipitation_probability = try c.decode([Double?].self, forKey: .precipitation_probability)
            weather_code = try c.decode([Int?].self, forKey: .weather_code)
            is_day = try c.decode([Int?].self, forKey: .is_day)
            cloud_cover_low = try? c.decode([Double?].self, forKey: .cloud_cover_low)
            cloud_cover_mid = try? c.decode([Double?].self, forKey: .cloud_cover_mid)
            cloud_cover_high = try? c.decode([Double?].self, forKey: .cloud_cover_high)
        }

        func layerCoverage(at date: Date, index: Int) -> CloudLayerCoverage? {
            func fraction(_ values: [Double?]?) -> Double? {
                guard let values, values.indices.contains(index), let value = values[index] else { return nil }
                return value / 100
            }
            let value = CloudLayerCoverage(
                validAt: date,
                low: fraction(cloud_cover_low),
                middle: fraction(cloud_cover_mid),
                high: fraction(cloud_cover_high)
            )
            return value.hasKnownLayer ? value : nil
        }
    }
}
