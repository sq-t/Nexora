import CryptoKit
import Foundation

enum GatewayInput {
  case discover, formats, dns, file(URL), share(String), recheck, restore

  func candidates(for source: NodeSource, subscription: Subscription, core: URL,
                  progress: Progress) throws -> [NodeGateways] {
    var documents = [Subscription]()
    switch self {
    case .discover:
      return try NodeGateways.discover(source, subscription: subscription, progress: progress)
    case .recheck:
      guard var previous = NodeGateways.load(source) else { throw Problem(L("没有可复测的地址缓存。")) }
      // An expired entry can only become a candidate on explicit request.
      previous.expires = nil
      return [previous]
    case .dns:
      let maps = try NodeGateways.compareAddresses(source, subscription: subscription, core:core, progress:progress)
      guard !maps.isEmpty else { throw Problem(L("未找到可验证的多地址域名，已保留当前配置。")) }
      return maps
    case .formats:
      guard !source.manual else { throw Problem(L("手动节点请提供备用分享链接或配置文件。")) }
      for format in [FeedFormat.meta, .rocket] where format != subscription.clientFormat.map(FeedFormat.fromStored) {
        if progress.isCancelled { throw CancellationError() }
        if let doc = try? FeedRequest().load(source.link, agent: format.agent).normalized(core: core),
          doc.issue == nil { documents.append(doc) }
      }
      guard !documents.isEmpty else { throw Problem(L("未取得其他格式的节点，可导入服务商配置文件。")) }
    case .file(let url):
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
      guard values?.isRegularFile == true, values?.isSymbolicLink != true,
        let size = values?.fileSize, size > 0, size <= 8 << 20,
        let bytes = try? Data(contentsOf: url) else { throw Problem(L("请选择可读取的节点文件，最大 8 MB。")) }
      documents = [try Subscription(bytes, info: nil).normalized(core: core)]
    case .share(let link):
      guard source.manual else { throw Problem(L("请在手动节点中操作。")) }
      documents = [try Subscription.retrieve(NodeSource(link: link, manual: true, index: 0), core: core)]
    case .restore: return []
    }
    return documents.compactMap { try? NodeGateways.match(source, subscription: subscription, candidate: $0) }
  }
}

// The encrypted sidecar is scoped to a source. Only an address can be replaced.
// v1 files mixed imported process endpoints with discovery results. Never
// activate those overrides, even if a legacy entry matches a subscription.
struct NodeGateways: Codable {
  let source: String
  let hosts: [String: String]
  var expires: [String: Date]? = nil

  // A review is triggered only by a user measurement. Keep state keyed by the
  // authenticated node identity, never just the display name or the hostname.
  struct Review: Codable {
    let at: Date
    let median: Int
    let failed: Bool
  }
  var reviews: [String: Review]? = nil
  static let budget = 4

  static func priority(_ sample: ProbeResult, current: String?, previous: Review?,
                       now: Date = Date()) -> Int {
    guard sample.attempts > 0, !sample.errors.contains(.service), sample.originalFailures == 0 else { return 0 }
    let age = previous.map { now.timeIntervalSince($0.at) } ?? .infinity
    if sample.samples.isEmpty {
      return previous?.failed == true && age < 900 ? 0 : 4
    }
    guard age >= 6 * 3600 else { return 0 }
    if !sample.errors.isEmpty { return 3 }
    if let previous, previous.median > 0,
      sample.median >= previous.median + max(60, previous.median / 2) { return 3 }
    if let current, isIP(current), age >= 86400 { return 2 }
    return sample.median >= 350 ? 1 : 0
  }

  // Authoritative sources are the node itself and already matched alternatives.
  // DNS answers only supply addresses, never usernames, ports or TLS policy.
  static func discover(_ source: NodeSource, subscription: Subscription, names: Set<String>? = nil,
                       progress: Progress, failedFallbacks: Set<String> = [],
                       lookup: (String) -> [String] = Engine.lookupEndpoint) throws -> [Self] {
    var answers = [String: [String]]()
    var maps = Array(repeating: [String: String](), count: 2)
    for row in subscription.entries {
      if progress.isCancelled { throw CancellationError() }
      guard let name = row["name"] as? String, names?.contains(name) ?? true,
        let key = identity(row), let original = row["server"] as? String, valid(original) else { continue }
      let current = subscription.optimizedServers?[name] ?? original
      var choices = [String]()
      func offer(_ value: String) {
        guard value != current, value != original, valid(value), !choices.contains(value) else { return }
        choices.append(value)
      }
      let alternate = subscription.alternateServers?[name]
      // A stale pinned IP needs a fresh resolution even when the source also
      // publishes a second hostname. Reserve one slot for this DNS result.
      let failed = failedFallbacks.contains(name)
      if (current == original && !failed) || (current != original && failed), let alternate { offer(alternate) }
      for host in [current, original, alternate].compactMap({ $0 }) where valid(host) && !isIP(host) {
        if progress.isCancelled { throw CancellationError() }
        if answers[host] == nil {
          var seen = Set<String>()
          answers[host] = lookup(host).filter { isIP($0) && valid($0) && seen.insert($0).inserted }
        }
        for address in answers[host] ?? [] { offer(address) }
      }
      if !failed, let alternate { offer(alternate) }
      // When an override is active, the original is compared separately.
      for (index, host) in choices.prefix(current == original || failed ? 2 : 1).enumerated() {
        maps[index][key] = host
      }
    }
    return maps.filter { !$0.isEmpty }.map { Self(source: source.id, hosts: $0) }
  }

  static func identity(_ node: Object) -> String? {
    guard let kind = node["type"] as? String, let name = node["name"] as? String, !name.isEmpty,
      let value = node["port"], let port = UInt16(String(describing: value)), port > 0,
      node["network"] == nil || node["network"] as? String == "tcp",
      ["reality-opts","ss-opts","shadow-tls-opts","restls-opts","jls-opts","ports"].allSatisfy({ node[$0] == nil }),
      node["disable-sni"] as? Bool != true, node["insecure"] == nil,
      node["skip-cert-verify"] == nil || node["skip-cert-verify"] is Bool else { return nil }
    let sni: String?
    let secret: String?
    switch kind {
    case "trojan", "anytls", "hysteria2":
      sni = node["sni"] as? String
      secret = node["password"] as? String
    case "vless", "vmess":
      guard node["tls"] as? Bool == true else { return nil }
      sni = node["servername"] as? String
      secret = node["uuid"] as? String
    default: return nil
    }
    guard let sni, !sni.isEmpty, let secret, !secret.isEmpty else { return nil }
    let pin = node["fingerprint"] as? String ?? ""
    guard node["fingerprint"] == nil || pin.range(of: #"^[a-fA-F0-9]{64}$"#, options: .regularExpression) != nil else { return nil }
    var parts = [name, String(port), sni, secret]
    if kind != "trojan" || !pin.isEmpty {
      parts += [kind, pin.lowercased(), node["flow"] as? String ?? ""]
    }
    guard let bytes = try? JSONEncoder().encode(parts) else { return nil }
    return Data(SHA256.hash(data: bytes)).base64EncodedString()
  }

  private static func isIP(_ host: String) -> Bool {
    var addr = in_addr()
    return inet_pton(AF_INET, host, &addr) == 1
  }

  static func valid(_ host: String) -> Bool {
    if isIP(host) {
      let octets = host.split(separator: ".").compactMap { Int($0) }
      let a = octets[0], b = octets[1]
      if (a == 192 && b == 0 && [0, 2].contains(octets[2])) ||
        (a == 198 && b == 51 && octets[2] == 100) ||
        (a == 203 && b == 0 && octets[2] == 113) { return false }
      return a > 0 && a < 224 && a != 10 && a != 127 && !(a == 169 && b == 254) &&
        !(a == 172 && (16...31).contains(b)) && !(a == 192 && b == 168) &&
        !(a == 100 && (64...127).contains(b)) && !(a == 198 && (18...19).contains(b))
    }
    return host.utf8.count <= 253 &&
      host.range(of: #"^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$"#,
                 options: .regularExpression) != nil &&
      !host.lowercased().hasSuffix(".local") && !host.lowercased().hasSuffix(".localhost")
  }

  static func isPublicDomain(_ host: String) -> Bool { valid(host) && !isIP(host) }

  // A negative response in the preview's DNS cache can sink every port on
  // one gateway. Resolve the busiest shared names once before preview. Keep
  // the name (including its SNI semantics), and never write the IPs to disk.
  static func previewHosts(_ schedule: ProbeSchedule, progress: Progress,
    lookup: @escaping (String) -> [String] = Engine.lookupEndpoint) -> [String:[String]] {
    let names = schedule.groups.sorted { $0.count > $1.count }.compactMap { group -> String? in
      guard group.count >= 4, let node = group.first,
        let host = schedule.endpoints[node.id]?.host, isPublicDomain(host) else { return nil }
      return host
    }
    final class Answers {
      let lock = NSLock()
      var values = [String:[String]]()
    }
    let answers = Answers(), tasks = DispatchGroup()
    for host in names.prefix(8) where !progress.isCancelled {
      DispatchQueue.global(qos:.userInitiated).async(group:tasks) {
        guard !progress.isCancelled else { return }
        let ips = lookup(host).filter { isIP($0) && valid($0) }
        guard !ips.isEmpty else { return }
        answers.lock.lock()
        answers.values[host] = Array(Set(ips)).sorted()
        answers.lock.unlock()
      }
    }
    // A slow or unavailable system resolver must not block the core's DNS.
    _ = tasks.wait(timeout:.now() + .milliseconds(450))
    answers.lock.lock()
    defer { answers.lock.unlock() }
    return answers.values
  }

  // Only for the explicit multi-address comparison. System DNS may supply
  // synthetic addresses, and a load balancer can return a single IP per reply.
  static func compareAddresses(_ source: NodeSource, subscription: Subscription,
                               core: URL, progress: Progress) throws -> [Self] {
    var names = [String]()
    for row in subscription.entries {
      guard identity(row) != nil, let host = row["server"] as? String,
        isPublicDomain(host), !names.contains(host) else { continue }
      names.append(host)
      if names.count == 8 { break }
    }
    var staged = Plan()
    if source.manual { staged.manual = source.link } else { staged.feeds = source.link }
    staged.subscriptions = [source.id:subscription]
    var cache = [String:[String]]()
    for host in names {
      if progress.isCancelled { throw CancellationError() }
      cache[host] = publicAnswers(Engine.lookupEndpoint(host))
    }
    // Separate short-lived previews get independent caches. Neither result
    // affects routing or the active provider until the existing 3-sample test.
    for _ in 0..<2 {
      if progress.isCancelled { throw CancellationError() }
      let pending = names.filter { (cache[$0]?.count ?? 0) < 2 }
      if pending.isEmpty { break }
      let queue = OperationQueue()
      queue.maxConcurrentOperationCount = 4
      let replies = AddressReplies()
      try? NodeAPI.preview(staged, core:core, uplink:Engine.primaryInterface()) { api, _ in
        for host in pending {
          queue.addOperation {
            guard !progress.isCancelled,
              let response = try? api.request("/dns/query?type=A&name=" + host) else { return }
            replies.add(host, answers: Self.addresses(response, host: host))
          }
        }
        queue.waitUntilAllOperationsAreFinished()
      }
      for host in pending {
        cache[host] = publicAnswers((cache[host] ?? []) + (replies.values[host] ?? []))
      }
    }
    return try resolved(source, subscription:subscription, progress:progress) { cache[$0] ?? Engine.lookupEndpoint($0) }
  }

  private final class AddressReplies: @unchecked Sendable {
    let lock = NSLock()
    private(set) var values = [String:[String]]()
    func add(_ host:String, answers:[String]) {
      lock.lock()
      defer { lock.unlock() }
      values[host] = answers
    }
  }

  private static func publicAnswers(_ values:[String]) -> [String] {
    var seen = Set<String>()
    return values.filter { isIP($0) && valid($0) && seen.insert($0).inserted }
  }

  static func addresses(_ response:Object, host:String) -> [String] {
    guard response["Status"] as? Int == 0, let rows = response["Answer"] as? [Object] else { return [] }
    func normalized(_ name:String) -> String { name.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:".")) }
    var owner = normalized(host)
    for _ in 0..<8 {
      guard let alias = rows.first(where: {
        $0["type"] as? Int == 5 && normalized($0["name"] as? String ?? "") == owner
      })?["data"] as? String else { break }
      owner = normalized(alias)
    }
    return publicAnswers(rows.compactMap { row in
      guard row["type"] as? Int == 1, normalized(row["name"] as? String ?? "") == owner else { return nil }
      return (row["data"] as? String)?.trimmed
    })
  }

  // Only addresses returned for this node's own hostname qualify. Keep this
  // opt-in, resolve shared domains once and cap the cost for large subscriptions.
  static func resolved(_ source: NodeSource, subscription: Subscription, progress: Progress,
                       lookup: (String) -> [String] = Engine.lookupEndpoint) throws -> [Self] {
    var cache = [String: [String]]()
    var maps = Array(repeating: [String: String](), count: 2)
    for row in subscription.entries {
      if progress.isCancelled { throw CancellationError() }
      guard let key = identity(row), let host = row["server"] as? String,
        valid(host), !isIP(host) else { continue }
      if cache[host] == nil {
        cache[host] = publicAnswers(lookup(host))
      }
      guard let addresses = cache[host], addresses.count > 1 else { continue }
      for (index, ip) in addresses.prefix(maps.count).enumerated() { maps[index][key] = ip }
    }
    return maps.filter { !$0.isEmpty }.map { Self(source: source.id, hosts: $0) }
  }

  static func match(_ source: NodeSource, subscription: Subscription, candidate: Subscription) throws -> Self {
    let original = subscription.entries
    var candidates = candidate.entries
    // A single explicit manual share can have a different display label.
    if source.manual, original.count == 1, candidates.count == 1 {
      candidates[0]["name"] = original[0]["name"]
    }
    let current = Set(original.compactMap(identity))
    var hosts = [String: String]()
    for node in candidates {
      guard let key = identity(node), current.contains(key), let host = node["server"] as? String,
        valid(host) else { continue }
      hosts[key] = host
    }
    let map = Self(source: source.id, hosts: hosts)
    guard !map.applicable(to: subscription).isEmpty else {
      throw Problem(L("未找到身份一致的备用地址。"))
    }
    return map
  }

  func applicable(to sub: Subscription, now: Date = Date()) -> [String: String] {
    var result = [String: String]()
    for node in sub.entries {
      guard let key = Self.identity(node), let host = hosts[key], Self.valid(host),
        let name = node["name"] as? String, let original = node["server"] as? String,
        original != host, expires?[key].map({ $0 > now }) ?? true else { continue }
      result[name] = host
    }
    return result
  }

  static func improves(_ candidate: ProbeResult, over baseline: ProbeResult) -> Bool {
    guard candidate.attempts == 3, baseline.attempts == 3, candidate.samples.count >= 2,
      !baseline.errors.contains(.service), !candidate.errors.contains(.service) else { return false }
    if candidate.samples.count != baseline.samples.count { return candidate.samples.count > baseline.samples.count }
    return baseline.median - candidate.median >= max(10, baseline.median / 10)
  }

  private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var samples = [String: ProbeResult]()
    func record(_ name: String, _ sample: ProbeResult) -> Int {
      lock.lock()
      defer { lock.unlock() }
      samples[name] = sample
      return samples.count
    }
  }

  // Compare on the same isolated core. No credentials, rules or DNS settings
  // from the candidate document are ever passed into the core.
  static func optimize(_ target: NodeSource, subscription: Subscription, candidates: [Self],
                       core: URL, queue: OperationQueue, progress: Progress, recheck: Bool = false,
                       automatic: [String: ProbeResult]? = nil, includeOriginal: Bool = false,
                       report: @escaping (Int, Int) -> Void = { _, _ in }) throws -> (map: Self, winners: [String: ProbeResult]) {
    let maps = candidates.filter { $0.source == target.id }.map { $0.applicable(to: subscription) }
    var tests = [Object]()
    var seed = [String: ProbeResult]()
    var groups = [(key: String, name: String, original: String, tests: [(id: String, host: String)])]()
    var hosts = [String: String](), expires = [String: Date]()
    let previous = subscription.gatewayMap
    var reviews = [String: Review]()
    var winners = [String: ProbeResult]()
    for row in subscription.entries {
      guard let key = identity(row), let name = row["name"] as? String,
        let original = row["server"] as? String else { continue }
      let current = subscription.optimizedServers?[name] ?? original
      if current != original {
        hosts[key] = current
        expires[key] = previous?.expires?[key]
      }
      reviews[key] = previous?.reviews?[key]
      if let automatic, automatic[name] == nil { continue }
      let baseline = recheck ? original : current
      var options = [baseline]
      for map in maps {
        if let host = map[name], !options.contains(host) { options.append(host) }
      }
      let triedOriginal = automatic?[name]?.fallbackFailed == true && current != original
      if !triedOriginal, (automatic != nil || includeOriginal), current != original, !options.contains(original) {
        options.append(original)
      }
      guard options.count > 1 else {
        if let sample = automatic?[name] {
          reviews[key] = Review(at: Date(), median: sample.median, failed: sample.samples.isEmpty)
        }
        continue
      }
      if !triedOriginal, !options.contains(original) { options.append(original) }
      var ids = [(String, String)]()
      for host in options {
        let id = "T" + String(tests.count)
        var test = row
        test["name"] = id
        test["server"] = host
        if host != original { test["skip-cert-verify"] = false }
        tests.append(test)
        ids.append((id, host))
      }
      seed[ids[0].0] = automatic?[name]
      groups.append((key, name, original, ids))
    }
    guard !progress.isCancelled else { throw CancellationError() }
    guard !tests.isEmpty else {
      if automatic != nil {
        return (Self(source: target.id, hosts: hosts, expires: expires, reviews: reviews), [:])
      }
      throw Problem(L("没有新的匹配的地址，已保留当前配置。可尝试导入同账号的节点文件。"))
    }
    var plan = Plan()
    if target.manual { plan.manual = target.link } else { plan.feeds = target.link }
    let data = try JSONSerialization.data(withJSONObject: ["proxies": tests])
    plan.subscriptions = [target.id: Subscription(data, info: nil)]
    let results = Results()
    let initial = seed
    if automatic == nil { progress.totalUnitCount = Int64(tests.count) }
    try NodeAPI.preview(plan, core: core, uplink: Engine.primaryInterface()) { api, nodes in
      guard nodes.count == tests.count else { throw Problem(L("部分候选地址无法加载，已保留原配置。")) }
      for node in nodes {
        if progress.isCancelled { break }
        queue.addOperation {
          guard !progress.isCancelled else { return }
          var result = initial[node.name] ?? ProbeResult()
          let extra = api.probe(node, rounds: max(0, 3 - result.attempts), progress: progress)
          result.samples += extra.samples
          result.elapsed += extra.elapsed
          result.errors += extra.errors
          let done = results.record(node.name, result)
          report(done, nodes.count)
        }
      }
      queue.waitUntilAllOperationsAreFinished()
    }
    guard !progress.isCancelled else { throw CancellationError() }
    var changes = 0
    for group in groups {
      var best = group.tests[0]
      guard var score = results.samples[best.id] else { continue }
      let baseline = score
      for option in group.tests.dropFirst() {
        guard let result = results.samples[option.id], improves(result, over: baseline),
          best.id == group.tests[0].id || result.samples.count > score.samples.count ||
          (result.samples.count == score.samples.count && result.median < score.median) else { continue }
        best = option
        score = result
      }
      if !score.errors.contains(.service) {
        reviews[group.key] = Review(at: Date(), median: score.median, failed: score.samples.isEmpty)
      }
      if best.id == group.tests[0].id {
        if score.samples.count == 3, isIP(best.host), hosts[group.key] == best.host {
          expires[group.key] = Date().addingTimeInterval(7 * 86400)
        }
        if recheck, hosts[group.key] != nil, score.samples.count >= 2,
          group.tests.dropFirst().allSatisfy({ results.samples[$0.id]?.samples.isEmpty == true &&
            results.samples[$0.id]?.errors.contains(.service) == false }) {
          hosts[group.key] = nil
          expires[group.key] = nil
          changes += 1
        }
        continue
      }
      changes += 1
      winners[group.name] = score
      hosts[group.key] = best.host == group.original ? nil : best.host
      expires[group.key] = isIP(best.host) ? Date().addingTimeInterval(7 * 86400) : nil
    }
    guard changes > 0 || automatic != nil else { throw Problem(L("未测到更稳定或明显更快的入口，已保留当前配置。")) }
    return (Self(source: target.id, hosts: hosts, expires: expires, reviews: reviews), winners)
  }

  static func file(_ source: NodeSource) -> URL {
    Vault.folder.appendingPathComponent("gateways-v2-" + source.id + ".enc")
  }

  static func remove(_ source: NodeSource) throws {
    let url = file(source)
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }

  static func load(_ source: NodeSource) -> Self? {
    guard let data = try? Data(contentsOf: file(source)),
      let key = try? Vault.key(create: false), let map = try? open(data, key: key, source: source.id)
    else { return nil }
    return map
  }

  func sealed(key: SymmetricKey) throws -> Data {
    let box = try AES.GCM.seal(JSONEncoder().encode(self), using: key,
                               authenticating: Data(("gateways-v2/" + source).utf8))
    guard let data = box.combined else { throw Problem(L("无法加密地址缓存。")) }
    return data
  }

  static func open(_ data: Data, key: SymmetricKey, source: String) throws -> Self {
    let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key,
                                 authenticating: Data(("gateways-v2/" + source).utf8))
    let map = try JSONDecoder().decode(Self.self, from: bytes)
    guard map.source == source else { throw Problem(L("地址缓存与订阅不匹配。")) }
    return map
  }

  func save(for target: NodeSource) throws {
    guard source == target.id else { throw Problem(L("地址缓存与订阅不匹配。")) }
    try sealed(key: Vault.key(create: false)).write(to: Self.file(target), options: .atomic)
  }
}

extension Subscription {
  // Keep the normalized provider document unchanged for refresh and rollback.
  func providerContent() throws -> Data {
    guard let optimizedServers, !optimizedServers.isEmpty else { return content }
    guard var doc = try JSONSerialization.jsonObject(with: content) as? Object,
      var rows = doc["proxies"] as? [Object] else { throw Problem(L("节点缓存无效。")) }
    for index in rows.indices {
      guard let name = rows[index]["name"] as? String, let host = optimizedServers[name] else { continue }
      rows[index]["server"] = host
      rows[index]["skip-cert-verify"] = false
    }
    doc["proxies"] = rows
    return try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
  }

  mutating func restoreGateways(_ source: NodeSource) {
    gatewayMap = NodeGateways.load(source)
    optimizedServers = gatewayMap?.applicable(to: self)
    for name in failedGateways ?? [] { optimizedServers?[name] = nil }
  }
}
