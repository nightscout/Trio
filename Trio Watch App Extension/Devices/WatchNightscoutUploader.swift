import Foundation
import Security

actor WatchNightscoutUploader {
    static let shared = WatchNightscoutUploader()

    private static let timeout: TimeInterval = 8
    private static let sameReading: TimeInterval = 150
    private static let keepFor: TimeInterval = 24 * 60 * 60
    private static let batchSize = 100

    private static let pendingKey = "WatchNightscoutUploader.pending"
    private static let keychainService = "org.nightscout.trio.watch.nightscout"
    private static let keychainAccount = "credentials"

    private var credentials: WatchNightscoutCredentials? = WatchNightscoutUploader.loadCredentials()
    private var isUploading = false

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = WatchNightscoutUploader.timeout
        configuration.timeoutIntervalForResource = WatchNightscoutUploader.timeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    func setCredentials(_ new: WatchNightscoutCredentials?) {
        guard new != credentials else { return }
        credentials = new
        Self.saveCredentials(new)
        if new == nil { UserDefaults.standard.removeObject(forKey: Self.pendingKey) }
        WatchLogger.shared.info(
            .data,
            new == nil ? "Nightscout: the watch doesn't upload its readings" :
                "Nightscout: the watch uploads its readings while the phone's have stopped"
        )
    }

    func upload(adding readings: [BloodGlucose], now: Date = Date()) async {
        guard let credentials else { return }
        let pending = Self.merged(Self.loadPending(), readings, now: now)
        Self.savePending(pending)
        guard !pending.isEmpty, !isUploading else { return }
        isUploading = true
        defer { isUploading = false }

        do {
            let since = pending[0].dateString.addingTimeInterval(-Self.sameReading)
            let existing = try await fetchEntryDates(since: since, credentials: credentials)
            let known = { (reading: BloodGlucose) in
                existing.contains { abs($0.timeIntervalSince(reading.dateString)) < Self.sameReading }
            }
            let batch = Array(pending.filter { !known($0) }.prefix(Self.batchSize))
            if !batch.isEmpty {
                try await post(batch, credentials: credentials)
            }
            let uploaded = Set(batch.map(\.dateString))
            let left = Self.loadPending().filter { !uploaded.contains($0.dateString) && !known($0) }
            Self.savePending(left)
            WatchLogger.shared.info(
                .data,
                "Nightscout: \(batch.count) watch reading(s) uploaded, \(pending.count - batch.count - left.count) already there, \(left.count) waiting"
            )
        } catch {
            WatchLogger.shared.warning(.data, "Nightscout: \(pending.count) watch reading(s) waiting, \(Self.describe(error))")
        }
    }

    private func fetchEntryDates(since: Date, credentials: WatchNightscoutCredentials) async throws -> [Date] {
        var components = Self.components(credentials, path: "/api/v1/entries/sgv.json")
        components.queryItems = [
            URLQueryItem(name: "count", value: "400"),
            URLQueryItem(name: "find[dateString][$gte]", value: Formatter.iso8601withFractionalSeconds.string(from: since))
        ]
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.addValue(credentials.secretHash, forHTTPHeaderField: "api-secret")
        let data = try await send(request)
        return try JSONCoding.decoder.decode([BloodGlucose].self, from: data).map(\.dateString)
    }

    private func post(_ readings: [BloodGlucose], credentials: WatchNightscoutCredentials) async throws {
        guard let url = Self.components(credentials, path: "/api/v1/entries.json").url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.addValue(credentials.secretHash, forHTTPHeaderField: "api-secret")
        request.httpBody = try JSONCoding.encoder.encode(readings)
        _ = try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200 ..< 300).contains(http.statusCode) else { throw UploadError.status(http.statusCode) }
        return data
    }

    private static func components(_ credentials: WatchNightscoutCredentials, path: String) -> URLComponents {
        var components = URLComponents()
        components.scheme = credentials.url.scheme
        components.host = credentials.url.host
        components.port = credentials.url.port
        components.path = path
        return components
    }

    private enum UploadError: Error {
        case status(Int)
    }

    private static func describe(_ error: Error) -> String {
        if case let UploadError.status(code) = error {
            return code == 401 ? "Nightscout refused the API secret (401)" : "Nightscout answered \(code)"
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .dataNotAllowed,
                 .internationalRoamingOff,
                 .networkConnectionLost,
                 .notConnectedToInternet:
                return "no connection"
            case .timedOut: return "timed out"
            case .cannotConnectToHost,
                 .cannotFindHost,
                 .dnsLookupFailed:
                return "Nightscout not reachable"
            default: return "network error \(urlError.code.rawValue)"
            }
        }
        return "upload error"
    }

    private static func merged(_ pending: [BloodGlucose], _ new: [BloodGlucose], now: Date) -> [BloodGlucose] {
        let known = Set(pending.map(\.dateString))
        return (pending + new.filter { !known.contains($0.dateString) })
            .filter { now.timeIntervalSince($0.dateString) < keepFor }
            .sorted { $0.dateString < $1.dateString }
    }

    private static func loadPending() -> [BloodGlucose] {
        UserDefaults.standard.data(forKey: pendingKey)
            .flatMap { try? JSONCoding.decoder.decode([BloodGlucose].self, from: $0) } ?? []
    }

    private static func savePending(_ readings: [BloodGlucose]) {
        guard !readings.isEmpty, let data = try? JSONCoding.encoder.encode(readings) else {
            UserDefaults.standard.removeObject(forKey: pendingKey)
            return
        }
        UserDefaults.standard.set(data, forKey: pendingKey)
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
    }

    private static func loadCredentials() -> WatchNightscoutCredentials? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(WatchNightscoutCredentials.self, from: data)
    }

    private static func saveCredentials(_ credentials: WatchNightscoutCredentials?) {
        SecItemDelete(query as CFDictionary)
        guard let credentials, let data = try? JSONEncoder().encode(credentials) else { return }
        var item = query
        item[kSecValueData as String] = data
        // read during background sensor wakes, also while locked
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
