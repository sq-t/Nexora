import Foundation
import Network
import NetworkExtension
import os

extension NEAppProxyFlow {
    var sourcePID: Int32 {
        guard let token = metaData.sourceAppAuditToken else { return -1 }
        return token.withUnsafeBytes { nxSourcePID($0.baseAddress,$0.count) }
    }
}

extension Address {
    init(_ endpoint: Any) throws {
        guard let target = endpoint as? NWHostEndpoint,
              let port = UInt16(target.port), port > 0 else { throw NativeError.invalid }
        self.init(target.hostname,port)
    }
    var endpoint: NWHostEndpoint { NWHostEndpoint(hostname:host,port:String(port)) }
}

private func completion(_ call: (@escaping @Sendable (Error?)->Void)->Void) async throws {
    try await withCheckedThrowingContinuation { (cont:CheckedContinuation<Void,Error>) in
        call { error in
            if let error { cont.resume(throwing:error) } else { cont.resume() }
        }
    }
}
private func readTCP(_ tcp: NEAppProxyTCPFlow) async throws -> Data {
    try await withCheckedThrowingContinuation { cont in
        tcp.readData { data,error in
            if let error { cont.resume(throwing:error) } else { cont.resume(returning:data ?? Data()) }
        }
    }
}
private func readUDP(_ udp: NEAppProxyUDPFlow) async throws -> [(Data,Address)] {
    try await withCheckedThrowingContinuation { cont in
        udp.readDatagrams { data, endpoints, error in
            if let error { cont.resume(throwing:error); return }
            guard let data, let endpoints, data.count == endpoints.count, !data.isEmpty
            else { cont.resume(throwing:NativeError.disconnected); return }
            cont.resume(with:Result { try zip(data,endpoints).map { ($0,try Address($1)) } })
        }
    }
}

// A flow is retained until both directions have ended or the provider stops.
// Serial reads and awaited writes bound in-flight buffers even on a slow link.
final class Flow {
    let source: NEAppProxyFlow
    private let state = OSAllocatedUnfairLock(initialState:(ended:false,stream:Optional<Stream>.none))
    init(_ source: NEAppProxyFlow) { self.source = source }
    func close() {
        let terminate = state.withLock { state -> Bool in
            if state.ended { return false }
            state.ended = true
            state.stream?.close()
            return true
        }
        if terminate {
            source.closeReadWithError(nil)
            source.closeWriteWithError(nil)
        }
    }
    func run(_ session: Session?) async throws {
        if let session {
            let tcp = source as? NEAppProxyTCPFlow
            let bridge = try await Stream.connect(session,tcp == nil ? .udp : .tcp)
            try state.withLock { state in
                guard !state.ended else { throw NativeError.disconnected }
                state.stream = bridge
            }
            if let tcp { try await bridge.send(Address(tcp.remoteEndpoint).encode().framed) }
            try await completion { source.open(withLocalEndpoint:nil,completionHandler:$0) }
            try await withThrowingTaskGroup(of:Void.self) { group in
                if let tcp {
                    group.addTask {
                        while true {
                            let bytes = try await readTCP(tcp)
                            if bytes.isEmpty { try await bridge.send(nil,final:true); return }
                            try await bridge.send(bytes)
                        }
                    }
                    group.addTask {
                        while true {
                            let bytes = try await bridge.receive()
                            if bytes.isEmpty { self.close(); return }
                            try await completion { tcp.write(bytes,withCompletionHandler:$0) }
                        }
                    }
                } else if let udp = source as? NEAppProxyUDPFlow {
                    group.addTask {
                        while true {
                            for (data,target) in try await readUDP(udp) {
                                try await bridge.send((target.encode()+data).framed)
                            }
                        }
                    }
                    group.addTask {
                        while true {
                            let (addr,bytes) = try await Address.decode(bridge.frame(limit:65794))
                            try await completion { udp.writeDatagrams([bytes],sentBy:[addr.endpoint],completionHandler:$0) }
                        }
                    }
                }
                do { while try await group.next() != nil {} }
                catch { close(); throw error }
            }
        } else {
            try await completion { source.open(withLocalEndpoint:nil,completionHandler:$0) }
            try await dns()
        }
    }

    private func dns() async throws {
        if let udp = source as? NEAppProxyUDPFlow {
            while true {
                let batch = try await readUDP(udp)
                for (query,peer) in batch {
                    let result = try await DNSResolver.answer(query,peer:peer,tcp:false,pid:source.sourcePID)
                    try await completion { udp.writeDatagrams([result],sentBy:[peer.endpoint],completionHandler:$0) }
                }
            }
        } else if let tcp = source as? NEAppProxyTCPFlow {
            let peer = try Address(tcp.remoteEndpoint)
            var pending = Data()
            while true {
                let part = try await readTCP(tcp)
                if part.isEmpty { return }
                pending += part
                while pending.count>=2 {
                    let n = pending.prefix(2).reduce(0) { $0<<8|Int($1) }
                    guard n>0 else { throw NativeError.invalid }
                    if pending.count < n+2 { break }
                    let result = try await DNSResolver.answer(Data(pending.dropFirst(2).prefix(n)),peer:peer,tcp:true,pid:source.sourcePID)
                    pending = Data(pending.dropFirst(n+2))
                    try await completion { tcp.write(Data(result.framed.dropFirst(2)),withCompletionHandler:$0) }
                }
            }
        }
    }
}

final class FlowSet {
    private let flows = OSAllocatedUnfairLock(initialState:[ObjectIdentifier:Flow]())
    func open(_ source:NEAppProxyFlow, session:Session? = nil) -> Bool {
        guard source is NEAppProxyTCPFlow || source is NEAppProxyUDPFlow else { return false }
        let flow = Flow(source), id = ObjectIdentifier(source)
        flows.withLock { $0[id] = flow }
        Task {
            defer {
                flow.close()
                flows.withLock { $0[id] = nil }
            }
            try? await flow.run(session)
        }
        return true
    }
    func stop() {
        let old = flows.withLock { active in
            defer { active.removeAll() }
            return Array(active.values)
        }
        old.forEach { $0.close() }
    }
}
