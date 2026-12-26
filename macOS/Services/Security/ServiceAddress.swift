import Foundation

extension URL {
    /// Plain http would expose keys and the meeting's words on a network, so it is only for this Mac.
    var isSafeServiceAddress: Bool {
        guard let host = host(percentEncoded: false), !host.isEmpty else { return false }
        return scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))
    }
}
