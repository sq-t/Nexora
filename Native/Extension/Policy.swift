import Foundation
import Network

struct Address: Equatable {
    let host: String
    let port: UInt16
    init(_ host:String, _ port:UInt16) { self.host = host; self.port = port }
    func encode() throws -> Data {
        var data: Data
        if let ip = IPv4Address(host) { data = Data([1]) + ip.rawValue }
        else if let ip = IPv6Address(host) { data = Data([4]) + ip.rawValue }
        else if !host.isEmpty && host.utf8.count <= 253 && host.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95].contains($0)
        }) { data = Data([3,UInt8(host.utf8.count)]) + Data(host.utf8) }
        else { throw NativeError.invalid }
        guard port != 0 else { throw NativeError.invalid }
        return data + Data([UInt8(port>>8),UInt8(port&255)])
    }
    static func decode(_ data:Data) throws -> (Address, Data) {
        if data.first == 3 {
            guard let size = data.dropFirst().first, size>0, data.count >= Int(size)+4 else { throw NativeError.invalid }
            let name = String(decoding:data.dropFirst(2).prefix(Int(size)),as:UTF8.self)
            let port = data.dropFirst(2+Int(size)).prefix(2).reduce(UInt16(0)){ $0 << 8 | UInt16($1) }
            let addr = Address(name,port)
            guard try addr.encode() == data.prefix(Int(size)+4) else { throw NativeError.invalid }
            return (addr,Data(data.dropFirst(Int(size)+4)))
        }
        let n = data.first == 1 ? 4 : data.first == 4 ? 16 : 0
        guard n>0, data.count >= n+3 else { throw NativeError.invalid }
        let ip = data.dropFirst().prefix(n)
        let host = n == 4 ? IPv4Address(ip)?.debugDescription : IPv6Address(ip)?.debugDescription
        let port = data.dropFirst(n+1).prefix(2).reduce(UInt16(0)) { $0 << 8 | UInt16($1) }
        guard let host, port>0 else { throw NativeError.invalid }
        return (Address(host,port),Data(data.dropFirst(n+3)))
    }
}

// Decode only the limited list used by the original networkHeader, never the
// rest of the core's configuration. A malformed route aborts the entire start.
struct Policy {
    let allDomains: Bool
    var suffixes = Set<String>()
    var networks = [(String,Int)]()
    var needsDNS: Bool { allDomains || !suffixes.isEmpty }
    init(_ bytes:Data) throws {
        guard bytes.count <= 1<<20, let text = String(data:bytes,encoding:.utf8) else { throw NativeError.invalid }
        var lines = text.components(separatedBy:"\n")
        let mode = lines.removeFirst()
        guard ["domains","split"].contains(mode) else { throw NativeError.invalid }
        allDomains = mode == "domains"
        for line in lines {
            let body = String(line.dropFirst())
            switch line.first {
            case "R":
                let parts = body.components(separatedBy:"/")
                guard parts.count == 2, let bits = Int(parts[1]),
                      (IPv4Address(parts[0]) != nil && (2...32).contains(bits)) ||
                      (IPv6Address(parts[0]) != nil && (4...128).contains(bits)) else { throw NativeError.invalid }
                networks.append((parts[0],bits))
            case "D":
                guard !body.isEmpty, body.utf8.count <= 253, body.utf8.allSatisfy({
                    (97...122).contains($0) || (48...57).contains($0) || [45,46,95].contains($0)
                }) else { throw NativeError.invalid }
                suffixes.insert(body)
            default: throw NativeError.invalid
            }
        }
        guard !networks.isEmpty, !needsDNS || lines.contains("R198.18.0.0/16") else { throw NativeError.invalid }
    }

    func handles(_ question:Data) throws -> Bool {
        let b = [UInt8](question)
        guard b.count >= 17, b[2]&128 == 0, b[4] == 0, b[5] == 1 else { throw NativeError.invalid }
        var i = 12
        var labels = [String]()
        while i < b.count && b[i] != 0 {
            let n = Int(b[i]); i += 1
            guard n<=63, i+n<b.count, i+n<=266 else { throw NativeError.invalid }
            labels.append(String(decoding:b[i..<(i+n)],as:UTF8.self).lowercased())
            i += n
        }
        guard i+5<=b.count else { throw NativeError.invalid }
        var suffix = ""
        for label in labels.reversed() {
            suffix = suffix.isEmpty ? label : label + "." + suffix
            if suffixes.contains(suffix) { return true }
        }
        if allDomains {
            guard labels.count >= 2, let last = labels.last,
                  !["arpa","local","lan","localhost"].contains(last) else { return false }
            let type = Int(b[i+1])<<8 | Int(b[i+2])
            return [1,28,64,65].contains(type)
        }
        return false
    }
}
