import Foundation

struct WatchNightscoutCredentials: Codable, Hashable, Sendable {
    static let urlKey = "url"
    static let secretHashKey = "secretHash"

    let url: URL
    let secretHash: String

    init(url: URL, secretHash: String) {
        self.url = url
        self.secretHash = secretHash
    }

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
