import Darwin
import Foundation
import WeatherCore
import XCTest
@testable import WeatherWallpaper

private final class MockWeatherURLProtocol: URLProtocol {
    enum Behavior {
        case success(Data)
        case redirect(URL)
        case oversizedStream(Int)
    }

    private static let lock = NSLock()
    private static var behavior: Behavior = .success(Data())
    private static var requestedURLs: [URL] = []

    static func configure(_ next: Behavior) {
        lock.lock()
        behavior = next
        requestedURLs = []
        lock.unlock()
    }

    static func recordedURLs() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return requestedURLs
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        Self.requestedURLs.append(url)
        let current = Self.behavior
        Self.lock.unlock()

        switch current {
        case let .success(data):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)

        case let .redirect(target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)

        case let .oversizedStream(byteCount):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            let chunk = Data(repeating: 0x20, count: 64 * 1024)
            var sent = 0
            while sent < byteCount {
                let remaining = min(chunk.count, byteCount - sent)
                client?.urlProtocol(self, didLoad: chunk.prefix(remaining))
                sent += remaining
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

final class WeatherClientTests: XCTestCase {
    private let city = City(name: "London", region: "UK", latitude: 51.5074, longitude: -0.1278,
                            timeZoneIdentifier: "Europe/London")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var fixture: Data {
        Data("""
        {"current":{"time":1799999700,"interval":900,"temperature_2m":12.4,"precipitation":0.75,
         "weather_code":63,"cloud_cover":85,"wind_speed_10m":4.2,"wind_direction_10m":240,
         "visibility":7000,"is_day":0},"hourly":{"time":[1800000000,1800003600,1800007200],
         "temperature_2m":[12,11,10],"precipitation_probability":[10,75,100],"weather_code":[63,2,0],"is_day":[0,0,1]}}
        """.utf8)
    }

    @MainActor
    func testProviderNeedsNoAccountAndUsesExplicitUnitsAndUTCTimestamps() throws {
        let url = try WeatherClient.requestURL(for: city)
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(url.host, "api.open-meteo.com")
        XCTAssertNil(query["apikey"])
        XCTAssertEqual(query["timeformat"], "unixtime")
        XCTAssertEqual(query["wind_speed_unit"], "ms")
        XCTAssertEqual(query["forecast_hours"], "7")
        XCTAssertEqual(query["past_hours"], "1")
        XCTAssertEqual(query["forecast_days"], "6")
        XCTAssertEqual(query["daily"], "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max")
        XCTAssertTrue(query["current"]?.contains("cloud_cover_high") == true)
        let fallback = try WeatherClient.requestURL(for: city, includeCloudLayers: false)
        XCTAssertFalse(fallback.absoluteString.contains("cloud_cover_high"))
    }

    @MainActor
    func testCurrentIntervalIsNormalizedToRainfallPerHour() throws {
        let value = try WeatherClient.decode(fixture, for: city, fetchedAt: now)
        XCTAssertEqual(value.provider, .openMeteo)
        XCTAssertEqual(value.kind, .rain)
        XCTAssertEqual(value.precipitationMillimetersPerHour, 3, accuracy: 0.0001)
        XCTAssertEqual(value.cloudCover, 0.85, accuracy: 0.0001)
        XCTAssertEqual(value.windMetersPerSecond, 4.2)
        XCTAssertEqual(value.expiresAt.timeIntervalSince(now), 900)
        XCTAssertEqual(value.hourly.count, 2)
        XCTAssertEqual(value.hourly[0].precipitationChance, 0.75)
        XCTAssertEqual(value.hourly[0].symbolName, "cloud.moon.fill")
        XCTAssertEqual(value.hourly[1].symbolName, "sun.max.fill")
    }

    @MainActor
    func testMalformedIntervalsAndMisalignedHourlyDataAreRejected() throws {
        let zeroInterval = String(decoding: fixture, as: UTF8.self).replacingOccurrences(of: "\"interval\":900", with: "\"interval\":0")
        XCTAssertThrowsError(try WeatherClient.decode(Data(zeroInterval.utf8), for: city, fetchedAt: now))
        let badArray = String(decoding: fixture, as: UTF8.self).replacingOccurrences(of: "[12,11,10]", with: "[12]")
        XCTAssertThrowsError(try WeatherClient.decode(Data(badArray.utf8), for: city, fetchedAt: now))
    }

    @MainActor
    func testCurrentCloudLayersRetainExplicitZeroAndUnknownValues() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var current = try XCTUnwrap(object["current"] as? [String: Any])
        current["cloud_cover_low"] = 0
        current["cloud_cover_mid"] = NSNull()
        current["cloud_cover_high"] = 80
        object["current"] = current
        let value = try WeatherClient.decode(JSONSerialization.data(withJSONObject: object),for: city,fetchedAt: now)
        XCTAssertEqual(value.cloudLayers?.low,0)
        XCTAssertNil(value.cloudLayers?.middle)
        XCTAssertEqual(value.cloudLayers?.high,0.8)
        XCTAssertEqual(value.cloudLayers?.validAt,value.observedAt)
        XCTAssertEqual(value.weatherCode,63)
    }

    @MainActor
    func testHourlyFallbackNeverUsesAFutureCloudLayer() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var hourly = try XCTUnwrap(object["hourly"] as? [String: Any])
        hourly["cloud_cover_low"] = [10,80,90]
        hourly["cloud_cover_mid"] = [20,80,90]
        hourly["cloud_cover_high"] = [70,80,90]
        object["hourly"] = hourly
        let futureOnly = try WeatherClient.decode(JSONSerialization.data(withJSONObject: object),for: city,fetchedAt: now)
        XCTAssertNil(futureOnly.cloudLayers)
        hourly["time"] = [now.timeIntervalSince1970 - 3600,now.timeIntervalSince1970,now.timeIntervalSince1970 + 3600]
        object["hourly"] = hourly
        let aligned = try WeatherClient.decode(JSONSerialization.data(withJSONObject: object),for: city,fetchedAt: now)
        XCTAssertEqual(aligned.cloudLayers?.low,0.1)
        XCTAssertEqual(aligned.cloudLayers?.middle,0.2)
        XCTAssertEqual(aligned.cloudLayers?.high,0.7)
        XCTAssertEqual(aligned.cloudLayers?.validAt,now.addingTimeInterval(-3600))
    }

    @MainActor
    func testMalformedSpecialistFieldsDoNotBreakTheBasicForecast() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var current = try XCTUnwrap(object["current"] as? [String: Any])
        current["cloud_cover_low"] = "unknown"
        current["cloud_cover_mid"] = -20
        current["cloud_cover_high"] = 300
        object["current"] = current
        let value = try WeatherClient.decode(JSONSerialization.data(withJSONObject: object),for: city,fetchedAt: now)
        XCTAssertNil(value.cloudLayers)
        XCTAssertEqual(value.temperatureCelsius,12.4)
        XCTAssertFalse(value.hourly.isEmpty)
        XCTAssertTrue(WeatherClient.isUnsupportedCloudLayerResponse(Data("{\"reason\":\"Invalid variable cloud_cover_high\"}".utf8)))
        XCTAssertFalse(WeatherClient.isUnsupportedCloudLayerResponse(Data("{\"reason\":\"Invalid latitude\"}".utf8)))
    }

    func testErrorsAndOldPreferencesRemainUsable() throws {
        XCTAssertEqual(WeatherFailure(error: URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(WeatherFailure(error: WeatherFailure.http(429)), .http(429))
        let original = Data("""
        {"wallpaperEnabled":true,"wallpaperSource":"preview","appliedKind":"snow","appliedTime":"night",
         "efficientRendering":true,"animationsEnabled":false}
        """.utf8)
        let value = try JSONDecoder().decode(Preferences.self, from: original)
        XCTAssertEqual(value.appliedKind, .snow)
        XCTAssertTrue(value.wallpaperEnabled)
        XCTAssertTrue(value.efficientRendering)
        XCTAssertFalse(value.animationsEnabled)
        XCTAssertNil(value.appliedMoonPhase)
    }

    @MainActor
    func testHardenedSessionAndResponseURLValidation() throws {
        let config = WeatherClient.makeHardenedConfiguration()
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertEqual(config.tlsMinimumSupportedProtocolVersion, .TLSv12)

        XCTAssertTrue(WeatherClient.isAllowedResponseURL(try WeatherClient.requestURL(for: city)))
        XCTAssertFalse(WeatherClient.isAllowedResponseURL(URL(string: "http://api.open-meteo.com/v1/forecast")))
        XCTAssertFalse(WeatherClient.isAllowedResponseURL(URL(string: "https://evil.example/v1/forecast")))
        XCTAssertFalse(WeatherClient.isAllowedResponseURL(URL(string: "https://api.open-meteo.com:8443/v1/forecast")))
        XCTAssertFalse(WeatherClient.isAllowedResponseURL(URL(string: "https://user:pass@api.open-meteo.com/v1/forecast")))
        XCTAssertFalse(WeatherClient.isAllowedResponseURL(URL(string: "https://api.open-meteo.com/v1/../admin")))
    }

    @MainActor
    func testDecodeRejectsExcessiveHourlyEntriesOverflowingPrecipitationAndOversizedPayloads() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var current = try XCTUnwrap(object["current"] as? [String: Any])
        current["precipitation"] = 1e308
        object["current"] = current
        XCTAssertThrowsError(try WeatherClient.decode(JSONSerialization.data(withJSONObject: object), for: city, fetchedAt: now))

        var excessiveHourly = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        let count = WeatherClient.maxHourlyCount + 1
        excessiveHourly["hourly"] = [
            "time": (0..<count).map { now.timeIntervalSince1970 + Double($0 * 3600) },
            "temperature_2m": Array(repeating: 12.0, count: count),
            "precipitation_probability": Array(repeating: 10.0, count: count),
            "weather_code": Array(repeating: 0, count: count),
            "is_day": Array(repeating: 1, count: count)
        ]
        XCTAssertThrowsError(try WeatherClient.decode(JSONSerialization.data(withJSONObject: excessiveHourly), for: city, fetchedAt: now))

        let oversized = Data(repeating: 0x20, count: WeatherClient.maxResponseBytes + 1)
        XCTAssertThrowsError(try WeatherClient.decode(oversized, for: city, fetchedAt: now))
    }

    @MainActor
    func testFetchBlocksOffHostAndHTTPDowngradeRedirectsAndOversizedStreams() async throws {
        let session = WeatherClient.makeHardenedSession(protocolClasses: [MockWeatherURLProtocol.self])
        defer { session.finishTasksAndInvalidate() }
        let client = WeatherClient(session: session)

        // 1. Valid 200 JSON from api.open-meteo.com succeeds.
        MockWeatherURLProtocol.configure(.success(fixture))
        let snapshot = try await client.fetch(for: city)
        XCTAssertEqual(snapshot.cityID, city.id)

        // 2. Off-host HTTPS redirect must be blocked without contacting the redirected host.
        let evilHost = URL(string: "https://evil.example/v1/forecast")!
        MockWeatherURLProtocol.configure(.redirect(evilHost))
        do {
            _ = try await client.fetch(for: city)
            XCTFail("Expected off-host redirect to fail")
        } catch let error as WeatherFailure {
            XCTAssertEqual(error, .invalidResponse)
        }
        XCTAssertFalse(MockWeatherURLProtocol.recordedURLs().contains(where: { $0.host == "evil.example" }))

        // 3. HTTP downgrade redirect must be blocked without sending a cleartext request.
        let httpDowngrade = URL(string: "http://api.open-meteo.com/v1/forecast")!
        MockWeatherURLProtocol.configure(.redirect(httpDowngrade))
        do {
            _ = try await client.fetch(for: city)
            XCTFail("Expected HTTP downgrade redirect to fail")
        } catch let error as WeatherFailure {
            XCTAssertEqual(error, .invalidResponse)
        }
        XCTAssertFalse(MockWeatherURLProtocol.recordedURLs().contains(where: { $0.scheme == "http" }))

        // 4. Mid-stream payload exceeding maxResponseBytes must abort with invalidResponse.
        MockWeatherURLProtocol.configure(.oversizedStream(WeatherClient.maxResponseBytes + 4096))
        do {
            _ = try await client.fetch(for: city)
            XCTFail("Expected oversized streaming response to fail")
        } catch let error as WeatherFailure {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    @MainActor
    func testPersistenceEnforcesPermissionsRejectsSymlinksAndOversizedCache() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeatherPersistenceSec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        let cacheFile = cacheDir.appendingPathComponent("weather-v1.json")
        let snapshot = try WeatherClient.decode(fixture, for: city, fetchedAt: now)

        try Persistence.save(snapshot, to: cacheFile)

        var dirStat = stat()
        XCTAssertEqual(lstat(cacheDir.path, &dirStat), 0)
        XCTAssertEqual(dirStat.st_mode & 0o777, 0o700, "Cache directory must be owner-only (0700)")

        var fileStat = stat()
        XCTAssertEqual(lstat(cacheFile.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600, "Cache file must be owner-only (0600)")

        let reloaded = Persistence.loadSnapshot(for: city, from: cacheFile)
        XCTAssertEqual(reloaded?.cityID, city.id)

        // Symlink must be refused on read (O_NOFOLLOW) and replaced—never followed—on write.
        let targetFile = tempDir.appendingPathComponent("outside-target.json")
        try Data("sentinel".utf8).write(to: targetFile)
        let symlinkFile = cacheDir.appendingPathComponent("symlink-weather.json")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: targetFile)

        XCTAssertNil(Persistence.loadSnapshot(for: city, from: symlinkFile), "Symlink cache file must be rejected")

        try Persistence.save(snapshot, to: symlinkFile)
        XCTAssertEqual(try String(contentsOf: targetFile, encoding: .utf8), "sentinel", "Save must never write through destination symlinks")
        var replacedStat = stat()
        XCTAssertEqual(lstat(symlinkFile.path, &replacedStat), 0)
        XCTAssertEqual(replacedStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(replacedStat.st_mode & 0o777, 0o600)

        // Oversized cache file must be rejected before decoding.
        let oversizedFile = cacheDir.appendingPathComponent("oversized.json")
        try Data(repeating: 0x20, count: Persistence.maxCachedSnapshotBytes + 64).write(to: oversizedFile)
        XCTAssertNil(Persistence.loadSnapshot(for: city, from: oversizedFile))
    }

    @MainActor
    func testLiveOpenMeteoWithoutCredentialsWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["WEATHER_WALLPAPER_LIVE_WEATHER"] == "1" else {
            throw XCTSkip("Set WEATHER_WALLPAPER_LIVE_WEATHER=1 to make one real provider request")
        }
        let value = try await WeatherClient().fetch(for: city)
        XCTAssertEqual(value.provider, .openMeteo)
        XCTAssertEqual(value.cityID, city.id)
        XCTAssertFalse(value.hourly.isEmpty)
        XCTAssertLessThan(abs(value.observedAt.timeIntervalSinceNow), 3600)
        XCTAssertTrue(value.temperatureCelsius.isFinite)
        XCTAssertNotNil(value.cloudLayers, "The live provider should supply optional layer cover")
    }
}
