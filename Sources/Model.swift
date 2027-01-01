import AppKit
import SwiftUI

@MainActor final class Model: ObservableObject {
  private let persist: (Plan) throws -> Void
  init(persist: @escaping (Plan) throws -> Void = Vault.save) {
    self.persist = persist
  }
  @Published var plan = Plan()
  @Published var page = "home"
  @Published var busy = false
  @Published var running = false
  @Published var pending = false
  @Published var locked = false
  @Published private(set) var unlockNeeded = false
  @Published var message = ""
  @Published var language = AppLanguage.preferred {
    didSet {
      guard oldValue != language else { return }
      UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.key)
      if locked {
        report(unlockNeeded ? "" : L("无法解密配置，已禁止覆盖原文件。请检查钥匙串后重新打开。"), failure: !unlockNeeded)
      } else if busy || pending {
        report(pending ? L("正在启动") : L("正在处理…"))
      } else {
        report("")
      }
      sourceErrors = sourceErrors.mapValues { AppLanguage.preferred.notice($0) }
      if let feedError { self.feedError = AppLanguage.preferred.notice(feedError) }
    }
  }
  @Published private var savedTunnels: [Tunnel] = []
  var hasEdits: Bool { plan.tunnels != savedTunnels }
  var selectedNode: ProxyNode? {
    guard let id = currentNode ?? plan.chosen else { return nil }
    return nodes.first { $0.id == id }
  }
  var status: String {
    if (running || pending) && stopping { return L("正在停止") }
    if pending { return L("正在启动") }
    return running ? L("分流已开启") : L("分流已关闭")
  }
  @discardableResult func updatePreferences(_ edit: (inout Plan) -> Void) -> Bool {
    guard !disabled else { return false }
    let previous = plan
    edit(&plan)
    if save() { return true }
    plan = previous
    return false
  }
  @Published var error = false
  @Published var nodes = [ProxyNode]()
  @Published var sourceErrors = [String: String]()
  @Published var currentNode: String?
  @Published var testing = Set<String>()
  @Published var measurements: OperationQueue?
  var measurementProgress: Progress?
  var refreshTimer: Timer?
  @Published var domainFeed: DomainFeed?
  @Published var updatingRules = false
  @Published var feedError: String?
  var dailyTimer: Timer?
  var online: [String] {
    plan.dailyRules == true && plan.hasNodes ? domainFeed?.domains ?? [] : []
  }
  #if NATIVE_NETWORK
  let native = NativeRouting()
  var automaticStart = false
  #endif
  #if NX_BUNDLED
  private var live: LiveRouting?
  #endif
  private var observed = [Int:String]()
  @Published private(set) var probing = false
  func probe(_ url: URL) async -> String {
    guard running, !nodesLocked, let proc = process, proc.isRunning else { return L("请先启动分流。") }
    probing = true
    observed.removeAll()
    #if NX_BUNDLED
    kill(proc.processIdentifier, SIGUSR1)
    #endif
    defer {
      #if NX_BUNDLED
      if process === proc && proc.isRunning { kill(proc.processIdentifier, SIGUSR2) }
      #endif
      observed.removeAll()
      probing = false
    }
    let (status, port) = await RuleProbe().send(url)
    if let port, observed[port] == nil { try? await Task.sleep(for:.milliseconds(100)) }
    guard process === proc, !stopping else { return "" }
    guard let port, let tag = observed[port] else { return status + L(" · 未确认出口") }
    return status + L(" · 实际出口 %@", tag == "VPN" ? "VPN" : plan.label(tag))
  }
  var process: Process?
  var activeDir: URL?
  var initialized = false
  @Published var stopping = false
  var lastFailedChannel: String?
  var disabled: Bool { busy || running || locked || pending }
  private var clearNotice: Task<Void, Never>?
  func report(_ text: String, failure: Bool = false) {
    clearNotice?.cancel()
    message = text
    error = failure
    guard !failure, !text.isEmpty, !busy, !pending else { return }
    clearNotice = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(7)) } catch { return }
      self?.message = ""
    }
  }
  func load(interactive: Bool = false, read: (Bool) throws -> Plan = Vault.load) {
    guard !initialized || (interactive && locked && !busy) else { return }
    initialized = true
    do {
      plan = try read(interactive)
      // Older versions could start a privileged connection just by opening
      // a window. Keep the legacy key for downgrade, but never honor it.
      plan.auto = false
      locked = false
      unlockNeeded = false
      report("")
      savedTunnels = plan.tunnels
      for source in plan.sources {
        if !source.manual { plan.subscriptions?[source.id]?.removeNotices() }
        plan.subscriptions?[source.id]?.restoreGateways(source)
      }
      plan.installRules(plan.editableRules)
      domainFeed = DomainFeed.cached()
      scheduleRules()
      nodes = NodeCatalog(plan: plan).nodes
      #if NATIVE_NETWORK || NX_BUNDLED
      if !interactive && UserDefaults.standard.bool(forKey:"NXConnectOnOpen") &&
          (!plan.activeTunnels.isEmpty || (plan.hasNodes && plan.chosen != nil)) {
        start(true,automatic:true)
      }
      #endif
    } catch Vault.AccessError.needsUnlock {
      locked = true
      unlockNeeded = true
      report(interactive ? L("配置仍处于锁定状态，可稍后重试。") : "", failure: interactive)
    } catch {
      locked = true
      unlockNeeded = false
      report(L("无法解密配置，已禁止覆盖原文件。请检查钥匙串后重新打开。"), failure: true)
    }
  }
  // Changes to rules, servers, and preferences must not commit unfinished VPN forms.
  @discardableResult func save(includingVPN: Bool = false, removing removedID: UUID? = nil) -> Bool {
    guard !locked else { return false }
    do {
      var snapshot = plan
      if !includingVPN { snapshot.tunnels = savedTunnels.filter { $0.id != removedID } }
      try persist(snapshot)
      savedTunnels = snapshot.tunnels
      report(L("已加密保存到本机。"))
      return true
    } catch {
      report(error.localizedDescription, failure: true)
      return false
    }
  }
  func add(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    busy = true
    report(L("正在导入所选配置…"))
    DispatchQueue.global().async {
      let result = Result { try urls.map { try Engine.importProfile($0) } }
      DispatchQueue.main.async {
        self.busy = false
        switch result {
        case .failure(let e): self.report(e.localizedDescription, failure: true)
        case .success(let list):
          self.plan.tunnels += list
          self.page = list[0].tag
          self.report(L("已导入 %@ 个 VPN 配置，请填写访问目标与认证信息。", list.count))
        }
      }
    }
  }
  func pick() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.treatsFilePackagesAsDirectories = false
    panel.message = L("选择内嵌证书的 .ovpn、.conf 或 .tblk，可多选")
    if panel.runModal() == .OK { add(panel.urls) }
  }
  func pickDestinations(for id: UUID) {
    guard !rulesLocked else { return }
    let panel = NSOpenPanel()
    panel.message = L("选择 UTF-8 文本文件，每行一个域名、网址、IP 地址或 CIDR 网段。导入时会保留现有目标。")
    panel.prompt = L("导入")
    guard panel.runModal() == .OK, let url = panel.url, !rulesLocked,
          let profile = plan.tunnels.first(where: { $0.id == id }) else { return }
    let snapshot = plan
    busy = true
    report(L("正在导入访问目标…"))
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: DestinationImport.limit + 1) ?? Data()
        return try DestinationImport(data, plan: snapshot, profile: profile)
      }
      DispatchQueue.main.async {
        self.busy = false
        guard let index = self.plan.tunnels.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .success(let batch):
          self.plan.tunnels[index].targets = batch.appending(to: self.plan.tunnels[index].targets)
          self.report(L("已添加 %@ 个访问目标，跳过 %@ 条重复、冲突或无效记录。请保存更改。", batch.added.count, batch.skipped))
        case .failure(let error):
          self.report((error as? Problem)?.errorDescription ?? L("无法读取访问目标文件。"), failure:true)
        }
      }
    }
  }
  func start(_ connect: Bool, prepared: Bool = false, automatic: Bool = false) {
    if disabled { return }
    #if NATIVE_NETWORK
    if !prepared { automaticStart = automatic }
    if connect && Bundle.main.object(forInfoDictionaryKey:"NXDistribution") as? String != "DeveloperID" {
      report(L("此构建仅用于验证。启用分流需要正式签名和网络扩展权限。"),failure:true)
      return
    }
    #endif
    #if NX_BUNDLED
    if connect && !RoutingService.available {
      report(RoutingService.problem.localizedDescription, failure:true)
      return
    }
    #endif
    if connect && plan.hasNodes && !prepared {
      refreshNodes(thenStart: true)
      return
    }
    let p = plan, domains = online
    busy = true
    report(connect ? L("正在解析 VPN 服务器地址并检查配置…") : L("正在本机检查配置…"))
    let dir = URL(fileURLWithPath: "/private/tmp/Nexora-" + UUID().uuidString)
    DispatchQueue.global().async {
      let result = Result { () throws -> (Data,FileHandle?) in
        if connect { try Engine.checkNetwork() }
        let payload = try Engine.prepare(p, dir: dir, connecting: connect, online: domains)
        #if NX_BUNDLED
        return (payload, try connect ? RoutingService.open() : nil)
        #else
        return (payload,nil)
        #endif
      }
      DispatchQueue.main.async {
        self.busy = false
        defer { if self.activeDir != dir { try? FileManager.default.removeItem(at: dir) } }
        do {
          let (data,connection) = try result.get()
          guard connect else {
            self.report(L("本地配置检查通过。启动分流后可验证连接。"))
            return
          }
          guard self.save(includingVPN:true) else { return }
          try self.launch(dir, data, connection:connection)
        } catch { self.report(error.localizedDescription, failure: true) }
      }
    }
  }
  private func launch(_ dir: URL, _ data: Data, connection: FileHandle?) throws {
    let proc = Process()
    let output = Pipe()
    let input = Pipe()
    #if NATIVE_NETWORK
    let key = Session.key()
    let payload = try Session.input(data,key:key)
    let needsDNS = try plan.capturesDomains || !online.isEmpty || plan.rules().contains { $0.destination != "DIRECT" && $0.bytes == nil }
    proc.executableURL = Engine.resource("mihomo")
    proc.arguments = ["-d",dir.path,"nexora-native"]
    #elseif NX_BUNDLED
    let payload = data
    guard let channel = connection else { throw RoutingService.problem }
    proc.standardError = channel
    proc.executableURL = Engine.resource("Network")
    proc.arguments = [Engine.resource("mihomo").path,dir.path]
    #else
    let payload = data
    let socket = dir.appendingPathComponent("control").path
    proc.executableURL = Engine.resource("Network")
    proc.arguments = ["run", socket, Engine.resource("mihomo").path, dir.path]
    #endif
    proc.standardOutput = output
    proc.standardInput = input
    #if !NX_BUNDLED
    proc.standardError = FileHandle.nullDevice
    #endif
    proc.terminationHandler = { task in
      DispatchQueue.main.async {
        guard self.process === task else { return }
        #if NATIVE_NETWORK
        self.native.stop()
        #endif
        self.refreshTimer?.invalidate()
        self.currentNode = nil
        self.measurementProgress?.cancel()
        self.measurements?.cancelAllOperations()
        #if NX_BUNDLED
        self.live = nil
        #endif
        self.process = nil
        self.pending = false
        self.running = false
        self.activeDir = nil
        try? FileManager.default.removeItem(at: dir)
        if self.stopping {
          if !self.error { self.report(L("分流已关闭。")) }
        } else if !self.error {
          #if NX_BUNDLED
          if (21...25).contains(task.terminationStatus) {
            self.report(L("网络服务未响应或版本不匹配。请确认后台项目已启用，或重新安装完整的 Nexora 安装包。"),failure:true)
            return
          }
          #endif
          self.report(L("未能保持隧道，已停止。请检查授权、网络及其他 VPN 状态（%@）。", task.terminationStatus), failure: true)
        }
      }
    }
    #if NX_BUNDLED
    let session = try LiveRouting(data, dir: dir, channel: channel)
    #endif
    try proc.run()
    #if NX_BUNDLED
    live = session
    #endif
    activeDir = dir
    process = proc
    pending = true
    stopping = false
    lastFailedChannel = nil
    #if NATIVE_NETWORK
    report(L("正在启动网络扩展…"))
    let onReady = connectNative(proc, dir:dir, pipe:input.fileHandleForWriting, key:key, needsDNS:needsDNS)
    #elseif NX_BUNDLED
    report(L("正在连接本机网络服务…"))
    #else
    report(L("等待系统授权…"))
    #endif
    DispatchQueue.global().async {
      try? input.fileHandleForWriting.write(contentsOf: payload)
      #if !NATIVE_NETWORK
      try? input.fileHandleForWriting.close()
      #endif
    }
    DispatchQueue.global().async {
      var buffer = ""
      while true {
        let chunk = output.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        buffer += String(decoding: chunk, as: UTF8.self)
        while let nl = buffer.firstIndex(of: "\n") {
          let line = String(buffer[..<nl])
          buffer.removeSubrange(...nl)
          #if NATIVE_NETWORK
          guard let event = Self.nativeEvent(line) else { continue }
          #else
          let event = line
          #endif
          DispatchQueue.main.async {
            guard self.process === proc, !self.stopping else { return }
            let fields = event.split(separator: " ", maxSplits: 1)
            guard let code = fields.first else { return }
            if code == "ROUTE" {
              let parts = event.split(separator:" ")
              if self.probing, parts.count == 3, let port = Int(parts[1]) { self.observed[port] = String(parts[2]) }
              return
            }
            let channel =
              fields.count == 2 ? self.plan.tunnels.first { $0.id.uuidString == fields[1] } : nil
            if code == "CONNECTED" {
              if let channel, self.running, self.lastFailedChannel == channel.tag {
                self.lastFailedChannel = nil
                self.report(L("「%@」连接已恢复。", channel.name))
              }
              return
            }
            self.lastFailedChannel = channel?.tag
            switch String(code) {
            #if NATIVE_NETWORK
            case "NXREADY": onReady(event)
            #else
            #if !NX_BUNDLED
            case "WAIT":
              DispatchQueue.global().async {
                do { try Engine.activate(socket: socket) } catch {
                  DispatchQueue.main.async {
                    if self.process === proc && !self.stopping {
                      self.report(L("授权取消或虚拟网卡创建失败，请关闭其他 VPN 后重试。"), failure: true)
                      if proc.isRunning { proc.terminate() }
                    }
                  }
                }
              }
            #endif
            case "READY":
              self.running = true
              self.pending = false
              self.report(L("分流已开启，VPN 将按需连接。"))
              self.trackNodes(dir)
            #endif
            case "NODNS":
              self.report(L("未找到可用的 DNS 服务器，请在 VPN 配置中指定 DNS 地址。"), failure: true)
            case "CIPHER": self.report(L("VPN 数据加密算法协商失败。请检查配置文件中的 data-ciphers。"), failure: true)
            case "AUTH": self.report(L("VPN 服务器拒绝认证。请停止分流后核对账号、密码及动态口令要求。"), failure: true)
            case "CERT": self.report(L("VPN 证书校验失败。请核对证书有效期、系统时间和配置版本。"), failure: true)
            case "CONTROLKEY": self.report(L("VPN 控制通道密钥校验失败，请核对导入的配置文件。"), failure: true)
            case "TLS": self.report(L("VPN TLS 握手失败，尚未建立安全连接。"), failure: true)
            case "ENDPOINTDNS": self.report(L("无法解析 VPN 服务器地址。请检查本机网络和域名解析。"), failure: true)
            case "DROPPED": self.report(L("VPN 连接已中断，访问目标时将重新连接。"), failure: true)
            case "ENDPOINT": self.report(L("无法连接 VPN 服务器，请检查当前网络和服务器地址。"), failure: true)
            case "HANDSHAKE": self.report(L("OpenVPN 握手未完成，尚未建立 VPN 通道。"), failure: true)
            case "DNSERR": self.report(L("VPN 通道内域名解析失败，请核对访问目标和该通道的 DNS。"), failure: true)
            case "TIMEOUT": self.report(L("通过 VPN 建立连接超时。首次连接可能仍在握手。"), failure: true)
            case "REFUSED": self.report(L("目标服务拒绝了连接，请核对目标端口。"), failure: true)
            case "VPNERR": self.report(L("VPN 通道请求失败，内核未返回可识别的原因。"), failure: true)
            case "PROVIDERERR": self.report(L("内核加载节点失败，请在「代理节点」查看各来源状态并更新。"), failure: true)
            default: return
            }
            if let channel, self.error { self.message = channel.name + " · " + self.message }
          }
        }
      }
    }
  }
  func stop() {
    stopping = true
    #if NATIVE_NETWORK
    native.stop()
    #endif
    #if NX_BUNDLED
    if let live { Darwin.shutdown(live.channel.fileDescriptor, SHUT_RDWR) }
    #endif
    if let proc = process, proc.isRunning { proc.terminate() }
    report(L("正在停止分流…"))
  }
  func shutdown() {
    #if NATIVE_NETWORK
    native.stop()
    #elseif !NX_BUNDLED
    defer { Engine.releaseSession() }
    #endif
    measurementProgress?.cancel()
    measurements?.cancelAllOperations()
    dailyTimer?.invalidate()
    refreshTimer?.invalidate()
    if let proc = process {
      stop()
      if proc.isRunning { proc.waitUntilExit() }
      if let dir = activeDir { try? FileManager.default.removeItem(at: dir) }
    }
  }
}

extension Model {
  var nodesLocked: Bool { busy || probing || pending || locked || (running && stopping) }
  func refreshNodes(_ candidate: Plan? = nil, ids: Set<String>? = nil, thenStart: Bool = false) {
    guard !nodesLocked else { return }
    let draft = candidate ?? plan
    let previous = nodes
    let dir = activeDir
    busy = true
    report(L("正在读取节点配置…"))
    DispatchQueue.global(qos: .userInitiated).async {
      var catalog = NodeCatalog(plan: draft)
      catalog.refresh(ids: ids, live: dir)
      let list = catalog.nodes(preserving: previous)
      let result = catalog
      DispatchQueue.main.async {
        self.busy = false
        guard dir == self.activeDir, !self.running || !self.stopping else { return }
        let old = self.plan
        if candidate != nil, let error = result.errors.first(where: { id, _ in
          !old.sources.contains { $0.id == id }
        }) {
          self.report(error.value + L(" 原配置已保留。"), failure: true)
          return
        }
        self.plan = result.plan
        if !self.save() { self.plan = old; return }
        for removed in old.sources where !self.plan.sources.contains(where: { $0.id == removed.id }) {
          try? NodeGateways.remove(removed)
        }
        self.nodes = list
        let existing = Set(self.plan.sources.map(\.id))
        self.sourceErrors = self.sourceErrors.filter { existing.contains($0.key) && !(ids?.contains($0.key) ?? true) }
        self.sourceErrors.merge(result.errors) { _, new in new }
        let failure = self.plan.enabledSources.compactMap {
          self.sourceErrors[$0.id] ?? self.plan.subscriptions?[$0.id]?.issueText
        }.first
        if list.isEmpty && self.plan.hasNodes {
          self.report(failure ?? L("没有可用节点，请更新或停用空订阅。"), failure: true)
          return
        }
        if thenStart {
          if self.plan.hasNodes && self.plan.chosen == nil {
            self.page = "nodes"
            self.report(L("请先选择代理节点。"), failure: true)
            return
          }
          self.start(true, prepared: true)
        } else {
          if self.running && self.plan.chosen == nil && self.plan.hasNodes {
            self.report(L("所选节点已失效，代理流量已暂停。请手动选择节点。"), failure: true)
          } else {
            self.report(failure ?? L("已保存 · 共 %@ 个节点。", list.count), failure: failure != nil)
          }
          self.syncNodes()
        }
      }
    }
  }
  func editSource(_ source: NodeSource?, link: String?, single: Bool, nickname: String = "", format: FeedFormat = .standard) {
    guard !disabled else { return }
    do {
      var draft = plan
      func setFormat(_ id: String) {
        if draft.feedFormats == nil { draft.feedFormats = [:] }
        draft.feedFormats?[id] = format
      }
      if let source, !single, source.link == link {
        draft.renameSource(source, name: nickname)
        if source.preferred != format {
          setFormat(source.id)
          refreshNodes(draft, ids: [source.id])
          return
        }
        let old = plan
        plan = draft
        if !save() { plan = old }
        return
      }
      try draft.replaceSource(source, with: link, manual: single)
      if !single, let added = draft.sources.first(where: { $0.link == link }) {
        draft.renameSource(added, name: nickname)
        setFormat(added.id)
      }
      let ids = Set(draft.sources.filter { $0.link == link }.map(\.id))
      refreshNodes(draft, ids: ids)
    } catch { report(error.localizedDescription, failure: true) }
  }
  func toggleSource(_ source: NodeSource) {
    guard !disabled else { return }
    var draft = plan
    var disabled = draft.disabledSources ?? []
    if !disabled.insert(source.id).inserted { disabled.remove(source.id) }
    draft.disabledSources = disabled
    refreshNodes(draft, ids: [source.id])
  }
  func selectNode(_ id: String) {
    guard !nodesLocked, plan.chosen != id || (running && currentNode != id) else { return }
    let dir = activeDir
    busy = true
    DispatchQueue.global().async {
      let result = Result { if let dir { try NodeAPI(dir: dir).choose(id) } }
      DispatchQueue.main.async {
        self.busy = false
        guard self.activeDir == dir else { return }
        do {
          try result.get()
          let old = self.plan.chosen
          self.plan.chosen = id
          if self.save() {
            self.report(self.running ? L("已切换代理节点，新连接将使用该节点。") : L("已选择节点，开启分流后生效。"))
          } else if dir == nil {
            self.plan.chosen = old
          }
          self.syncNodes()
        } catch { self.report(error.localizedDescription, failure: true) }
      }
    }
  }
  func trackNodes(_ dir: URL) {
    guard plan.hasNodes else { return }
    refreshTimer?.invalidate()
    refreshTimer = Timer.scheduledTimer(withTimeInterval: 21600, repeats: true) { [weak self] timer in
      Task { @MainActor in
        guard let self, self.running, self.activeDir == dir else { timer.invalidate(); return }
        guard !self.nodesLocked else { return }
        let ids = Set(self.plan.enabledSources.filter { !$0.manual && self.plan.subscriptions?[$0.id]?.issueText == nil }.map(\.id))
        if !ids.isEmpty { self.refreshNodes(ids: ids) }
      }
    }
    syncNodes()
  }
  func syncNodes() {
    guard running, let dir = activeDir, !nodesLocked, plan.hasNodes else { return }
    // The catalog owns display order and latency. The core may still have
    // history from before an identical subscription was refreshed.
    DispatchQueue.global().async {
      let api = NodeAPI(dir: dir)
      guard let mode = try? api.request("/proxies/Nodes")["now"] as? String else { return }
      let now = mode == "REJECT" ? nil : mode
      DispatchQueue.main.async {
        guard self.activeDir == dir, !self.nodesLocked else { return }
        if self.currentNode != now { self.currentNode = now }
      }
    }
  }
  func measure(_ targets: [ProxyNode], stability: Bool = false) {
    guard !targets.isEmpty, !nodesLocked else { return }
    let dir = activeDir, snapshot = plan
    let progress = Progress(totalUnitCount: Int64(targets.count))
    measurementProgress = progress
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = NodeBench.concurrency
    measurements = queue
    busy = true
    testing = Set(targets.map(\.id))
    report(stability ? L("正在测试 HTTPS 稳定性，每个节点测试 3 次…") : L("正在测试 HTTPS 延迟…"))
    let bench = NodeBench(queue: queue, progress: progress, rounds: stability ? 3 : 1)
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result {
        try bench.run(targets, plan: snapshot, live: dir, reviewing: { ids in
          DispatchQueue.main.async {
            guard self.measurements === queue else { return }
            self.testing = ids
            self.report(L("正在验证 %@ 个节点的服务器地址…", ids.count))
          }
        }, retesting: { count in
          DispatchQueue.main.async {
            guard self.measurements === queue else { return }
            self.report(L("正在重试 %@ 个未响应的节点…", count))
          }
        }, retrying: { count in
          DispatchQueue.main.async {
            guard self.measurements === queue else { return }
            self.report(L("正在验证 %@ 个节点的备用地址…", count))
          }
        }) { node, sample in
          DispatchQueue.main.async {
            guard self.measurements === queue else { return }
            if let i = self.nodes.firstIndex(where: { $0.id == node.id }) {
              var row = self.nodes[i]
              row.probe = sample
              row.delay = sample.median
              self.nodes[i] = row
            }
            self.testing.remove(node.id)
          }
        }
      }
      DispatchQueue.main.async {
        self.busy = false
        self.measurements = nil
        self.measurementProgress = nil
        let cancelled = progress.isCancelled
        self.testing = []
        guard self.activeDir == dir else { return }
        if case .failure(let e) = result { self.report(e.localizedDescription, failure: true); return }
        if case .success(let updates) = result, !updates.isEmpty {
          var cacheError = false
          for (id, cache) in updates {
            self.plan.subscriptions?[id] = cache
            if let map = cache.gatewayMap, let source = snapshot.sources.first(where: { $0.id == id }) {
              do { try map.save(for: source) } catch { cacheError = true }
            }
          }
          if cacheError {
            _ = self.save()
            self.report(L("地址缓存写入失败，本次验证结果可能无法在重启后保留。"), failure: true)
            return
          }
          if !self.save() { return }
        }
        let ids = Set(targets.map(\.id))
        let count = self.nodes.filter { ids.contains($0.id) && ($0.delay ?? 0) > 0 }.count
        let stable = self.nodes.filter { ids.contains($0.id) && $0.probe?.samples.count == 3 }.count
        let summary = stability ? L("稳定性测试 · %@ / %@ 个节点三次全部成功。", stable, targets.count) :
          L("延迟测试完成 · %@ / %@ 个节点响应。", count, targets.count)
        let repaired = self.nodes.filter {
          ids.contains($0.id) && (($0.probe?.originalFailures ?? 0) > 0 || $0.probe?.gatewayChanged == true) && ($0.delay ?? 0) > 0
        }.count
        let recovered = self.nodes.filter {
          ids.contains($0.id) && $0.probe?.firstFailure != nil && $0.probe?.originalFailures == 0 && ($0.delay ?? 0) > 0
        }.count
        let recovery = recovered > 0 ? L(" 其中 %@ 个在原始地址复测成功。", recovered) : ""
        let note = repaired > 0 ? L(" 已更新 %@ 个节点的服务器地址。", repaired) : ""
        self.report(cancelled ? L("已取消测试。") : summary + recovery + note, failure: !cancelled && count == 0)
      }
    }
  }
}


extension Model {
  func scheduleRules(retry: Bool = false) {
    dailyTimer?.invalidate()
    guard plan.dailyRules == true else { return }
    let wait = retry ? 3600 : 86400 + (domainFeed?.updated.timeIntervalSinceNow ?? -86400)
    if wait <= 0 { updateRules(); return }
    dailyTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
      Task { @MainActor in self?.updateRules() }
    }
    dailyTimer?.tolerance = 60
  }

  var rulesLocked: Bool {
    #if NX_BUNDLED
    return nodesLocked || (running && live == nil)
    #else
    return disabled
    #endif
  }

  var committedPlan: Plan {
    var copy = plan
    copy.tunnels = savedTunnels
    return copy
  }

  func saveTargets() {
    guard !rulesLocked else { return }
    if !running { save(includingVPN:true); return }
    _ = applyRouting(plan, targets:true)
  }

  @discardableResult func changeRules(_ edit: (inout Plan) -> Void, applied: @escaping () -> Void = {}) -> Bool {
    guard !rulesLocked else { return false }
    if !running {
      let result = updatePreferences(edit)
      if result { applied(); scheduleRules() }
      return result
    }
    var candidate = committedPlan
    edit(&candidate)
    return applyRouting(candidate, applied:applied)
  }

  private func applyRouting(_ candidate: Plan, targets: Bool = false, feed: DomainFeed? = nil, applied: @escaping () -> Void = {}) -> Bool {
    #if NX_BUNDLED
    guard !rulesLocked, let live, let proc = process else { return false }
    let domains = candidate.dailyRules == true && candidate.hasNodes
      ? (feed ?? domainFeed)?.domains ?? [] : []
    let previous = committedPlan
    busy = true
    report(L("正在应用分流规则…"))
    Task {
      do {
        let (before, next) = try await Task.detached(priority:.userInitiated) {
          let before = try live.withSelection(previous.chosen)
          let next = try live.replacing(candidate, domains:domains)
          try next.apply(over:before)
          return (before,next)
        }.value
        guard self.process === proc, !stopping else { busy = false; return }
        do {
          if let feed { try feed.store() }
          else { try persist(candidate) }
        } catch {
          do { try await Task.detached { try before.apply(over:next) }.value }
          catch { throw LiveRouting.Failure.uncertain }
          throw LiveRouting.Failure.rejected
        }
        self.live = next
        if let feed { domainFeed = feed; feedError = nil }
        else {
          let drafts = plan.tunnels
          plan = candidate
          if targets { savedTunnels = candidate.tunnels }
          else { plan.tunnels = drafts }
        }
        busy = false
        applied()
        syncNodes()
        report(L("分流规则已更新，新连接立即生效。"))
        scheduleRules()
      } catch {
        busy = false
        guard self.process === proc, !stopping else { return }
        if case LiveRouting.Failure.uncertain = error {
          stop()
          report(L("无法确认路由状态，已停止分流。请重新启动分流。"), failure:true)
        } else {
          let note = (error as? Problem)?.errorDescription ?? L("更新失败，已保留原有分流规则。")
          report(note, failure:true)
          if feed != nil { feedError = note; scheduleRules(retry:true) }
        }
      }
    }
    return true
    #else
    return false
    #endif
  }

  func updateRules() {
    guard !updatingRules, plan.dailyRules == true else { return }
    updatingRules = true
    feedError = nil
    Task {
      defer { updatingRules = false }
      do {
        let feed = try await Task.detached(priority:.utility) { try DomainFeed.download() }.value
        // A download can finish during launch, a node test or a target edit.
        while busy || probing || pending || (running && stopping) {
          try await Task.sleep(for:.milliseconds(200))
        }
        guard plan.dailyRules == true else { return }
        #if NX_BUNDLED
        if running {
          if !applyRouting(committedPlan, feed:feed) { scheduleRules(retry:true) }
          return
        }
        #endif
        try feed.store()
        domainFeed = feed
        scheduleRules()
      } catch {
        feedError = domainFeed == nil ? L("下载失败，暂时没有在线规则。") : L("下载失败，已保留上次有效列表。")
        scheduleRules(retry:true)
      }
    }
  }
}

extension Model {
  func updateGateways(_ source: NodeSource, input: GatewayInput) {
    guard !disabled, let sub = plan.subscriptions?[source.id] else { return }
    let restore: Bool
    if case .restore = input { restore = true } else { restore = false }
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 4
    let progress = Progress(totalUnitCount: 1)
    if !restore {
      testing = Set(sub.nodes(source).map(\.id))
      measurements = queue
      measurementProgress = progress
    }
    busy = true
    report(restore ? L("正在恢复原始地址…") : L("正在匹配同一节点的备用地址…"))
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { () -> NodeGateways? in
        if restore {
          try NodeGateways.remove(source)
          return nil
        }
        let core = Engine.resource("mihomo")
        let candidates = try input.candidates(for: source, subscription: sub, core: core, progress: progress)
        guard !progress.isCancelled else { throw CancellationError() }
        let recheck: Bool
        if case .recheck = input { recheck = true } else { recheck = false }
        let includeOriginal: Bool
        if case .discover = input { includeOriginal = true } else { includeOriginal = false }
        let result = try NodeGateways.optimize(source, subscription: sub, candidates: candidates,
          core: core, queue: queue, progress: progress, recheck: recheck, includeOriginal: includeOriginal) { done, total in
            DispatchQueue.main.async {
              guard self.measurements === queue else { return }
              self.report(L("正在比较服务器地址 · 已完成 %@ / %@，每个地址测 3 次", done, total))
            }
          }
        guard !progress.isCancelled else { throw CancellationError() }
        try result.map.save(for: source)
        return result.map
      }
      DispatchQueue.main.async {
        self.busy = false
        self.measurementProgress = nil
        self.measurements = nil
        self.testing = []
        switch result {
        case .success(let map):
          let hosts = map?.applicable(to: sub)
          do {
            var updated = restore ? try sub.restoringEndpoints() : sub
            updated.gatewayMap = map
            updated.failedGateways = nil
            updated.optimizedServers = hosts
            self.plan.subscriptions?[source.id] = updated
          } catch { self.report(error.localizedDescription, failure:true); return }
          for i in self.nodes.indices where self.nodes[i].source == source.id {
            self.nodes[i].delay = nil
            self.nodes[i].probe = nil
          }
          if (sub.failedGateways != nil || (restore && sub.verifiedEndpoints != nil)) && !self.save() {
            self.plan.subscriptions?[source.id] = sub
            return
          }
          self.report(restore ? L("已恢复原始地址。") : L("对比完成，当前有 %@ 个节点使用优化地址。", hosts?.count ?? 0))
        case .failure(let error):
          if progress.isCancelled { self.report(L("已取消地址比较。")); return }
          self.report((error as? Problem)?.errorDescription ?? L("无法更新本机地址缓存。"), failure: true)
        }
      }
    }
  }
}
