import Foundation
import Network
import NetworkExtension
import os

// Both provider classes live in one system extension process. Never redirect
// a DNS question before its corresponding IP rules have been installed.
enum DNSResolver {
    struct State {
        var available = false
        var route: (Session, Policy)?
    }
    static let shared = OSAllocatedUnfairLock(initialState:State())
    static func answer(_ query:Data,peer:Address,tcp:Bool,pid:Int32) async throws -> Data {
        guard peer.port == 53, (12...65535).contains(query.count) else { throw NativeError.invalid }
        if let (session,policy) = shared.withLock({ $0.route }), pid != session.corePID, try policy.handles(query) {
            let bridge = try await Stream.connect(session,.dns)
            let timer = bridge.timeout(5)
            defer { timer.cancel(); bridge.close() }
            try await bridge.send(query.framed)
            let response = try await bridge.frame(limit:65535)
            guard response.count>=12, response.prefix(2)==query.prefix(2) else { throw NativeError.invalid }
            return response
        }
        // Out-of-scope lookups, and requests during startup/shutdown, stay
        // with the original resolver. Never substitute a public DNS service.
        guard IPv4Address(peer.host) != nil || IPv6Address(peer.host) != nil else { throw NativeError.invalid }
        let direct = Stream(NWConnection(host:Network.NWEndpoint.Host(peer.host),port:53,using:tcp ? .tcp : .udp))
        let timer = direct.timeout(5)
        defer { timer.cancel(); direct.close() }
        try await direct.start()
        try await direct.send(tcp ? Data(query.framed.dropFirst(2)) : query)
        let response:Data
        if tcp {
            let n = try await direct.exact(2).reduce(Int(0)) { $0<<8|Int($1) }
            response = try await direct.exact(n)
        } else {
            response = try await direct.receive()
        }
        guard response.count >= 12, response.prefix(2) == query.prefix(2) else { throw NativeError.invalid }
        return response
    }
}

@objc(NexoraDNS) final class DNSProvider: NEDNSProxyProvider {
    let flows = FlowSet()
    override func startProxy(options:[String:Any]? = nil, completionHandler:@escaping (Error?)->Void) {
        DNSResolver.shared.withLock { $0.available = true }
        completionHandler(nil)
    }
    override func stopProxy(with reason:NEProviderStopReason,completionHandler:@escaping ()->Void) {
        DNSResolver.shared.withLock { $0.available = false; $0.route = nil }
        flows.stop()
        completionHandler()
    }
    override func handleNewFlow(_ flow:NEAppProxyFlow) -> Bool { flows.open(flow) }
}

@objc(NexoraProxy) final class TrafficProvider: NETransparentProxyProvider {
    let flows = FlowSet()
    struct Active {
        var generation = UUID()
        var control:Stream?
        var session:Session?
    }
    private let state = OSAllocatedUnfairLock(initialState:Active())
    override func startProxy(options:[String:Any]? = nil,completionHandler:@escaping (Error?)->Void) {
        let id = state.withLock { $0.generation }
        Task {
            do {
                let session = try Session(options:options)
                let control = try await Stream.connect(session,.control)
                let deadline = control.timeout(8)
                let policy = try await Policy(control.frame(limit:1<<20))
                deadline.cancel()
                if policy.needsDNS {
                    for _ in 0..<80 {
                        if DNSResolver.shared.withLock({$0.available}) { break }
                        try await Task.sleep(for:.milliseconds(100))
                    }
                    guard DNSResolver.shared.withLock({$0.available}) else { throw NativeError.unapproved }
                }
                let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress:"127.0.0.1")
                settings.includedNetworkRules = policy.networks.map { host,bits in
                    NENetworkRule(remoteNetwork:NWHostEndpoint(hostname:host,port:"0"),remotePrefix:bits,localNetwork:nil,localPrefix:0,protocol:.any,direction:.outbound)
                }
                try state.withLock { state in
                    guard state.generation == id else { throw NativeError.disconnected }
                    state.control = control
                    state.session = session
                }
                try await setTunnelNetworkSettings(settings)
                try state.withLock { state in
                    guard state.generation == id else { throw NativeError.disconnected }
                    if policy.needsDNS { DNSResolver.shared.withLock { $0.route = (session,policy) } }
                }
                completionHandler(nil)
                _ = try? await control.receive(1)
                if reset(id) { cancelProxyWithError(NativeError.disconnected) }
            } catch {
                _ = reset(id)
                completionHandler(error)
            }
        }
    }
    private func reset(_ id:UUID?) -> Bool {
        let changed = state.withLock { state -> Bool in
            if let id, id != state.generation { return false }
            let token = state.session?.token
            DNSResolver.shared.withLock { shared in
                if shared.route?.0.token == token { shared.route = nil }
            }
            state.control?.close()
            state = Active()
            return true
        }
        if changed { flows.stop() }
        return changed
    }
    override func stopProxy(with reason:NEProviderStopReason,completionHandler:@escaping ()->Void) {
        _ = reset(nil)
        completionHandler()
    }
    override func handleNewFlow(_ flow:NEAppProxyFlow) -> Bool {
        guard let session = state.withLock({$0.session}) else { return false }
        guard flow.sourcePID != session.corePID else { return false }
        return flows.open(flow,session:session)
    }
}
