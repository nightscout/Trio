import Foundation

/// Where the watch uploads the readings it takes from the sensor itself (Read on Apple Watch) while the phone's have
/// stopped: the phone's Nightscout address and the SHA-1 of its API secret, the form Nightscout's `api-secret` header
/// takes. The secret itself stays on the phone.
struct WatchNightscoutCredentials: Codable, Hashable, Sendable {
    static let urlKey = "url"
    static let secretHashKey = "secretHash"

    let url: URL
    let secretHash: String

    init(url: URL, secretHash: String) {
        self.url = url
        self.secretHash = secretHash
    }

    /// From the phone's watch state; nil for an empty dictionary, which tells the watch to forget them.
    init?(dictionary: [String: String]) {
        guard let string = dictionary[Self.urlKey], let url = URL(string: string), url.host != nil,
              let secretHash = dictionary[Self.secretHashKey], !secretHash.isEmpty
        else { return nil }
        self.init(url: url, secretHash: secretHash)
    }

    var dictionary: [String: String] {
        [Self.urlKey: url.absoluteString, Self.secretHashKey: secretHash]
    }
}
