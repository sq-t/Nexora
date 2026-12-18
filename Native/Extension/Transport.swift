import Foundation
import Network
import Security
import os
import CryptoKit

enum Channel: UInt8 { case control, tcp, udp, dns }

// The OS starts the provider separately. Authenticate the local peer before
// sending it the session capability, destination or any application bytes.
final class Stream {
    static let queue = DispatchQueue(label:"Nexora.stream", qos:.userInitiated, attributes:.concurrent)
    let connection: NWConnection

    init(_ connection: NWConnection) { self.connection = connection }
    deinit { close() }
    func close() { connection.cancel() }

    static func connect(_ session: Session, _ purpose: Channel) async throws -> Stream {
        let tls = NWProtocolTLS.Options()
        let pin = session.pin
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions,.TLSv13)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, accept in
            let handle = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let cert = (SecTrustCopyCertificateChain(handle) as? [SecCertificate])?.first else {
                accept(false); return
            }
            accept(Data(SHA256.hash(data: SecCertificateCopyData(cert) as Data)) == pin)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let stream = Stream(NWConnection(host:"127.0.0.1", port:NWEndpoint.Port(rawValue:session.port)!,
                                         using:NWParameters(tls:tls,tcp:tcp)))
        let deadline = stream.timeout(6)
        defer { deadline.cancel() }
        try await stream.start()
        try await stream.send(session.token + Data([purpose.rawValue]))
        guard try await stream.exact(1) == Data([1]) else { throw NativeError.denied }
        return stream
    }
    func start() async throws {
        // NWConnection state transitions for a given connection are serial.
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void,Error>) in
            let connection = self.connection
            let done = OSAllocatedUnfairLock(initialState:false)
            connection.stateUpdateHandler = { state in
                let success: Bool
                switch state {
                case .ready: success = true
                case .waiting, .cancelled, .failed: success = false
                default: return
                }
                let first = done.withLock { completed in
                    defer { completed = true }
                    return !completed
                }
                guard first else { return }
                if success { cont.resume() } else { cont.resume(throwing:NativeError.disconnected) }
                connection.stateUpdateHandler = nil
            }
            connection.start(queue:Self.queue)
        }
    }
    func timeout(_ seconds: Int) -> DispatchWorkItem {
        let work = DispatchWorkItem { [weak self] in self?.close() }
        Self.queue.asyncAfter(deadline:.now()+Double(seconds),execute:work)
        return work
    }
    func send(_ bytes: Data?, final:Bool = false) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void,Error>) in
            connection.send(content:bytes, contentContext:final ? .finalMessage : .defaultMessage,
                            isComplete:true, completion:.contentProcessed { error in
                if let error { cont.resume(throwing:error) } else { cont.resume() }
            })
        }
    }
    func receive(_ size: Int = 65535) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength:1,maximumLength:size) { data,_,_,error in
                if let error { cont.resume(throwing:error) } else { cont.resume(returning:data ?? Data()) }
            }
        }
    }
    func exact(_ n: Int) async throws -> Data {
        var b = Data()
        while b.count < n {
            let next = try await receive(n-b.count)
            if next.isEmpty { throw NativeError.disconnected }
            b += next
        }
        return b
    }
    func frame(limit: Int) async throws -> Data {
        let n = try await exact(4).reduce(Int(0)) { $0 << 8 | Int($1) }
        guard (1...limit).contains(n) else { throw NativeError.invalid }
        return try await exact(n)
    }
}
