import Foundation
import NetworkExtension
import SystemExtensions

// Use a read-only properties request at login. Activation and upgrades only
// happen after an explicit action in the UI.
@MainActor final class ExtensionRequest: NSObject, @preconcurrency OSSystemExtensionRequestDelegate {
    private var pending: CheckedContinuation<Bool,Error>?
    private var request: OSSystemExtensionRequest?
    var approval: () -> Void = {}
    func perform(_ work: OSSystemExtensionRequest) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            request = work
            pending = continuation
            work.delegate = self
            OSSystemExtensionManager.shared.submitRequest(work)
        }
    }
    func finish(_ result:Result<Bool,Error>) {
        let old = pending
        pending = nil
        request = nil
        old?.resume(with:result)
    }
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) { approval() }
    func request(_ request: OSSystemExtensionRequest, foundProperties properties:[OSSystemExtensionProperties]) {
        let current = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String
        finish(.success(properties.contains { $0.isEnabled && $0.bundleVersion == current }))
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if result == .completed { finish(.success(true)) } else { finish(.failure(NativeError.reboot)) }
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error:Error) { finish(.failure(error)) }
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension old:OSSystemExtensionProperties,
                 withExtension new:OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        new.bundleVersion.compare(old.bundleVersion,options:.numeric) == .orderedDescending ? .replace : .cancel
    }
}

// Save only stable identifiers to the macOS preferences. Each connection's
// random port and credentials travel in memory through startVPNTunnel.
@MainActor final class NativeRouting {
    static var id: String { Bundle.main.bundleIdentifier! + ".network" }
    private let dns = NEDNSProxyManager.shared()
    private var proxy: NETransparentProxyManager?
    private var task: Task<Void,Never>?
    private var activation: ExtensionRequest?
    private var input: FileHandle?
    private var session = UUID()
    private var started = false
    private var observer: NSObjectProtocol?
    private var dnsObserver: NSObjectProtocol?
    var ended: () -> Void = {}
    var notice: (String)->Void = { _ in }
    var ready: ()->Void = {}

    private static func find() async throws -> NETransparentProxyManager? {
        let entries = try await NETransparentProxyManager.loadAllFromPreferences()
        return entries.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == id }
    }
    func prepare(manual:Bool, needsDNS:Bool, consent: @escaping () async -> Bool) async throws {
        guard Bundle.main.object(forInfoDictionaryKey:"NXDistribution") as? String == "DeveloperID" else {
            throw Problem(L("此构建仅用于验证。启用分流需要正式签名和网络扩展权限。"))
        }
        let probe = ExtensionRequest()
        activation = probe
        let installed:Bool
        do {
            installed = try await probe.perform(.propertiesRequest(forExtensionWithIdentifier:Self.id,queue:.main))
        } catch let error as NSError where error.domain == OSSystemExtensionErrorDomain &&
            error.code == OSSystemExtensionError.extensionNotFound.rawValue {
            installed = false
        }
        try Task.checkCancellation()
        if !installed {
            guard manual else { throw NativeError.unapproved }
            notice(L("正在启用 Nexora 网络扩展…"))
            let install = ExtensionRequest()
            activation = install
            install.approval = { [weak self] in
                self?.notice(L("请在系统设置中允许 Nexora 的网络扩展。"))
            }
            _ = try await install.perform(.activationRequest(forExtensionWithIdentifier:Self.id,queue:.main))
        }
        activation = nil
        try Task.checkCancellation()
        var existing = try await Self.find()
        try Task.checkCancellation()
        if existing?.isEnabled != true {
            guard manual else { throw NativeError.unapproved }
            let manager = existing ?? NETransparentProxyManager()
            let settings = NETunnelProviderProtocol()
            settings.providerBundleIdentifier = Self.id
            settings.serverAddress = "Nexora"
            manager.protocolConfiguration = settings
            manager.localizedDescription = "Nexora"
            manager.isEnabled = true
            try await manager.saveToPreferences()
            existing = try await Self.find()
        }
        guard let manager = existing, manager.isEnabled else { throw NativeError.unapproved }
        try Task.checkCancellation()
        guard manager.connection.status == .disconnected else { throw NativeError.conflicting }
        proxy = manager
        if needsDNS {
            try await dns.loadFromPreferences()
            try Task.checkCancellation()
            if !dns.isEnabled || dns.providerProtocol?.providerBundleIdentifier != Self.id {
                guard manual, await consent() else { throw NativeError.unapproved }
                try Task.checkCancellation()
                let profile = NEDNSProxyProviderProtocol()
                profile.providerBundleIdentifier = Self.id
                dns.providerProtocol = profile
                dns.localizedDescription = "Nexora DNS"
                dns.isEnabled = true
                try await dns.saveToPreferences()
                try await dns.loadFromPreferences()
            }
            guard dns.isEnabled, dns.providerProtocol?.providerBundleIdentifier == Self.id else { throw NativeError.unapproved }
        }
    }
    func begin(corePID:Int32,input:FileHandle, key:Data, needsDNS:Bool, manual:Bool, consent: @escaping () async -> Bool,
               failure:@escaping (Error)->Void) -> (String)->Void {
        self.input = input
        let generation = session
        task = Task {
            do {
                try await Task.sleep(for:.seconds(30))
                guard generation == session else { return }
                failure(NativeError.timeout)
            } catch {}
        }
        return { [weak self] line in
            guard let self, self.session == generation, !self.started else { return }
            self.started = true
            self.task?.cancel()
            self.task = Task { [weak self] in
                guard let self else { return }
                do {
                    let context = try Session(line:line,token:key,corePID:corePID)
                    try await self.prepare(manual:manual,needsDNS:needsDNS,consent:consent)
                    try Task.checkCancellation()
                    guard let manager = self.proxy, generation == self.session else { return }
                    try manager.connection.startVPNTunnel(options:context.options)
                    for _ in 0..<200 {
                        try await Task.sleep(for:.milliseconds(100))
                        if manager.connection.status == .connected { break }
                    }
                    guard manager.connection.status == .connected else { throw NativeError.timeout }
                    try Task.checkCancellation()
                    self.observe(manager,needsDNS:needsDNS,generation:generation)
                    self.ready()
                } catch {
                    if self.session == generation && !Task.isCancelled { failure(error) }
                }
            }
        }
    }
    private func observe(_ manager:NETransparentProxyManager, needsDNS: Bool,generation:UUID) {
        observer = NotificationCenter.default.addObserver(forName:.NEVPNStatusDidChange,object:manager.connection,queue:.main) { [weak self] _ in
            Task { @MainActor in
                guard let self,self.session == generation else { return }
                if let current = self.proxy, [NEVPNStatus.invalid,.disconnected].contains(current.connection.status) { self.ended() }
            }
        }
        if needsDNS {
            dnsObserver = NotificationCenter.default.addObserver(forName:.NEDNSProxyConfigurationDidChange,object:nil,queue:.main) { [weak self] _ in
                Task { @MainActor in
                    guard let self,self.session == generation else { return }
                    try? await self.dns.loadFromPreferences()
                    if self.session == generation && !self.dns.isEnabled { self.ended() }
                }
            }
        }
    }
    func stop() {
        session = UUID()
        task?.cancel()
        task = nil
        activation?.finish(.failure(CancellationError()))
        activation = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let dnsObserver { NotificationCenter.default.removeObserver(dnsObserver) }
        observer = nil
        dnsObserver = nil
        proxy?.connection.stopVPNTunnel()
        proxy = nil
        try? input?.close()
        input = nil
        started = false
        ended = {}
        notice = { _ in }
        ready = {}
    }
    func remove() async throws {
        try await dns.loadFromPreferences()
        if dns.providerProtocol?.providerBundleIdentifier == Self.id { try await dns.removeFromPreferences() }
        if let item = try await Self.find() { try await item.removeFromPreferences() }
    }
}
