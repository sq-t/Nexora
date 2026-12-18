import Foundation
import CryptoKit

enum NativeError: Error { case invalid, disconnected, timeout, denied, reboot, conflicting, unapproved }

struct Session {
    let corePID: Int32
    let port: UInt16
    let token: Data
    let pin: Data
    static func key() -> Data { SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) } }

    init(line: String, token: Data, corePID: Int32) throws {
        guard corePID > 1 else { throw NativeError.invalid }
        self.corePID = corePID
        let fields = line.split(separator:" ")
        guard token.count == 32, fields.count == 3, fields[0] == "NXREADY",
              let p = UInt16(fields[1]), p >= 1024, fields[2].utf8.count == 64 else { throw NativeError.invalid }
        var digest = Data(), hex = fields[2]
        for _ in 0..<32 {
            guard let b = UInt8(hex.prefix(2), radix:16) else { throw NativeError.invalid }
            digest.append(b)
            hex = hex.dropFirst(2)
        }
        port = p
        pin = digest
        self.token = token
    }
    // Only passed to startVPNTunnel. Never persisted in providerConfiguration.
    var options: [String:NSObject] {
        ["nxPID":NSNumber(value:corePID),"nxPort":NSNumber(value:port), "nxCap":token as NSData, "nxPin":pin as NSData]
    }
    init(options: [String:Any]?) throws {
        guard let pid = options?["nxPID"] as? Int32, pid > 1, let p = options?["nxPort"] as? UInt16, p >= 1024,
              let digest = options?["nxPin"] as? Data, digest.count == 32,
              let key = options?["nxCap"] as? Data, key.count == 32 else { throw NativeError.invalid }
        corePID = pid
        port = p
        pin = digest
        token = key
    }

    static func input(_ bytes: Data, key: Data) throws -> Data {
        guard key.count == 32, bytes.count > 4 else { throw NativeError.invalid }
        let end = 4 + Int(bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard end <= 1048580, end > 4, end < bytes.count, bytes.count-end <= 32<<20 else { throw NativeError.invalid }
        let config = bytes.dropFirst(end)
        guard let json = try JSONSerialization.jsonObject(with:config) as? [String:Any],
              json["tun"] == nil else { throw NativeError.invalid }
        return key + bytes.prefix(end) + config.framed
    }
}
extension Data {
    var framed: Data {
        var len = UInt32(count).bigEndian
        return Swift.withUnsafeBytes(of:&len) { Data($0) } + self
    }
}
