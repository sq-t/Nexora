import CryptoKit
import Darwin
import Foundation

struct Subscription: Codable {
  var content: Data
  // Rebuild this per-source view from the authenticated cache on load.
  var gatewayMap: NodeGateways?
  var optimizedServers: [String: String]?
  var failedGateways: Set<String>?
  private enum CodingKeys: String, CodingKey {
    case content, issue, skipped, format, compatibility, clientFormat, invalid, unsupported
    case alternateServers, publishedEndpoints, verifiedEndpoints, updated, upload, download, total, expiry, failedGateways
  }
  var issue: String?
  // Older encrypted snapshots contain Chinese diagnostics, never localized identifiers.
  var issueText: String? { issue.map { AppLanguage.preferred.notice($0) } }
  var skipped: Int?
  var format: String?
  var compatibility: Bool?
  var clientFormat: String?
  var invalid: Int?
  var unsupported: Int?
  // Only the server field may differ. Keys are unique provider node names.
  var alternateServers: [String: String]?
  var publishedEndpoints: [String: PublishedEndpoint]?
  var verifiedEndpoints: Set<String>?
  // Transient evidence from this subscription only. Do not persist a dial
  // failure or let it follow a replacement subscription.
  var retiredUntil = [String:TimeInterval]()

  func retryCurrent(_ name:String, after failure:ProbeFailure, at now:TimeInterval) -> Bool {
    guard optimizedServers?[name] == nil, verifiedEndpoints?.contains(name) == true else { return false }
    return failure.retryVerified || (failure.earlyClose && (retiredUntil[name] ?? 0) > now)
  }
  var updated = Date()
  var upload: Int64?
  var download: Int64?
  var total: Int64?
  var expiry: Date?
  var needsFormatUpgrade: Bool {
    compatibility == true && (clientFormat == nil ||
      (clientFormat.map(FeedFormat.fromStored) == .meta && alternateServers == nil && hasPinnedAnyTLS))
  }
  var used: Int64? {
    guard let upload, let download, upload <= Int64.max - download else { return nil }
    return upload + download
  }
  var remaining: Int64? {
    guard let total, total > 0, let used else { return nil }
    return max(0, total - used)
  }
  init(_ data: Data, info: String?) {
    content = data
    for pair in (info ?? "").split(separator: ";") {
      let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).trimmed }
      guard kv.count == 2, let n = Int64(kv[1]), n >= 0 else { continue }
      switch kv[0].lowercased() {
      case "upload": upload = n
      case "download": download = n
      case "total": total = n
      case "expire": if n > 0 && n < 253402300800 { expiry = Date(timeIntervalSince1970: Double(n)) }
      default: break
      }
    }
  }
}

// Use the system resolver before TUN starts. Never log the request, response,
// redirects, or error text (a subscription URL usually includes credentials).
final class FeedRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var content = Data()
  private var errorMessage: String?
  private var info: String?
  private let limit = 8 * 1024 * 1024

  func load(_ link: String, agent: String = "clash.meta") throws -> Subscription {
    guard let url = URL(string: link), url.scheme?.lowercased() == "https",
      url.host?.isEmpty == false, url.user == nil, url.password == nil
    else { throw Problem(L("请输入服务商提供的 HTTPS 订阅链接。")) }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.urlCache = nil
    cfg.httpCookieStorage = nil
    cfg.urlCredentialStorage = nil
    cfg.timeoutIntervalForResource = 18
    cfg.timeoutIntervalForRequest = 12
    let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.setValue(agent, forHTTPHeaderField: "User-Agent")
    session.dataTask(with: request).resume()
    guard done.wait(timeout: .now() + 21) == .success else { throw Problem(L("订阅下载超时，请检查网络。")) }
    if let errorMessage { throw Problem(errorMessage) }
    guard !content.isEmpty else { throw Problem(L("订阅内容为空，请检查套餐和链接。")) }
    let start = String(decoding: content.prefix(350), as: UTF8.self).trimmed.lowercased()
    if start.hasPrefix("<") { throw Problem(L("返回了网页，请复制订阅链接而非登录页地址。")) }
    return Subscription(content, info: info)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) {
    guard request.url?.scheme == "https", request.url?.host == task.originalRequest?.url?.host else {
      errorMessage = L("订阅重定向到其他主机或不安全地址，请使用服务商的最终 HTTPS 链接。")
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    if let http = response as? HTTPURLResponse {
      let code = http.statusCode
      if !(200...299).contains(code) {
        errorMessage = errorMessage ?? ([401,403,410].contains(code)
          ? L("订阅被拒绝（HTTP %@），请核对链接或套餐有效期。", code) : L("订阅下载失败（HTTP %@）。", code))
      }
      info = http.value(forHTTPHeaderField: "Subscription-Userinfo")
    }
    if response.expectedContentLength > limit { errorMessage = L("订阅超过 8 MB。") }
    completionHandler(errorMessage == nil ? .allow : .cancel)
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    if content.count + data.count > limit {
      errorMessage = L("订阅超过 8 MB。")
      dataTask.cancel()
    } else { content.append(data) }
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    defer { done.signal() }
    guard let error, errorMessage == nil else { return }
    switch (error as? URLError)?.code {
    case .cannotFindHost, .dnsLookupFailed: errorMessage = L("无法解析订阅服务器，请检查网络和链接。")
    case .networkConnectionLost: errorMessage = L("下载时连接中断（-1005），请稍后更新。")
    case .timedOut: errorMessage = L("订阅下载超时，请检查网络。")
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
      errorMessage = L("订阅服务器 TLS 证书或握手异常。")
    default: errorMessage = L("无法连接订阅服务器（%@）。", (error as NSError).code)
    }
  }
}

enum FeedFormat: String, Codable, CaseIterable {
  case standard = "按服务商响应兼容"
  case meta = "扩展 YAML"
  case rocket = "分享链接"
  case mihomo = "原生 YAML"
  case generic = "通用"
  var title: String {
    switch self {
    case .standard: return L("自动识别")
    case .meta: return L("扩展 YAML")
    case .rocket: return L("分享链接")
    case .mihomo: return L("原生 YAML")
    case .generic: return L("通用格式")
    }
  }

  // Decode legacy preferences without exposing client names in the UI.
  static func fromStored(_ value: String) -> Self {
    switch value {
    case "Clash Meta": return .meta
    case "Shadowrocket": return .rocket
    case "Mihomo": return .mihomo
    default: return Self(rawValue: value) ?? .standard
    }
  }

  init(from decoder: Decoder) throws {
    self = Self.fromStored(try decoder.singleValueContainer().decode(String.self))
  }

  // Wire identifiers negotiate response formats with the subscription
  // server only. No local application, process or settings are consulted.
  var agent: String {
    switch self {
    case .standard: return "clash.meta"
    case .meta: return "ClashMetaForAndroid/2.11.1.Meta"
    case .rocket: return "Shadowrocket/2.2.70"
    case .mihomo: return "mihomo/1.19.35"
    case .generic: return "Nexora/0.2"
    }
  }
}

struct NodeSource: Identifiable, Hashable {
  let link: String
  let manual: Bool
  let index: Int
  var nickname: String?
  var preferred = FeedFormat.standard
  var id: String {
    (manual ? "m" : "s") + SHA256.hash(data: Data(link.utf8)).prefix(8)
      .map { String(format: "%02x", $0) }.joined()
  }
  var title: String {
    if manual { return L("手动节点 %@", index + 1) }
    return nickname ?? URL(string: link)?.host ?? L("订阅 %@", index + 1)
  }
  var prefix: String { id + " · " }
  var path: String { id + ".yaml" }
  var provider: Object {
    ["type": "file", "path": "./" + path, "override": ["additional-prefix": prefix]]
  }
}

enum ProbePhase: String {
  case setup, connect, earlyClose, warmup, measure, status, closed, reuse

  var title: String {
    switch self {
    case .setup: return L("请求配置异常")
    case .connect: return L("连接失败")
    case .earlyClose: return L("连接中断")
    case .warmup: return L("预热失败")
    case .measure: return L("请求失败")
    case .status: return L("响应非 204")
    case .closed: return L("连接已关闭")
    case .reuse: return L("连接未复用")
    }
  }
}

enum ProbeFailure: Error, Equatable {
  case phase(ProbePhase, timeout: Bool)
  var earlyClose: Bool { self == .phase(.earlyClose, timeout:false) }
  var duringConnect: Bool {
    if case .phase(.connect, _) = self { return true }
    return false
  }

  // A slow HTTPS response on a previously successful replacement is not
  // evidence that its retired address has become reachable again.
  var retryVerified: Bool {
    self == .phase(.warmup,timeout:true) || self == .phase(.measure,timeout:true)
  }

  var transient: Bool {
    switch self {
    case .service, .phase(.setup, _), .phase(.status, _): return false
    default: return true
    }
  }
  case timeout, connection, service
  var title: String {
    switch self {
    case .phase(let stage, let timeout):
      guard timeout else { return stage.title }
      switch stage {
      case .connect: return L("连接超时")
      case .warmup: return L("预热超时")
      case .measure: return L("请求超时")
      default: return L("超时")
      }
    case .timeout: return L("超时")
    case .connection: return L("连接失败")
    case .service: return L("服务异常")
    }
  }
}

enum DelayDisplay {
  static func label(for ms: Int) -> String { ms > 0 ? "\(ms) ms" : L("失败") }
  static func comparison(_ ms: Int) -> String {
    ms > 0 ? L("HTTPS 往返实测（复用连接） %@", label(for: ms)) : L("未取得有效响应")
  }
}

struct ProbeResult: Equatable {
  var samples = [Int]()
  var errors = [ProbeFailure]()
  var firstFailure: ProbeFailure?
  var originalFailures = 0
  var gatewayChanged = false
  // A different same-source TCP peer was used for this request. Only a
  // fully successful HTTPS measurement may promote it to the current entry.
  var usedPublishedPeer = false
  var fallbackFailed = false
  var fallbackError: ProbeFailure?
  // Measured around each successful core request. Excludes queueing, preview
  // startup and retries. Includes setup, warmup and local IPC.
  var elapsed = [Int]()
  var attempts: Int { samples.count + errors.count }
  private static func middle(_ values: [Int]) -> Int {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let low = sorted[(sorted.count - 1) / 2], high = sorted[sorted.count / 2]
    return low + (high - low) / 2
  }
  var median: Int { Self.middle(samples) }
  var detail: String {
    var lines = [String]()
    if let firstFailure {
      lines.append(L("首测结果为%@，已在原地址重试", firstFailure.title))
    }
    if let fallbackError { lines.append(L("备用地址 · %@", fallbackError.title)) }
    else if fallbackFailed { lines.append(L("已配置的备用地址也未通过测速")) }
    if gatewayChanged { lines.append(L("已验证并更新同一节点的服务器地址")) }
    if originalFailures > 0 { lines.append(L("原始地址失败 %@ 次，以下为备用地址结果", originalFailures)) }
    if !samples.isEmpty {
      lines.append(DelayDisplay.comparison(median))
      if samples.count > 1 {
        lines.append(L("成功样本（毫秒） ") + samples.map(String.init).joined(separator: L("、")) + L(" · 显示中位数"))
      }
      if elapsed.count == samples.count {
        let title = elapsed.count > 1 ? L("单次测速总耗时中位数") : L("测速总耗时")
        lines.append(L("%@ %@ ms（含建连和预热）", title, Self.middle(elapsed)))
      }
    }
    let failures = errors.isEmpty ? "" : " · " + errors.map(\.title).joined(separator: L("、"))
    lines.append(L("HTTPS 成功 %@/%@", samples.count, attempts) + failures)
    return lines.joined(separator: "\n")
  }
}

enum NodeOrder: String, CaseIterable {
  case original, ascending, descending
  var title: String {
    switch self {
    case .original: return L("原始顺序")
    case .ascending: return L("延迟从低到高")
    case .descending: return L("延迟从高到低")
    }
  }
  func ordered(_ nodes: [ProxyNode]) -> [ProxyNode] {
    guard self != .original else { return nodes }
    return nodes.sorted {
      let a = max(0, $0.delay ?? 0), b = max(0, $1.delay ?? 0)
      if a == 0 || b == 0 { return a > b }
      return self == .ascending ? a < b : a > b
    }
  }
}

struct ProxyNode: Identifiable, Equatable {
  let source: String
  let id: String
  let name: String
  let kind: String
  var delay: Int?
  var probe: ProbeResult?
  static let testURL = "https://www.gstatic.com/generate_204"
}

extension Plan {
  var feedLinks: [String] { feeds.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty } }
  var nodeLinks: [String] { manual.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty } }
  var sources: [NodeSource] {
    var seen = Set<String>()
    return [false, true].flatMap { manual in
      (manual ? nodeLinks : feedLinks).enumerated().compactMap { i, link -> NodeSource? in
        guard seen.insert(link).inserted else { return nil }
        var source = NodeSource(link: link, manual: manual, index: i)
        source.nickname = sourceNames?[source.id]
        source.preferred = feedFormats?[source.id] ?? .standard
        return source
      }
    }
  }
  func writeSources(to dir: URL) throws {
    for source in enabledSources {
      let bytes = try subscriptions?[source.id]?.providerContent() ?? (source.manual ? Data(source.link.utf8) : nil)
      if bytes?.isEmpty == false { try bytes?.write(to: dir.appendingPathComponent(source.path), options: .atomic) }
    }
  }
}

// HTTP/1.0 over a Unix socket inside a per-launch 0700 directory. The local
// controller never listens on TCP. Only send names read back from this core.
struct NodeAPI {
  let dir: URL
  var path: String { dir.appendingPathComponent("nodes.sock").path }
  func request(_ route: String, _ method: String = "GET", body: Object? = nil,
               alternate: (() -> Void)? = nil) throws -> Object {
    let fault = Problem(L("节点服务未就绪，请重试。"))
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw fault }
    defer { close(fd) }
    var timeout = timeval(tv_sec: 10, tv_usec: 0)
    for opt in [SO_RCVTIMEO, SO_SNDTIMEO] {
      setsockopt(fd, SOL_SOCKET, opt, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let n = MemoryLayout<sockaddr_un>.size
    addr.sun_len = UInt8(n)
    guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw fault }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
    let status = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(n)) }
    }
    guard status == 0 else { throw fault }
    let payload = try body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
    let header = "\(method) \(route) HTTP/1.0\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
    let buffer = Data(header.utf8) + payload
    try buffer.withUnsafeBytes { ptr in
      var i = 0
      while i < buffer.count {
        let sent = write(fd, ptr.baseAddress!.advanced(by: i), buffer.count - i)
        guard sent > 0 else { throw fault }
        i += sent
      }
    }
    var response = Data()
    var buf = [UInt8](repeating: 0, count: 16384)
    while response.count < 32 * 1024 * 1024 {
      let count = read(fd, &buf, buf.count)
      guard count >= 0 else { throw fault }
      if count == 0 { break }
      response.append(contentsOf: buf.prefix(count))
    }
    guard let sep = response.range(of: Data("\r\n\r\n".utf8)),
      let code = Int(String(decoding: response.prefix(12).suffix(3), as: UTF8.self)) else { throw fault }
    if let alternate, String(decoding:response[..<sep.lowerBound],as:UTF8.self)
      .components(separatedBy:"\r\n").contains(where: { $0.lowercased() == "x-nexora-alternate: 1" }) {
      alternate()
    }
    guard (200...299).contains(code) else {
      if route.contains("/healthcheck?") {
        if code == 503 || code == 504,
          let json = try? JSONSerialization.jsonObject(with: response[sep.upperBound...]) as? Object,
          let value = json["phase"] as? String, let phase = ProbePhase(rawValue: value) {
          throw ProbeFailure.phase(phase, timeout: code == 504)
        }
        if code == 504 { throw ProbeFailure.timeout }
        if code == 503 { throw ProbeFailure.connection }
      }
      throw Problem(L("节点操作失败（%@）。", code))
    }
    if code == 204 { return [:] }
    guard let result = try? JSONSerialization.jsonObject(with: response[sep.upperBound...]) as? Object
    else { throw fault }
    return result
  }

  func items(_ sources: [NodeSource]) throws -> [ProxyNode] {
    guard let providers = try request("/providers/proxies")["providers"] as? [String: Object] else {
      throw Problem(L("无法读取节点列表。"))
    }
    return sources.flatMap { source -> [ProxyNode] in
      let proxies = providers[source.id]?["proxies"] as? [Object] ?? []
      return proxies.compactMap { p -> ProxyNode? in
        guard let id = p["name"] as? String, id.hasPrefix(source.prefix),
          let kind = p["type"] as? String else { return nil }
        let history = p["history"] as? [Object]
        return ProxyNode(source: source.id, id: id, name: String(id.dropFirst(source.prefix.count)),
          kind: kind, delay: history?.last?["delay"] as? Int)
      }
    }
  }

  func choose(_ id: String?) throws {
    let name = id ?? "REJECT"
    _ = try request("/proxies/Nodes", "PUT", body: ["name": name])
    guard try request("/proxies/Nodes")["now"] as? String == name else {
      throw Problem(L("节点已变更，请刷新列表。"))
    }
  }

  func delay(_ node: ProxyNode, url: String = ProxyNode.testURL, timeout: Int = 6000, retryEarlyClose: Bool = false, batch: Bool = false,
             alternate: (() -> Void)? = nil) throws -> Int {
    let safe = CharacterSet.alphanumerics
    guard let name = node.id.addingPercentEncoding(withAllowedCharacters: safe),
      let target = url.addingPercentEncoding(withAllowedCharacters: safe) else { throw Problem(L("节点名称无效。")) }
    let retry = (retryEarlyClose ? "&retryEarlyClose=1" : "") + (batch ? "&batch=1" : "")
    let pair = alternate == nil ? "" : "&pair=1"
    let result = try request("/providers/proxies/\(node.source)/\(name)/healthcheck?timeout=\(timeout)&expected=204&url=\(target)\(retry)\(pair)",alternate:alternate)
    guard let ms = result["delay"] as? Int, ms > 0 else { throw ProbeFailure.connection }
    return ms
  }

  func probe(_ node: ProxyNode, rounds: Int, progress: Progress, url: String = ProxyNode.testURL, timeout: Int = 6000, retryEarlyClose: Bool = false, batch: Bool = false, compare: Bool = false) -> ProbeResult {
    var result = ProbeResult()
    for _ in 0..<rounds {
      if progress.isCancelled { break }
      let start = DispatchTime.now().uptimeNanoseconds
      do {
        let mark: (() -> Void)? = compare && batch && rounds == 1 ? { result.usedPublishedPeer = true } : nil
        let ms = try delay(node, url: url, timeout: timeout, retryEarlyClose: retryEarlyClose, batch: batch, alternate:mark)
        let duration = DispatchTime.now().uptimeNanoseconds - start
        result.samples.append(ms)
        result.elapsed.append(max(1, Int(duration / 1_000_000)))
      } catch { result.errors.append(error as? ProbeFailure ?? .service) }
    }
    return result
  }

  // No tunnel, no VPN credentials, no periodic health checks during preview.
  static func preview<T>(_ plan: Plan, core: URL = Engine.resource("mihomo"),
    uplink: String? = nil, hosts: [String:[String]] = [:], pairs:[String:[String]] = [:], use: (NodeAPI, [ProxyNode]) throws -> T) throws -> T {
    let session = try Preview(plan, core:core, uplink:uplink, hosts:hosts, pairs:pairs)
    defer { session.close() }
    return try use(session.api, session.nodes)
  }

  final class Preview {
    let api: NodeAPI
    private let process = Process()
    private(set) var nodes = [ProxyNode]()

    func close() {
      if process.isRunning { process.terminate() }
      if process.processIdentifier > 0 { process.waitUntilExit() }
      try? FileManager.default.removeItem(at: api.dir)
    }

    init(_ plan: Plan, core: URL, uplink: String?, hosts: [String:[String]], pairs:[String:[String]] = [:]) throws {
      let dir = URL(fileURLWithPath: "/private/tmp/Nexora-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
      api = NodeAPI(dir: dir)
      var ready = false
      defer { if !ready { close() } }
      try plan.writeSources(to: dir)
      if !pairs.isEmpty, let bytes = try? JSONSerialization.data(withJSONObject:pairs) {
        // Private per-batch metadata. Missing file simply disables comparison.
        _ = FileManager.default.createFile(atPath:dir.appendingPathComponent("probe-pairs.json").path,
                                           contents:bytes, attributes:[.posixPermissions:0o600])
      }
      let sources = plan.enabledSources.filter { $0.manual || plan.subscriptions?[$0.id]?.issue == nil && plan.subscriptions?[$0.id] != nil }
      if sources.isEmpty { ready = true; return }
      var config: Object = [
        "tcp-concurrent": true, "dns": Plan.nodeDNS,
        "unified-delay": true, "external-controller-unix": api.path, "tun": ["enable": false], "log-level": "silent",
        "proxy-providers": Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.provider) }),
        "proxy-groups": [["name": "Nodes", "type": "select", "use": sources.map(\.id)] as Object],
        "rules": ["MATCH,REJECT"], "profile": ["store-selected": false]
      ]
      if let uplink { config["interface-name"] = uplink }
      if !hosts.isEmpty { config["hosts"] = hosts }
      let data = try JSONSerialization.data(withJSONObject: config, options: [.withoutEscapingSlashes])
      let p = process, input = Pipe()
      p.executableURL = core
      p.arguments = ["-d", dir.path, "-f", "/dev/stdin"]
      p.standardInput = input
      p.standardOutput = FileHandle.nullDevice
      p.standardError = FileHandle.nullDevice
      try p.run()
      try input.fileHandleForWriting.write(contentsOf: data)
      try input.fileHandleForWriting.close()
      for _ in 0..<100 {
        guard p.isRunning else { break }
        Thread.sleep(forTimeInterval: 0.05)
        if let rows = try? api.items(sources), let group = try? api.request("/proxies/Nodes"),
          group["all"] != nil {
          if Set(rows.map(\.source)).count == sources.count { nodes = rows; ready = true; return }
          // A failed file provider can coexist with working ones.
          if FileManager.default.fileExists(atPath: api.path) && !rows.isEmpty {
            Thread.sleep(forTimeInterval: 0.18)
            nodes = try api.items(sources); ready = true; return
          }
        }
      }
      if p.isRunning, let rows = try? api.items(sources), !rows.isEmpty { nodes = rows; ready = true; return }
      throw Problem(L("无法启动本机节点服务。请重新打开 Nexora。"))
    }
  }
}

extension NodeSource {
  func validate() throws {
    guard !link.contains("\n"), !link.contains("\r") else { throw Problem(L("每次只添加一个来源。")) }
    if manual {
      let scheme = link.components(separatedBy: "://").first ?? ""
      guard ["ss","ssr","vmess","vless","trojan","hysteria","hysteria2","hy2","tuic",
        "anytls","socks","socks5","http","https"].contains(scheme), link.contains("://")
      else { throw Problem(L("节点格式不支持，请粘贴完整的节点分享链接。")) }
    } else {
      guard let url = URLComponents(string: link), url.scheme?.lowercased() == "https",
        url.host?.isEmpty == false, url.user == nil, url.password == nil
      else { throw Problem(L("请使用有效的 HTTPS 订阅地址。")) }
    }
  }
}

extension Subscription {
  func normalized(core: URL = Engine.resource("mihomo")) throws -> Subscription {
    let task = Process(), input = Pipe(), output = Pipe()
    task.executableURL = core
    task.arguments = ["nexora-import"]
    task.standardInput = input
    task.standardOutput = output
    task.standardError = FileHandle.nullDevice
    try task.run()
    DispatchQueue.global().async {
      try? input.fileHandleForWriting.write(contentsOf: content)
      try? input.fileHandleForWriting.close()
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0,
      let result = try? JSONSerialization.jsonObject(with: data) as? Object,
      let proxies = result["proxies"] as? [Object] else { throw Problem(L("无法解析节点文件。")) }
    var copy = self
    copy.content = data
    copy.skipped = result["skipped"] as? Int
    copy.format = result["format"] as? String
    copy.invalid = result["invalid"] as? Int
    copy.unsupported = result["unsupported"] as? Int
    if proxies.isEmpty {
      copy.content = Data()
      if (copy.unsupported ?? 0) > 0 { copy.issue = "节点协议不受支持，请切换订阅格式。" }
      else if (copy.invalid ?? 0) > 0 { copy.issue = "节点参数无效，请检查地址、端口及协议参数。" }
      else if copy.format?.hasSuffix("yaml") == true && copy.skipped == 0 {
        copy.issue = "服务商返回的节点列表为空，请检查套餐或更换订阅格式。"
      } else { copy.issue = "未找到兼容节点，请使用 YAML、通用 Base64 或节点分享链接。" }
      if let expiry, expiry < Date() { copy.issue = "套餐已到期，服务商没有返回可用节点。" }
      else if remaining == 0 { copy.issue = "套餐流量已用完，服务商没有返回可用节点。" }
    }
    return copy
  }
}

extension Plan {
  var enabledSources: [NodeSource] { sources.filter { disabledSources?.contains($0.id) != true } }

  mutating func renameSource(_ source: NodeSource, name: String) {
    var names = sourceNames ?? [:]
    names[source.id] = name.trimmed.isEmpty ? nil : name.trimmed
    sourceNames = names
  }

  mutating func replaceSource(_ previous: NodeSource?, with link: String?, manual single: Bool) throws {
    var links = single ? nodeLinks : feedLinks
    let index = previous.flatMap { links.firstIndex(of: $0.link) }
    if let link {
      let source = NodeSource(link: link, manual: single, index: index ?? links.count)
      try source.validate()
      guard !sources.contains(where: { $0.link == link && $0.id != previous?.id }) else {
        throw Problem(L("这个来源已存在。"))
      }
      if let index { links[index] = link } else { links.append(link) }
    } else if let previous { links.removeAll { $0 == previous.link } }
    if single { manual = links.joined(separator: "\n") } else { feeds = links.joined(separator: "\n") }
    if let previous {
      subscriptions?[previous.id] = nil
      sourceNames?[previous.id] = nil
      feedFormats?[previous.id] = nil
      disabledSources?.remove(previous.id)
      if chosen?.hasPrefix(previous.prefix) == true { chosen = nil }
    }
  }
}

extension Subscription {
  func nodes(_ source: NodeSource) -> [ProxyNode] {
    guard let doc = try? JSONSerialization.jsonObject(with: content) as? Object,
      let list = doc["proxies"] as? [Object] else { return [] }
    return list.compactMap { value in
      guard let name = value["name"] as? String, let kind = value["type"] as? String else { return nil }
      return ProxyNode(source: source.id, id: source.prefix + name, name: name, kind: kind, delay: nil)
    }
  }

  mutating func removeNotices() {
    guard var doc = try? JSONSerialization.jsonObject(with: content) as? Object,
      let rows = doc["proxies"] as? [Object] else { return }
    let retained = rows.filter { row in
      guard let name = row["name"] as? String else { return true }
      return name.range(of: #"^发布页\s*[:：]\s*(?:https?://)?[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}(?:/\S*)?$"#,
                        options: .regularExpression) == nil
    }
    guard retained.count != rows.count else { return }
    let count = (skipped ?? 0) + rows.count - retained.count
    doc["skipped"] = count
    doc["proxies"] = retained
    guard let data = try? JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
    skipped = count
    content = retained.isEmpty ? Data() : data
    if retained.isEmpty { issue = "该格式仅包含订阅公告。" }
  }

  static func retrieve(_ source: NodeSource,
    download: (String, String) throws -> Subscription = { try FeedRequest().load($0, agent: $1) },
    core: URL = Engine.resource("mihomo")) throws -> Subscription {
    try source.validate()
    if source.manual {
      let result = try Subscription(Data(source.link.utf8), info: nil).normalized(core: core)
      if let issue = result.issueText { throw Problem(issue) }
      guard result.nodes(source).count == 1 else { throw Problem(L("每次请只添加一个节点。")) }
      return result
    }
    func fetch(_ format: FeedFormat) throws -> Subscription {
      var result = try download(source.link, format.agent).normalized(core: core)
      result.removeNotices()
      return result
    }
    if source.preferred != .standard {
      var result = try fetch(source.preferred)
      result.clientFormat = source.preferred.rawValue
      return result
    }
    var first = try fetch(.standard)
    // Only negotiate another document on subscription refresh, never while probing.
    if first.issue == nil, first.remaining != 0, first.expiry.map({ $0 > Date() }) ?? true,
      first.canCompareEndpoints {
      first.attachEndpoints(from: try? fetch(.mihomo))
    }
    guard first.issue != nil, first.remaining != 0, first.expiry.map({ $0 > Date() }) ?? true else {
      return first
    }
    // Some services return quota and a policy-only template for clash.meta.
    // Negotiate the bundled core's format on the same URL, then try generic links.
    var result = first
    result.compatibility = false
    var lastError: String?
    for format in FeedFormat.allCases.dropFirst() {
      do {
        var alternate = try fetch(format)
        guard alternate.issue == nil else { continue }
        alternate.compatibility = true
        alternate.clientFormat = format.rawValue
        alternate.upload = first.upload ?? alternate.upload
        alternate.download = first.download ?? alternate.download
        alternate.total = first.total ?? alternate.total
        alternate.expiry = first.expiry ?? alternate.expiry
        if format == .meta && alternate.hasPinnedAnyTLS {
          let links = try? fetch(.rocket)
          alternate.attachAlternates(from: links)
        }
        return alternate
      } catch {
        lastError = (error as? Problem)?.errorDescription ?? L("请求失败。")
      }
    }
    if let lastError { result.issue = (first.issue ?? "") + " 兼容格式" + lastError }
    return result
  }
}

struct NodeCatalog {
  var plan: Plan
  var errors = [String: String]()
  private(set) var refreshed = Set<String>()
  var nodes: [ProxyNode] {
    plan.enabledSources.flatMap { plan.subscriptions?[$0.id]?.nodes($0) ?? [] }
  }
  // A successful refresh starts a new measurement history even when the
  // server returned identical bytes. Keep cached and failed sources intact.
  func nodes(preserving previous: [ProxyNode]) -> [ProxyNode] {
    let saved = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
    return nodes.map { node in
      guard !refreshed.contains(node.source), let old = saved[node.id] else { return node }
      var row = node
      row.probe = old.probe
      row.delay = old.delay
      return row
    }
  }
  mutating func refresh(ids: Set<String>?, live: URL?,
    retrieve: (NodeSource) throws -> Subscription = { try Subscription.retrieve($0) }) {
    refreshed.removeAll()
    errors.removeAll()
    var cache = plan.subscriptions ?? [:]
    for source in plan.enabledSources {
      let id = source.id
      let old = cache[id]
      if let ids {
        if !ids.contains(id) { continue }
      } else if let old, source.manual || (old.issue == nil && !old.needsFormatUpgrade && Date().timeIntervalSince(old.updated) < 21600) {
        continue
      }
      do {
        var new = try retrieve(source)
        if let old {
          new.keepVerifiedServers(from: old)
          new.retainPublishedAlternatives(source, from: old)
        }
        new.restoreGateways(source)
        if let issue = new.issueText, let old, !old.content.isEmpty,
          new.remaining != 0, new.expiry.map({ $0 > Date() }) ?? true {
          throw Problem(issue)
        }
        if let live {
          guard let old, old.issue == nil else {
            throw Problem(L("此来源未在运行，停止分流后可重新加载。"))
          }
          if let issue = new.issueText { throw Problem(issue) }
          if old.content != new.content || old.optimizedServers != new.optimizedServers {
            try NodeAPI(dir: live).replace(source, old: old, with: new)
          }
        }
        cache[id] = new
        refreshed.insert(id)
      } catch {
        let reason = (error as? Problem)?.errorDescription ?? L("无法加载节点。")
        errors[id] = reason + (old?.content.isEmpty == false ? L(" 已保留上次列表。") : "")
      }
    }
    plan.subscriptions = cache
    if let choice = plan.chosen, !nodes.contains(where: { $0.id == choice }) {
      plan.chosen = nil
      if let live { try? NodeAPI(dir: live).choose(nil) }
    }
  }
}

// Two formats can publish different gateways for the same pinned AnyTLS account.
// Never import a second profile's TLS policy or switch the user's selected node.
extension Subscription {
  var entries: [Object] {
    (try? JSONSerialization.jsonObject(with: content) as? Object)?["proxies"] as? [Object] ?? []
  }

  // A single subscription can publish different host/port pairs for the same
  // authenticated node. Never combine the host from one pair with another port.
  struct PublishedEndpoint: Codable, Equatable {
    let host: String
    let port: UInt16

    init?(_ row: Object) {
      guard let h = row["server"] as? String, NodeGateways.valid(h),
        let value = row["port"], let p = UInt16(String(describing:value)), p > 0 else { return nil }
      host = h
      port = p
    }
  }

  private static func eligible(_ row: Object) -> Bool {
    guard NodeGateways.identity(row) != nil, PublishedEndpoint(row) != nil else { return false }
    return ["trojan", "vless", "vmess", "hysteria2"].contains(row["type"] as? String ?? "")
  }

  var canCompareEndpoints: Bool { entries.contains(where: Self.eligible) }

  // Only use a strictly matched published endpoint. A shared display name
  // or a recommendation from a different subscription is never sufficient.
  static func probePairs(_ targets:[ProxyNode], plan:Plan) -> [String:[String]] {
    var pairs = [String:[String]]()
    for (source,nodes) in Dictionary(grouping:targets,by:\.source) {
      guard nodes.count >= 8, let sub = plan.subscriptions?[source],
        let published = sub.publishedEndpoints, !published.isEmpty else { continue }
      let selected = Set(nodes.map(\.id))
      let groups = Dictionary(grouping:sub.entries) { ($0["server"] as? String)?.lowercased() ?? "" }
      for (host,rows) in groups where rows.count >= 4 && NodeGateways.isPublicDomain(host) {
        var group = [String:[String]]()
        for row in rows {
          guard let name = row["name"] as? String, selected.contains(source + " · " + name),
            sub.optimizedServers?[name] == nil, sub.verifiedEndpoints?.contains(name) != true,
            Self.eligible(row), row["type"] as? String != "hysteria2",
            (row["network"] as? String ?? "tcp") == "tcp",
            let peer = published[name], let primary = PublishedEndpoint(row), peer.port > 0,
            peer.host.lowercased() != host, NodeGateways.isPublicDomain(peer.host) else { continue }
          // Preserve both published sockets. Never mix one host with the
          // other endpoint's port, even for a transient dial.
          group[source + " · " + name] = [host + ":" + String(primary.port), peer.host + ":" + String(peer.port)]
        }
        if group.count >= 4 { pairs.merge(group,uniquingKeysWith:{ first,_ in first }) }
      }
    }
    return pairs
  }

  // Require the same credentials, TLS identity, transport and options. Keep
  // the original client TLS implementation even when the other format sets one.
  private func endpointMatches(_ other: Subscription) -> [String: PublishedEndpoint] {
    guard other.issue == nil, other.remaining != 0, other.expiry.map({ $0 > Date() }) ?? true else { return [:] }
    let peers = Dictionary(grouping: other.entries) { $0["name"] as? String ?? "" }
    var matched = [String: PublishedEndpoint]()
    for row in entries where Self.eligible(row) {
      guard let name = row["name"] as? String, let group = peers[name], group.count == 1,
        var peer = group.first, Self.eligible(peer), let endpoint = PublishedEndpoint(peer),
        endpoint != PublishedEndpoint(row) else { continue }
      // The omitted skip-cert-verify option is false. Compare that default
      // explicitly, but never treat an actual change in trust as equivalent.
      guard (peer["skip-cert-verify"] as? Bool ?? false) ==
            (row["skip-cert-verify"] as? Bool ?? false) else { continue }
      for key in ["server", "port", "client-fingerprint", "skip-cert-verify"] { peer[key] = row[key] }
      guard let original = try? JSONSerialization.data(withJSONObject:row, options:.sortedKeys),
        let comparison = try? JSONSerialization.data(withJSONObject:peer, options:.sortedKeys),
        original == comparison else { continue }
      matched[name] = endpoint
    }
    return matched
  }

  mutating func attachEndpoints(from other: Subscription?) {
    publishedEndpoints = other.map { endpointMatches($0) } ?? [:]
  }

  private static func pinned(_ node: Object) -> Bool {
    guard node["type"] as? String == "anytls",
      let pin = node["fingerprint"] as? String, pin.utf8.count == 64,
      pin.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
      let sni = node["sni"] as? String, !sni.isEmpty,
      let password = node["password"] as? String, !password.isEmpty else { return false }
    return true
  }

  var hasPinnedAnyTLS: Bool { entries.contains(where: Self.pinned) }

  var quickRetryNames: Set<String> {
    Set(entries.compactMap { row in
      guard let name = row["name"] as? String else { return nil }
      if publishedEndpoints?[name] != nil && Self.eligible(row) { return name }
      return Self.pinned(row) && alternateServers?[name] != nil ? name : nil
    })
  }

  private func matchingServers(in other: Subscription) -> [String: String] {
    let candidates = Dictionary(grouping: other.entries, by: { $0["name"] as? String ?? "" })
    var result = [String: String]()
    for node in entries where Self.pinned(node) {
      guard let name = node["name"] as? String, !name.isEmpty,
        let matches = candidates[name], matches.count == 1, let peer = matches.first,
        Self.pinned(peer), let server = peer["server"] as? String, !server.isEmpty,
        server != node["server"] as? String,
        ["sni", "password", "fingerprint"].allSatisfy({ node[$0] as? String == peer[$0] as? String }),
        let port = node["port"], let otherPort = peer["port"],
        String(describing: port) == String(describing: otherPort) else { continue }
      result[name] = server
    }
    return result
  }

  mutating func attachAlternates(from links: Subscription?) {
    alternateServers = links.map { matchingServers(in: $0) } ?? [:]
  }

  // A changed subscription may rotate the server without changing the
  // authenticated node. Retain the old address as a candidate for one refresh.
  mutating func retainPublishedAlternatives(_ source: NodeSource, from old: Subscription) {
    guard !source.manual, old.issue == nil, issue == nil, old.content != content,
      let previous = try? NodeGateways.match(source, subscription: self, candidate: old) else { return }
    var alternatives = alternateServers ?? [:]
    for (name, host) in previous.applicable(to: self) where alternatives[name] == nil && publishedEndpoints?[name] == nil {
      alternatives[name] = host
    }
    alternateServers = alternatives
  }

  mutating func keepVerifiedServers(from old: Subscription) {
    var retained = Set<String>()
    if let candidates = alternateServers, !candidates.isEmpty {
      retained.formUnion(matchingServers(in: old).filter { candidates[$0.key] == $0.value }.keys)
    }
    if let candidates = publishedEndpoints, !candidates.isEmpty {
      // A previous primary by itself isn't evidence of a successful fallback.
      let switched = old.verifiedEndpoints ?? []
      retained.formUnion(endpointMatches(old).compactMap { name, endpoint in
        switched.contains(name) && candidates[name] == endpoint ? name : nil
      })
    }
    if !retained.isEmpty, let updated = try? swapping(retained) { self = updated }
  }

  func restoringEndpoints() throws -> Subscription {
    var copy = self
    copy.gatewayMap = nil
    copy.optimizedServers = nil
    copy.failedGateways = nil
    if let active = verifiedEndpoints, !active.isEmpty {
      copy = try copy.swapping(active)
      guard copy.verifiedEndpoints == nil else { throw Problem(L("原始地址不可用，请更新订阅。")) }
    }
    return copy
  }

  func swapping(_ names: Set<String>) throws -> Subscription {
    var copy = self
    for name in names { copy.retiredUntil[name] = nil }
    let optimized = names.filter { optimizedServers?[$0] != nil }
    for name in optimized {
      copy.optimizedServers?[name] = nil
      if copy.failedGateways == nil { copy.failedGateways = [] }
      copy.failedGateways?.insert(name)
    }
    let remaining = names.subtracting(optimized)
    guard !remaining.isEmpty,
      var doc = try JSONSerialization.jsonObject(with: content) as? Object,
      var rows = doc["proxies"] as? [Object] else { return copy }
    for index in rows.indices {
      guard let name = rows[index]["name"] as? String, remaining.contains(name) else { continue }
      if let other = publishedEndpoints?[name], Self.eligible(rows[index]),
        let prior = PublishedEndpoint(rows[index]), NodeGateways.valid(other.host), other.port > 0 {
        copy.publishedEndpoints?[name] = prior
        rows[index]["server"] = other.host
        rows[index]["port"] = Int(other.port)
        var active = copy.verifiedEndpoints ?? []
        if !active.insert(name).inserted { active.remove(name) }
        copy.verifiedEndpoints = active.isEmpty ? nil : active
      } else if let other = alternateServers?[name], Self.pinned(rows[index]) {
        copy.alternateServers?[name] = rows[index]["server"] as? String
        rows[index]["server"] = other
      }
    }
    doc["proxies"] = rows
    copy.content = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
    return copy
  }
}

// Apply the file and live provider together. Do not publish a successful test
// of an alternate address if the running engine couldn't actually install it.
extension NodeAPI {
  func replace(_ source: NodeSource, old: Subscription, with replacement: Subscription) throws {
    let path = dir.appendingPathComponent(source.path)
    let route = "/providers/proxies/" + source.id
    try replacement.providerContent().write(to: path, options: .atomic)
    do { _ = try request(route, "PUT") }
    catch {
      try? old.providerContent().write(to: path, options: .atomic)
      _ = try? request(route, "PUT")
      throw error
    }
  }
}

// Keep distinct service ports busy without opening a burst of connections
// to a single socket. Group after applying any validated server overrides.
struct ProbeSchedule {
  struct Endpoint: Hashable {
    let host: String
    let port: String
  }

  let groups: [[ProxyNode]]
  let endpoints: [String: Endpoint]
  let verifiedSingletons: Set<String>

  init(_ targets: [ProxyNode], plan: Plan) {
    var addresses = [String: Endpoint]()
    for id in Set(targets.map(\.source)) {
      guard let sub = plan.subscriptions?[id] else { continue }
      for entry in sub.entries {
        guard let name = entry["name"] as? String,
          let host = sub.optimizedServers?[name] ?? entry["server"] as? String else { continue }
        addresses[id + " · " + name] = Endpoint(host:host.lowercased(), port:String(describing:entry["port"] ?? ""))
      }
    }
    var indices = [String: Int]()
    var buckets = [[ProxyNode]]()
    for node in targets {
      let key = addresses[node.id]?.host ?? node.id
      if indices[key] == nil { indices[key] = buckets.count; buckets.append([]) }
      buckets[indices[key]!].append(node)
    }
    groups = buckets
    endpoints = addresses
    verifiedSingletons = Set(buckets.compactMap { group in
      guard group.count == 1, let node = group.first,
            plan.subscriptions?[node.source]?.verifiedEndpoints?.contains(node.name) == true
      else { return nil }
      return node.id
    })
  }

  var interleaved: [ProxyNode] {
    var active = groups.map { $0[...] }
    var nodes = [ProxyNode]()
    while !active.isEmpty {
      for index in active.indices { nodes.append(active[index].removeFirst()) }
      active.removeAll { $0.isEmpty }
    }
    return nodes
  }

  // Validate a failing gateway independently of other gateways. Keep
  // subsequent waves bounded and stop when a full wave fails to recover.
  struct RetryGroup {
    private var pending: ArraySlice<ProxyNode>
    private(set) var testing: [ProxyNode]
    init(_ nodes: [ProxyNode]) {
      testing = Array(nodes.prefix(2))
      pending = nodes.dropFirst(2)
    }

    mutating func advance(successes: Set<String>) -> [ProxyNode] {
      guard testing.contains(where: { successes.contains($0.id) }) else {
        testing = []
        let skipped = Array(pending)
        pending = []
        return skipped
      }
      testing = Array(pending.prefix(10))
      pending = pending.dropFirst(testing.count)
      return []
    }
  }

  // Give fresh probes priority. Once a majority of the source has actually
  // succeeded, idle slots can recover isolated misses without waiting for the
  // slowest first probe. Otherwise leave the decision to the outage check.
  final class Pool {
    typealias Job = (node: ProxyNode, endpoint: Endpoint, previous: ProbeResult?, start: TimeInterval, alternate: Bool, paired: Bool)
    // Keep the full pause before trying a different gateway. When a whole
    // path is closing, later ports have already waited most of that pause.
    struct DisconnectWindow {
      let first: TimeInterval
      var count = 0

      mutating func record(at now: TimeInterval) -> TimeInterval? {
        count += 1
        guard count >= 8 else { return nil }
        return sharedDeadline(since:now)
      }

      func sharedDeadline(since failure: TimeInterval) -> TimeInterval {
        max(first + 5, failure + 0.8)
      }
    }
    private struct RetryPath: Hashable {
      let source: String
      let primary: String
      let alternate: String
    }
    private struct Gateway: Hashable {
      let source: String
      let host: String
    }
    private let lock = NSLock()
    private var pending: [(ProxyNode, Endpoint)]
    private var deferred = [Job]()
    private var alternates = [Job]()
    private var pairedChecks = [Job]()
    private let allowPairs: Bool
    private var eligibleFailures = 0
    private var overlapping = false
    private var verified = [String:Int]()
    private var startedBackups = [String:Int]()
    private let originalEndpoints: [String:Endpoint]
    private var rechecked = [String:Set<Endpoint>]()
    private let primaryHosts: Set<String>
    private let verifiedSingletons: Set<String>
    private var gatewayTotals = [Gateway:Int]()
    private var gatewaySuccesses = [Gateway:Int]()
    private var trials = [RetryPath:Int]()
    private var passes = [RetryPath:Int]()
    private var misses = [RetryPath:Int]()
    private var windows = [RetryPath:DisconnectWindow]()
    private var retryAfter = [String:TimeInterval]()
    private var connectTimeouts = [String:Int]()
    private var congested = Set<String>()
    private var coolStart: TimeInterval = 0
    private var coolHosts = [String:TimeInterval]()
    private let totals: [String:Int]
    private let largeHosts: Set<String>
    private var successes = [String:Int]()
    private var workingHosts = Set<String>()
    private var hosts = [String:Int]()
    private var sockets = [Endpoint:Int]()
    private var retryHosts = [String:Int]()
    private var retries = 0
    private let retry: Bool
    private var nextStart: TimeInterval = 0
    private var hostStart = [String:TimeInterval]()
    private let paced: Bool

    init(_ schedule: ProbeSchedule, retry: Bool, allowPairs: Bool = false) {
      self.allowPairs = allowPairs
      originalEndpoints = schedule.endpoints
      pending = schedule.interleaved.map { ($0, schedule.endpoints[$0.id] ?? Endpoint(host:$0.id, port:"")) }
      primaryHosts = Set(pending.map { $0.1.host })
      verifiedSingletons = schedule.verifiedSingletons
      totals = Dictionary(grouping: pending, by: { $0.0.source }).mapValues(\.count)
      largeHosts = Set(schedule.groups.compactMap { group in
        guard group.count > 36, let node = group.first else { return nil }
        return schedule.endpoints[node.id]?.host
      })
      self.retry = retry
      paced = pending.count > 4
      for (node, ep) in pending {
        gatewayTotals[Gateway(source:node.source, host:ep.host), default:0] += 1
      }
    }

    func take() -> Job? {
      lock.lock()
      defer { lock.unlock() }
      func available(_ ep: Endpoint, retrying: Bool) -> Bool {
        let large = largeHosts.contains(ep.host)
        guard hosts[ep.host, default:0] < (large ? 24 : 18), sockets[ep, default:0] < 2 else { return false }
        return !retrying || (retries < NodeBench.retryConcurrency &&
          retryHosts[ep.host, default:0] < (retry ? 10 : 6) && sockets[ep, default:0] == 0)
      }
      // Failures on a busy path must not impose a long pause on an
      // unrelated gateway in the same subscription.
      func due(_ job: Job) -> TimeInterval {
        guard job.start > 0, let original = originalEndpoints[job.node.id] else { return 0 }
        if let at = retryAfter[job.node.id] { return at }
        let path = RetryPath(source:job.node.source, primary:original.host, alternate:job.endpoint.host)
        guard let window = windows[path], window.count >= 3 else { return job.start + 0.8 }
        // The port mapping must be intact. For a busy shared gateway the
        // cooldown starts at the first disconnect, even for queued retries.
        if original.host != job.endpoint.host, original.port == job.endpoint.port,
           gatewayTotals[Gateway(source:path.source, host:path.primary), default:0] >= 18 {
          return window.sharedDeadline(since:job.start)
        }
        return job.start + 5
      }
      let now = ProcessInfo.processInfo.systemUptime
      var job: Job
      if let i = pending.firstIndex(where: { available($0.1, retrying:retry) }) {
        let (node, endpoint) = pending.remove(at:i)
        job = (node, endpoint, nil, 0, false, false)
      } else if let i = pairedChecks.firstIndex(where: { available($0.endpoint, retrying:true) }) {
        job = pairedChecks.remove(at:i)
      } else if let i = deferred.firstIndex(where: {
        // An endpoint used by just one node can never get a sibling success.
        // Only advance an already authorized retry after a verified switch
        // and a successful proxy dial. Keep the majority and socket limits.
        successes[$0.node.source, default:0] * 2 > totals[$0.node.source, default:0] &&
          (workingHosts.contains($0.endpoint.host) ||
            (verifiedSingletons.contains($0.node.id) && $0.previous?.errors.first?.earlyClose == true)) &&
          available($0.endpoint, retrying:true)
      }) {
        job = deferred.remove(at:i)
      // A small set of failed dials would otherwise wait for the final
      // healthy port, then start a new 3.5 s verification window. Keep both
      // probes in the same bounded pool. Never promote a TCP-only result.
      } else if allowPairs, !retry, pending.isEmpty, eligibleFailures <= 4,
                hosts.values.reduce(0,+) >= 2, retries + 2 <= NodeBench.retryConcurrency,
                let i = alternates.firstIndex(where: { candidate in
        let source = candidate.node.source
        guard let failure = candidate.previous?.errors.first,
          failure.duringConnect || failure.retryVerified,
          let original = originalEndpoints[candidate.node.id],
          original.host != candidate.endpoint.host, original.port == candidate.endpoint.port,
          totals[source, default:0] >= 18, successes[source, default:0] * 2 > totals[source, default:0],
          available(original, retrying:true), available(candidate.endpoint, retrying:true) else { return false }
        return true
      }), let original = originalEndpoints[alternates[i].node.id] {
        job = alternates.remove(at:i)
        pairedChecks.append((job.node, original, job.previous, 0, false, true))
      // Workers exit when they cannot take a job. If the fifth failure
      // arrived late, starting recovery on the last worker serializes the
      // entire backlog. Leave it for the fresh bounded pool instead.
      } else if eligibleFailures > 4,
                overlapping || !pending.isEmpty || hosts.values.reduce(0,+) + 1 >= min(eligibleFailures, NodeBench.retryConcurrency),
                let i = alternates.indices.filter({ index in
        let source = alternates[index].node.source
        let ep = alternates[index].endpoint
        // Small failure sets retain the paired retry policy. For a backlog,
        // increase capacity only after this alternate host has worked.
        let ready = verified[ep.host, default:0] >= 3
        // A saturated primary must not suppress an independent, healthy
        // host. Spend only three existing recovery slots to verify it.
        if congested.contains(source) && !ready {
          guard successes[source, default:0] >= 3, !primaryHosts.contains(ep.host),
                startedBackups[ep.host, default:0] < 3, retries < 3 else { return false }
        }
        // After admitting a small trial the other workers may have exited.
        // Return a large backlog to the bounded second pool in that case.
        if congested.contains(source) && ready && pending.isEmpty &&
            alternates.count > NodeBench.retryConcurrency && hosts.values.reduce(0,+) < 5 { return false }
        return sockets[ep, default:0] == 0 &&
          hosts[ep.host, default:0] < (largeHosts.contains(ep.host) ? 24 : 18) &&
          retries < (ready ? 18 : NodeBench.retryConcurrency) &&
          retryHosts[ep.host, default:0] < (ready ? 16 : 10)
      }).min(by: {
        let a = alternates[$0], b = alternates[$1]
        let left = max(now, due(a)), right = max(now, due(b))
        if left != right { return left < right }
        // Among runnable retries, let independent paths use the idle slots.
        return (retryHosts[a.endpoint.host] ?? 0) < (retryHosts[b.endpoint.host] ?? 0)
      }) {
        overlapping = true
        job = alternates.remove(at:i)
        startedBackups[job.endpoint.host, default:0] += 1
        job.start = due(job)
        retryAfter[job.node.id] = nil
      } else { return nil }
      let ep = job.endpoint
      hosts[ep.host, default:0] += 1
      sockets[ep, default:0] += 1
      if retry || job.previous != nil || job.alternate {
        retries += 1
        retryHosts[ep.host, default:0] += 1
      }
      if job.alternate && job.start > ProcessInfo.processInfo.systemUptime {
        // Delayed retries must not move the first-pass scheduling clock.
        job.start = max(job.start, coolStart, coolHosts[ep.host] ?? 0)
        coolStart = job.start + 0.020
        coolHosts[ep.host] = job.start + 0.045
      } else if paced {
        // Reserve a start time, not a sleep under the lock. Avoid synchronized
        // TCP/TLS bursts, especially on many ports behind one hostname.
        job.start = max(job.start, ProcessInfo.processInfo.systemUptime, nextStart, hostStart[ep.host] ?? 0)
        nextStart = job.start + 0.020
        hostStart[ep.host] = job.start + 0.045
      }
      return job
    }

    // When the initial dials stall, use a few of the remaining ports to
    // validate the other published host. Hold the original reservation until
    // the trial completes, so failure can go straight back to the original.
    func trial(_ job: Job, on ep: Endpoint) -> Job? {
      lock.lock()
      defer { lock.unlock() }
      let source = job.node.source, primary = job.endpoint
      let path = RetryPath(source:source, primary:primary.host, alternate:ep.host)
      let wins = passes[path, default:0], losses = misses[path, default:0]
      let now = ProcessInfo.processInfo.systemUptime
      let start = max(now, hostStart[ep.host] ?? 0, coolHosts[ep.host] ?? 0)
      guard !retry, job.previous == nil, !job.alternate, primary.port == ep.port,
        !primary.port.isEmpty, primary.host != ep.host, NodeGateways.isPublicDomain(ep.host),
        gatewayTotals[Gateway(source:source, host:primary.host), default:0] >= 8,
        losses < 2 || wins > losses * 2,
        wins >= 2 || trials[path, default:0] < 3,
        retries < NodeBench.retryConcurrency, retryHosts[ep.host, default:0] < 10,
        hosts[ep.host, default:0] < 18, sockets[ep, default:0] == 0,
        start - now <= 0.2 else { return nil }
      trials[path, default:0] += 1
      retries += 1
      retryHosts[ep.host, default:0] += 1
      hosts[ep.host, default:0] += 1
      sockets[ep, default:0] += 1
      hostStart[ep.host] = start + 0.045
      return (job.node, ep, nil, start, true, false)
    }

    // A short pre-response disconnect on both published paths can be transient.
    // Spend only unused time from the alternate's budget, on an idle socket
    // that has healthy siblings. This job releases its slots via finish().
    func recheck(_ job: Job, after result: ProbeResult, deadline: TimeInterval, now: TimeInterval) -> Job? {
      lock.lock()
      defer { lock.unlock() }
      let source = job.node.source
      guard !retry, job.alternate, job.previous?.errors.first?.earlyClose == true,
        result.errors.first?.earlyClose == true, pending.isEmpty,
        let ep = originalEndpoints[job.node.id], ep != job.endpoint,
        healthy(Gateway(source:source, host:ep.host)),
        rechecked[source, default:[]].count < 4, rechecked[source]?.contains(ep) != true,
        retries < NodeBench.retryConcurrency, retryHosts[ep.host,default:0] < 6,
        hosts[ep.host,default:0] < (largeHosts.contains(ep.host) ? 24 : 18),
        sockets[ep,default:0] == 0 else { return nil }
      let start = max(now, nextStart, hostStart[ep.host] ?? 0)
      guard deadline - start >= 1.5 else { return nil }
      rechecked[source, default:[]].insert(ep)
      retries += 1
      retryHosts[ep.host,default:0] += 1
      hosts[ep.host,default:0] += 1
      sockets[ep,default:0] += 1
      nextStart = start + 0.020
      hostStart[ep.host] = start + 0.045
      return (job.node, ep, job.previous, start, false, false)
    }

    private func healthy(_ gateway: Gateway) -> Bool {
      let wins = gatewaySuccesses[gateway] ?? 0
      return wins >= 3 && wins * 2 > (gatewayTotals[gateway] ?? 0)
    }

    func finish(_ job: Job, result: ProbeResult, deferFailure: Bool = false, alternate: Endpoint? = nil) {
      lock.lock()
      defer { lock.unlock() }
      let ep = job.endpoint
      hosts[ep.host, default:0] -= 1
      sockets[ep, default:0] -= 1
      if retry || job.previous != nil || job.alternate {
        retries -= 1
        retryHosts[ep.host, default:0] -= 1
        if job.alternate && result.median > 0 { verified[ep.host, default:0] += 1 }
        if job.alternate, job.previous == nil, let original = originalEndpoints[job.node.id] {
          let path = RetryPath(source:job.node.source, primary:original.host, alternate:ep.host)
          if result.median > 0 { passes[path, default:0] += 1 }
          else { misses[path, default:0] += 1 }
        }
      } else {
        let source = job.node.source
        // Keep unproven backups bounded during a wave of timeouts.
        if result.errors.first == .phase(.connect, timeout:true) {
          connectTimeouts[source, default:0] += 1
          let count = connectTimeouts[source, default:0]
          if count >= 4 && count >= successes[source, default:0] { congested.insert(source) }
        }
        if let alternate {
          eligibleFailures += 1
          var start: TimeInterval = 0
          if result.errors.first?.earlyClose == true {
            start = ProcessInfo.processInfo.systemUptime
            let path = RetryPath(source:source, primary:ep.host, alternate:alternate.host)
            let shared = windows[path, default:DisconnectWindow(first:start)].record(at:start)
            if ep.host != alternate.host { retryAfter[job.node.id] = shared }
          }
          alternates.append((job.node, alternate, result, start, true, false))
        } else if deferFailure {
          let pause = result.errors.first?.earlyClose == true ? 0.8 : 0.25
          deferred.append((job.node, ep, result, ProcessInfo.processInfo.systemUptime + pause, false, false))
        } else if result.median > 0 {
          successes[job.node.source, default:0] += 1
          // A verified peer counts toward the source majority, but says
          // nothing about the original gateway's health.
          if result.gatewayChanged { return }
          gatewaySuccesses[Gateway(source:source, host:ep.host), default:0] += 1
          workingHosts.insert(ep.host)
        }
      }
    }

    // Only read after all workers have joined.
    var remaining: [Job] { deferred }
  }
}

struct NodeBench {
  static let concurrency = 40
  static let retryConcurrency = 12
  let queue: OperationQueue
  let progress: Progress
  let rounds: Int
  var core = Engine.resource("mihomo")
  var url = ProxyNode.testURL

  // Do not commit the entire window to an untested DNS answer. Admit three
  // existing probes, then allow a fresh lookup if the first wave stalls.
  struct Admission {
    var started = 0
    var deadline: TimeInterval = 0
    var completed = 0
    var reachable = false
    var pairedResponses = 0
    var fresh = false
    var warmupDrops = 0
    var nextStart: TimeInterval = 0
    private(set) var pressure = 0

    // Distinguish prolonged setup from a legitimate high-latency response.
    // Observe the true sample without adjusting its displayed duration.
    mutating func observeLoad(_ sample: ProbeResult) {
      if sample.errors.first?.earlyClose == true ||
         (sample.median > 0 && (sample.elapsed.first ?? 0) - sample.median > max(1500, 5 * sample.median)) {
        pressure = min(4, pressure + 1)
      } else if sample.median > 0 {
        pressure = max(0, pressure - 1)
      }
    }

    var spacing: TimeInterval { warmupDrops >= 3 ? 0.12 : pressure >= 2 ? 0.09 : 0.045 }
    var stalled: Bool { fresh && started >= 3 && !reachable && warmupDrops == 0 }

    mutating func record(_ sample: ProbeResult) {
      if sample.usedPublishedPeer && sample.median > 0 {
        // Let the next ports use both candidates. This is not evidence
        // that the original alone is working.
        pairedResponses += 1
        return
      }
      completed += 1
      // Successful proxy dial alone does not validate the path. An early
      // pre-HTTP disconnect can affect many ports behind the same host.
      if sample.errors.first?.earlyClose == true || sample.errors.first == .phase(.warmup, timeout:false) {
        warmupDrops += 1
        if warmupDrops >= 3 && warmupDrops * 2 > completed { fresh = true }
        return
      }
      if sample.median > 0 || sample.errors.first?.duringConnect == false { reachable = true }
    }

    mutating func admit(now: TimeInterval) -> Bool {
      if started == 0 { deadline = now + 1.6 }
      if started >= 3 && !reachable && pairedResponses < 2 {
        guard completed >= 3 || now >= deadline else { return false }
        fresh = true
      }
      started += 1
      return true
    }
  }

  // Do not change a running provider or race two requests for one sample.
  private final class RecoveryPreview {
    private let lock = NSCondition()
    private var gates = [String:Admission]()
    private var session: NodeAPI.Preview?
    private var attempted = false
    private var starting = false
    private let plan: Plan
    private let core: URL
    private let shared: Set<String>
    private let schedule: ProbeSchedule
    private let progress: Progress
    let pairs: [String:[String]]

    init(_ plan: Plan, core: URL, schedule: ProbeSchedule, progress: Progress, pairs: [String:[String]]) {
      self.plan = plan
      self.core = core
      self.progress = progress
      self.schedule = schedule
      self.pairs = pairs
      shared = Set(schedule.groups.compactMap { group in
        guard group.count >= 4, let first = group.first,
          let host = schedule.endpoints[first.id]?.host, NodeGateways.isPublicDomain(host) else { return nil }
        return host
      })
    }

    func stalled(_ host: String) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return gates[host]?.stalled == true
    }

    func record(_ host: String, _ sample: ProbeResult, fresh: Bool) {
      guard shared.contains(host) else { return }
      lock.lock()
      defer { lock.unlock() }
      gates[host, default:Admission()].observeLoad(sample)
      if !fresh || gates[host]?.stalled == true { gates[host, default:Admission()].record(sample) }
      lock.broadcast()
    }

    func retryAPI(_ node: ProxyNode) -> NodeAPI? {
      lock.lock()
      defer { lock.unlock() }
      guard let host = schedule.endpoints[node.id]?.host, gates[host]?.fresh == true else { return nil }
      return session?.api
    }

    func service(_ host: String) -> NodeAPI? {
      guard shared.contains(host) else { return nil }
      lock.lock()
      while !progress.isCancelled &&
              !gates[host, default:Admission()].admit(now:ProcessInfo.processInfo.systemUptime) {
        _ = lock.wait(until:Date(timeIntervalSinceNow:0.1))
      }
      let fresh = gates[host]?.fresh == true
      if fresh && !attempted && !progress.isCancelled {
        attempted = true
        starting = true
        lock.unlock()
        // Resolving a failing host and launching its preview must not block
        // successful probes on other hosts from admitting their waiting jobs.
        let uplink = Engine.primaryInterface()
        let hosts = uplink == nil ? [:] : NodeGateways.previewHosts(schedule, progress:progress)
        let candidate = progress.isCancelled ? nil : try? NodeAPI.Preview(plan, core:core, uplink:uplink, hosts:hosts, pairs:pairs)
        lock.lock()
        session = candidate
        starting = false
        lock.broadcast()
      }
      while fresh && starting && !progress.isCancelled {
        _ = lock.wait(until:Date(timeIntervalSinceNow:0.1))
      }
      // Waiters can wake together. Preserve spacing at the actual release.
      let now = ProcessInfo.processInfo.systemUptime
      let start = max(now, gates[host]?.nextStart ?? 0)
      let spacing = gates[host, default:Admission()].spacing
      gates[host, default:Admission()].nextStart = start + spacing
      let selected = fresh ? session?.api : nil
      lock.unlock()
      if start > now && !progress.isCancelled { Thread.sleep(forTimeInterval:start - now) }
      return selected
    }

    func close() { session?.close() }
  }

  // Use the same worker pool for the initial probes and their fallbacks.
  // The preview is isolated, read-only and created only when a job needs it.
  private final class BackupPreview {
    private let lock = NSLock()
    private let trial: Plan
    private let core: URL
    private var attempted = false
    private var session: NodeAPI.Preview?
    let endpoints: [String:ProbeSchedule.Endpoint]
    let results = Results()
    let firstChoices = Results()
    let rechecks = Results()

    init?(_ nodes: [ProxyNode], plan: Plan, core: URL) {
      guard nodes.count > 4 else { return nil }
      var copy = Plan()
      let groups = Dictionary(grouping:nodes, by: \.source)
      for source in plan.enabledSources {
        guard let group = groups[source.id], let current = plan.subscriptions?[source.id],
          let backup = try? current.swapping(Set(group.map(\.name))) else { continue }
        if source.manual { copy.manual += source.link + "\n" }
        else { copy.feeds += source.link + "\n" }
        if copy.subscriptions == nil { copy.subscriptions = [:] }
        copy.subscriptions?[source.id] = backup
      }
      trial = copy
      self.core = core
      let ids = Set(nodes.map(\.id))
      endpoints = ProbeSchedule(nodes, plan:copy).endpoints.filter { ids.contains($0.key) }
    }

    func service() -> NodeAPI? {
      lock.lock()
      defer { lock.unlock() }
      if !attempted {
        attempted = true
        session = try? NodeAPI.Preview(trial, core:core, uplink:Engine.primaryInterface(), hosts:[:])
      }
      return session?.api
    }

    func close() { session?.close() }
  }

  private func batch(_ targets: [ProxyNode], api: NodeAPI, plan: Plan, retry: Bool = false, recovery: RecoveryPreview? = nil,
    earlyClosures: Set<String> = [], backup: BackupPreview? = nil, overlap: @escaping (ProxyNode, ProbeResult) -> Bool = { _,_ in false },
    publish: @escaping (ProxyNode, ProbeResult) -> Void) {
    guard !targets.isEmpty, !progress.isCancelled else { return }
    let pool = ProbeSchedule.Pool(ProbeSchedule(targets, plan: plan), retry:retry,
                                  allowPairs:recovery != nil && backup != nil)
    for _ in 0..<min(targets.count, retry ? Self.retryConcurrency : Self.concurrency) {
      queue.addOperation {
        while !progress.isCancelled, let job = pool.take() {
          while !progress.isCancelled {
            let wait = job.start - ProcessInfo.processInfo.systemUptime
            if wait <= 0 { break }
            Thread.sleep(forTimeInterval:min(wait, 0.1))
          }
          guard !progress.isCancelled else { return }
          let node = job.node
          if job.paired, let backup {
            let original = recovery?.retryAPI(node) ?? api
            var result = original.probe(node, rounds:1, progress:progress, url:url, timeout:3500, batch:true)
            result.firstFailure = job.previous?.errors.first
            backup.rechecks.add(node, result)
            pool.finish(job, result:result)
            continue
          }
          if job.alternate {
            guard let backup, let alternate = backup.service(), !progress.isCancelled else {
              pool.finish(job, result:ProbeResult())
              continue
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 3.5
            let sample = alternate.probe(node, rounds:1, progress:progress, url:url, timeout:3500,
              retryEarlyClose: job.previous?.errors.first?.earlyClose == true, batch:true)
            backup.results.add(node, sample)
            pool.finish(job, result:sample)
            if !progress.isCancelled, plan.subscriptions?[node.source]?.publishedEndpoints?[node.name] != nil,
              plan.subscriptions?[node.source]?.optimizedServers?[node.name] == nil,
              let check = pool.recheck(job, after:sample, deadline:deadline, now:ProcessInfo.processInfo.systemUptime) {
              var result = ProbeResult()
              defer { pool.finish(check, result:result) }
              while !progress.isCancelled {
                let remaining = check.start - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 { break }
                Thread.sleep(forTimeInterval:min(remaining, 0.1))
              }
              let budget = Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
              guard !progress.isCancelled, budget >= 1400 else { continue }
              let original = recovery?.retryAPI(node) ?? api
              result = original.probe(node, rounds:1, progress:progress, url:url, timeout:min(budget,2500),
                retryEarlyClose:true, batch:true)
              result.firstFailure = job.previous?.errors.first
              result.fallbackError = sample.errors.first
              backup.rechecks.add(node, result)
            }
            continue
          }
          let recovering = retry || job.previous != nil
          let fresh = recovery?.service(job.endpoint.host)
          guard !progress.isCancelled else { return }
          var trialError: ProbeFailure?
          if !recovering, fresh != nil, recovery?.stalled(job.endpoint.host) == true,
            let backup, let ep = backup.endpoints[node.id],
            let sub = plan.subscriptions?[node.source], sub.publishedEndpoints?[node.name] != nil,
            sub.optimizedServers?[node.name] == nil, sub.verifiedEndpoints?.contains(node.name) != true,
            let trial = pool.trial(job, on:ep) {
            var sample = ProbeResult()
            defer { pool.finish(trial, result:sample) }
            let wait = trial.start - ProcessInfo.processInfo.systemUptime
            if wait > 0 { Thread.sleep(forTimeInterval:wait) }
            if !progress.isCancelled, let other = backup.service(), !progress.isCancelled {
              sample = other.probe(node, rounds:1, progress:progress, url:url, timeout:3500, batch:true)
              if sample.median > 0 {
                sample.gatewayChanged = true
                backup.firstChoices.add(node, sample)
                pool.finish(job, result:sample)
                continue
              }
              trialError = sample.errors.first
              if trialError != nil { backup.results.add(node, sample) }
            }
          }
          guard !progress.isCancelled else { return }
          let dropped = job.previous?.errors.first?.earlyClose == true || earlyClosures.contains(node.id)
          var result = (fresh ?? api).probe(node, rounds: rounds, progress: progress, url: url,
            timeout: recovering ? 3500 : 6000, retryEarlyClose: dropped, batch:rounds == 1 && (targets.count > 1 || recovering),
            compare: !recovering && trialError == nil && recovery?.pairs[node.id] != nil && backup?.endpoints[node.id] != nil)
          if result.usedPublishedPeer, let backup {
            if result.median > 0 {
              recovery?.record(job.endpoint.host,result,fresh:fresh != nil)
              result.gatewayChanged = true
              backup.firstChoices.add(node, result)
              pool.finish(job, result:result)
              continue
            }
            guard !progress.isCancelled else { return }
            // The other TCP peer may accept a socket but fail TLS or HTTP.
            // Retain its failure, then verify only the original address.
            trialError = result.errors.first
            backup.results.add(node, result)
            result = (fresh ?? api).probe(node, rounds:1, progress:progress, url:url, timeout:3500, batch:true)
          }
          recovery?.record(job.endpoint.host, result, fresh:fresh != nil)
          result.fallbackError = trialError
          result.firstFailure = job.previous?.errors.first
          let hold = !recovering && result.errors.first?.transient == true && overlap(node,result)
          let alternate = !recovering && !hold && trialError == nil && result.errors.first?.transient == true ? backup?.endpoints[node.id] : nil
          pool.finish(job, result:result, deferFailure:hold, alternate:alternate)
          if !hold && !progress.isCancelled { publish(node, result) }
        }
      }
    }
    queue.waitUntilAllOperationsAreFinished()
    for job in pool.remaining where !progress.isCancelled {
      if let first = job.previous { publish(job.node, first) }
    }
  }

  // A single delay measurement can recover from a transient outage. Keep
  // single-node and three-sample stability measurements strictly unmodified.
  private func primary(_ targets: [ProxyNode], api: NodeAPI, plan: Plan,
    recovery: RecoveryPreview?, backup: BackupPreview?, useBackup: @escaping (ProxyNode, ProbeResult) -> Bool, retesting: (Int) -> Void,
    publish: @escaping (ProxyNode, ProbeResult) -> Void) {
    let misses = Results()
    batch(targets, api: api, plan: plan, recovery:recovery, backup:backup, overlap: { node, sample in
      rounds == 1 && targets.count > 1 && !useBackup(node,sample)
    }) { node, sample in
      if rounds == 1, targets.count > 1, sample.firstFailure == nil, sample.errors.first?.transient == true {
        misses.add(node, sample)
      } else { publish(node, sample) }
    }
    guard !progress.isCancelled, !misses.values.isEmpty else { return }
    // A few isolated failures can check the original and alternate together.
    // During widespread connection failures avoid duplicating the outage.
    let ordinary = misses.values.filter { node, sample in
      if useBackup(node,sample) {
        publish(node, sample)
        return false
      }
      return true
    }
    guard !ordinary.isEmpty else { return }
    let before = Dictionary(uniqueKeysWithValues: ordinary.map { ($0.0.id, $0.1) })
    retesting(before.count)
    guard !progress.isCancelled else { return }
    let dropped = Set(ordinary.compactMap { $0.1.errors.first?.earlyClose == true ? $0.0.id : nil })
    Thread.sleep(forTimeInterval: dropped.isEmpty ? 0.25 : 0.8)
    let totals = Dictionary(grouping: targets, by: \.source)
    for (id, failures) in Dictionary(grouping: ordinary, by: { $0.0.source }) {
      guard !progress.isCancelled else { return }
      let schedule = ProbeSchedule(failures.map { $0.0 }, plan: plan)
      // For a broad outage also sample hosts with only one or two
      // misses as a group. A healthy host never unlocks a different busy
      // gateway. All groups share one queue and a single concurrency cap.
      var groups = schedule.groups.filter { $0.count >= 3 }.map(ProbeSchedule.RetryGroup.init)
      let isolated = schedule.groups.filter { $0.count < 3 }.flatMap { $0 }
      if failures.count * 2 >= (totals[id]?.count ?? 0) {
        groups.append(ProbeSchedule.RetryGroup(isolated))
      } else {
        groups += isolated.map { ProbeSchedule.RetryGroup([$0]) }
      }
      while !progress.isCancelled {
        let wave = groups.flatMap(\.testing)
        if wave.isEmpty { break }
        let recovered = Results()
        batch(wave, api: api, plan: plan, retry: true, recovery:recovery, earlyClosures:dropped) { node, sample in
          var result = sample
          result.firstFailure = before[node.id]?.errors.first
          if result.median > 0 { recovered.add(node, result) }
          publish(node, result)
        }
        guard !progress.isCancelled else { return }
        let success = Set(recovered.values.map { $0.0.id })
        for index in groups.indices {
          for node in groups[index].advance(successes:success) {
            if let first = before[node.id] { publish(node, first) }
          }
        }
      }
    }
  }

  private final class Results {
    private let lock = NSLock()
    private(set) var values = [(ProxyNode, ProbeResult)]()
    func add(_ node: ProxyNode, _ result: ProbeResult) {
      lock.lock()
      defer { lock.unlock() }
      values.append((node, result))
    }
  }

  // The only automatic entry point is a user-initiated test. No timers or
  // requests are added to launch, subscription refresh or normal forwarding.
  func run(_ targets: [ProxyNode], plan: Plan, live: URL?,
    reviewing: (Set<String>) -> Void = { _ in },
    retesting: (Int) -> Void = { _ in },
    retrying: (Int) -> Void = { _ in },
    publish: @escaping (ProxyNode, ProbeResult) -> Void) throws -> [String: Subscription] {
    let pending = Results()
    var updates = try initial(targets, plan: plan, live: live, retesting: retesting, retrying: retrying) { node, sample in
      // Multi-node tests stop after recovery. A full three-sample DNS
      // comparison is available explicitly and remains on single-node tests.
      if targets.count == 1, url == ProxyNode.testURL, !sample.errors.contains(.service),
        sample.samples.isEmpty || (sample.originalFailures == 0 && sample.firstFailure == nil) {
        pending.add(node, sample)
      }
      publish(node, sample)
    }
    guard !progress.isCancelled, !pending.values.isEmpty else { return updates }
    var priorities = [(node: ProxyNode, sample: ProbeResult, rank: Int)]()
    let bySource = Dictionary(grouping: pending.values, by: { $0.0.source })
    for (id, batch) in bySource {
      guard let sub = updates[id] ?? plan.subscriptions?[id] else { continue }
      let samples = Dictionary(batch.map { ($0.0.name, $0) }, uniquingKeysWith: { first, _ in first })
      for entry in sub.entries {
        guard let name = entry["name"] as? String, let (node, sample) = samples[name],
          let key = NodeGateways.identity(entry) else { continue }
        let rank = NodeGateways.priority(sample, current: sub.optimizedServers?[name],
                                         previous: sub.gatewayMap?.reviews?[key])
        if rank > 0 { priorities.append((node, sample, rank)) }
      }
    }
    let chosen = priorities.sorted {
      if $0.rank != $1.rank { return $0.rank > $1.rank }
      if $0.sample.median != $1.sample.median { return $0.sample.median > $1.sample.median }
      return $0.node.id < $1.node.id
    }.prefix(NodeGateways.budget)
    for source in plan.enabledSources {
      let jobs = chosen.filter { $0.node.source == source.id }
      guard !progress.isCancelled, !jobs.isEmpty,
        let sub = updates[source.id] ?? plan.subscriptions?[source.id] else { continue }
      let baseline = Dictionary(uniqueKeysWithValues: jobs.map { ($0.node.name, $0.sample) })
      reviewing(Set(jobs.map { $0.node.id }))
      // Discovery and evaluation are optional. Preserve completed primary results
      // if DNS or the isolated comparison process is unavailable.
      guard let maps = try? NodeGateways.discover(source, subscription: sub,
        names: Set(baseline.keys), progress: progress, failedFallbacks: Set(baseline.filter { $0.value.fallbackFailed }.keys)),
        let comparison = try? NodeGateways.optimize(source, subscription: sub, candidates: maps,
          core: core, queue: queue, progress: progress, automatic: baseline),
        !progress.isCancelled else { continue }
      var replacement = sub
      replacement.gatewayMap = comparison.map
      for name in comparison.winners.keys { replacement.failedGateways?.remove(name) }
      replacement.optimizedServers = comparison.map.applicable(to: replacement)
      for name in replacement.failedGateways ?? [] { replacement.optimizedServers?[name] = nil }
      if !comparison.winners.isEmpty, let live {
        try NodeAPI(dir: live).replace(source, old: sub, with: replacement)
      }
      updates[source.id] = replacement
      for job in jobs {
        guard var score = comparison.winners[job.node.name] else { continue }
        score.firstFailure = job.sample.firstFailure
        score.gatewayChanged = true
        if job.sample.samples.isEmpty { score.originalFailures = job.sample.attempts }
        publish(job.node, score)
      }
    }
    return updates
  }

  private func initial(_ targets: [ProxyNode], plan: Plan, live: URL?,
    retesting: (Int) -> Void,
    retrying: (Int) -> Void = { _ in },
    publish: @escaping (ProxyNode, ProbeResult) -> Void) throws -> [String: Subscription] {
    if progress.isCancelled { return [:] }
    let pairs = live == nil && rounds == 1 && url == ProxyNode.testURL ? Subscription.probePairs(targets,plan:plan) : [:]
    func measure(_ api: NodeAPI) throws -> [String: Subscription] {
      try measureAndRecover(targets, api: api, plan: plan, live: live, pairs: pairs, retesting: retesting,
                            retrying: retrying, publish: publish)
    }
    if let live { return try measure(NodeAPI(dir: live)) }
    return try NodeAPI.preview(plan, core: core, uplink: Engine.primaryInterface(), pairs:pairs) { api, _ in try measure(api) }
  }

  private func measureAndRecover(_ targets: [ProxyNode], api: NodeAPI, plan: Plan, live: URL?,
    pairs: [String:[String]],
    retesting: (Int) -> Void, retrying: (Int) -> Void,
    publish: @escaping (ProxyNode, ProbeResult) -> Void) throws -> [String: Subscription] {
    let retry = Results()
    let quick = plan.subscriptions?.mapValues { $0.quickRetryNames } ?? [:]
    func hasBackup(_ node: ProxyNode) -> Bool {
      quick[node.source]?.contains(node.name) == true ||
        plan.subscriptions?[node.source]?.optimizedServers?[node.name] != nil
    }
    let recovery = live == nil && rounds == 1 && targets.count >= 4 ?
      RecoveryPreview(plan, core:core, schedule:ProbeSchedule(targets, plan:plan), progress:progress, pairs:pairs) : nil
    defer { recovery?.close() }
    let backup = rounds == 1 ? BackupPreview(targets.filter(hasBackup), plan:plan, core:core) : nil
    // A decision must stay the same when the queue drains after expiry.
    let batchStarted = ProcessInfo.processInfo.systemUptime
    func useBackup(_ node: ProxyNode, _ result: ProbeResult) -> Bool {
      if rounds == 1, targets.count > 1, let failure = result.errors.first,
         plan.subscriptions?[node.source]?.retryCurrent(node.name, after:failure, at:batchStarted) == true { return false }
      return hasBackup(node)
    }
    primary(targets, api: api, plan: plan, recovery:recovery, backup:backup, useBackup:useBackup, retesting: retesting) { node, result in
      if result.samples.isEmpty, result.firstFailure == nil, result.errors.first?.transient == true, useBackup(node,result) {
        retry.add(node, result)
      } else { publish(node, result) }
    }
    backup?.close()
    let firstChoices = backup?.firstChoices.values ?? []
    guard !progress.isCancelled, !retry.values.isEmpty || !firstChoices.isEmpty else { return [:] }
    let completed = Dictionary(uniqueKeysWithValues:(backup?.results.values ?? []).map { ($0.0.id, $0.1) })
    let rechecked = Set((backup?.rechecks.values ?? []).map { $0.0.id })
    let bulk = rounds == 1 && targets.count > 1
    // Do not redial a whole set of stale addresses in a small subscription.
    let paired = bulk && (retry.values.count <= 2 ||
      (retry.values.count <= 4 && retry.values.count * 2 < targets.count))
    // Install validated first choices and recovered nodes together, using
    // the original provider ID, node ID and TLS options.
    var updates = [String: Subscription]()
    for source in plan.enabledSources {
      let failed = retry.values.filter { $0.0.source == source.id }
      var recovered = firstChoices.filter { $0.0.source == source.id }
      guard !progress.isCancelled, !failed.isEmpty || !recovered.isEmpty,
        let original = plan.subscriptions?[source.id] else { continue }
      if !failed.isEmpty { retrying(failed.count) }
      let originalChecks = Results(), alternateChecks = Results()
      let pending = failed.filter { completed[$0.0.id] == nil }
      if !pending.isEmpty {
        var trial = Plan()
        if source.manual { trial.manual = source.link } else { trial.feeds = source.link }
        trial.subscriptions = [source.id: try original.swapping(Set(failed.map { $0.0.name }))]
        try NodeAPI.preview(trial, core: core, uplink: Engine.primaryInterface()) { alternate, _ in
          // At most four pairs. Use the existing primary core and the same queue,
          // so the fallback cannot race a provider reload or outlive the preview.
          if paired {
            for (node, first) in pending where !rechecked.contains(node.id) && first.firstFailure == nil && first.errors.first?.transient == true {
              queue.addOperation {
                guard !progress.isCancelled else { return }
                let originalAPI = recovery?.retryAPI(node) ?? api
                var result = originalAPI.probe(node, rounds: 1, progress: progress, url: url, timeout:3500, retryEarlyClose:first.errors.first?.earlyClose == true, batch:true)
                result.firstFailure = first.errors.first
                originalChecks.add(node, result)
              }
            }
          }
          let dropped = Set(pending.compactMap { $0.1.errors.first?.earlyClose == true ? $0.0.id : nil })
          batch(pending.map { $0.0 }, api: alternate, plan: trial, retry:bulk,
                earlyClosures: bulk ? dropped : []) { node, result in
            alternateChecks.add(node, result)
          }
          queue.waitUntilAllOperationsAreFinished()
        }
      }
      guard !progress.isCancelled else { return updates }
      let originals = Dictionary(uniqueKeysWithValues: (originalChecks.values + (backup?.rechecks.values ?? [])).map { ($0.0.id, $0.1) })
      let backups = Dictionary(uniqueKeysWithValues: alternateChecks.values.map { ($0.0.id, $0.1) })
      for (node, first) in failed {
        var primary = originals[node.id] ?? first
        let checked = completed[node.id] ?? backups[node.id]
        if primary.median > 0 {
          publish(node, primary)
        } else if var backup = checked, backup.median > 0 {
          backup.firstFailure = primary.firstFailure
          backup.originalFailures = primary.attempts + (primary.firstFailure == nil ? 0 : 1)
          recovered.append((node, backup))
        } else {
          primary.fallbackFailed = checked?.errors.contains(.service) == false
          primary.fallbackError = checked?.errors.first
          publish(node, primary)
        }
      }
      guard !progress.isCancelled, !recovered.isEmpty else { continue }
      var replacement = try original.swapping(Set(recovered.map { $0.0.name }))
      let failedDials = Set(failed.compactMap { node, first -> String? in
        guard first.errors.first?.duringConnect == true,
              originals[node.id]?.errors.first?.duringConnect != false else { return nil }
        return node.name
      })
      for (node, _) in recovered where failedDials.contains(node.name) &&
          replacement.verifiedEndpoints?.contains(node.name) == true {
        replacement.retiredUntil[node.name] = ProcessInfo.processInfo.systemUptime + 120
      }
      if let live { try NodeAPI(dir: live).replace(source, old: original, with: replacement) }
      updates[source.id] = replacement
      for (node, result) in recovered { publish(node, result) }
    }
    return updates
  }
}
