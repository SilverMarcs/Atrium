import CryptoKit

extension Digest {
    /// The first `count` bytes, in lowercase hex.
    nonisolated func hexPrefix(_ count: Int) -> String {
        prefix(count).map { $0 < 16 ? "0" + String($0, radix: 16) : String($0, radix: 16) }.joined()
    }
}
