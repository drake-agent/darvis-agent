import CryptoKit
import Foundation

extension Data {
    public var hex: String { map { String(format: "%02x", $0) }.joined() } // pattern-ok:
    public var sha256Hex: String { Data(SHA256.hash(data: self)).hex }
}
