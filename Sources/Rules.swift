import Foundation

enum RuleKind: String, CaseIterable, Codable {
  case suffix = "DOMAIN-SUFFIX", exact = "DOMAIN", keyword = "DOMAIN-KEYWORD", network = "IP-CIDR"
  var title: String {
    switch self {
    case .suffix: return L("域名后缀")
    case .exact: return L("完整域名")
    case .keyword: return L("域名关键词")
    case .network: return "IP / CIDR"
    }
  }
}
enum RuleAction: String, Codable, CaseIterable {
  case proxy = "Nodes", direct = "DIRECT", reject = "REJECT"
  var title: String {
    switch self {
    case .proxy: return L("代理")
    case .direct: return L("直连")
    case .reject: return L("拒绝")
    }
  }
}
struct RoutingRule: Codable, Identifiable, Equatable {
  var id = UUID()
  var kind: RuleKind = .suffix
  var value = ""
  var action: RuleAction = .proxy

  func target() throws -> Target {
    let input = value.trimmed
    if kind == .keyword {
      guard !input.isEmpty, input.utf8.count <= 128,
        input.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0) })
      else { throw Problem(L("关键词限英文字母、数字、点、横线或下划线。")) }
      return Target(keyword: input.lowercased(), to: action.rawValue)
    }
    var item = try Target(input, to: action.rawValue)
    guard (item.bytes != nil) == (kind == .network), !(kind == .exact && input.hasPrefix("*.")) else {
      throw Problem(L("规则类型与目标不匹配。"))
    }
    if kind == .exact { item.kind = .exact; item.width += 1000 }
    return item
  }
}

extension Plan {
  var editableRules: [RoutingRule] {
    if let routes { return routes }
    return [(proxy, RuleAction.proxy), (direct, RuleAction.direct)].flatMap { fields, action in
      fields.entries.map { value in
        let isNetwork = ipBytes(value.components(separatedBy: "/")[0]) != nil
        return RoutingRule(kind: isNetwork ? .network : .suffix, value: value, action: action)
      }
    }
  }
  mutating func installRules(_ list: [RoutingRule]) {
    routes = list
    proxy = ""
    direct = ""
  }
}

struct RuleImport {
  var rules = [RoutingRule]()
  var skipped = 0
  init(_ data: Data, plan: Plan) throws {
    guard data.count <= 4 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else {
      throw Problem(L("请选择不超过 4 MB 的 UTF-8 规则文件。"))
    }
    let lines = text.replacingOccurrences(of:"\u{feff}", with:"").components(separatedBy:.newlines)
    let ini = lines.contains { $0.trimmed.lowercased() == "[rule]" }
    let yaml = lines.contains { ["rules:", "payload:"].contains($0.trimmed.lowercased()) }
    var active = !ini && !yaml
    var keys = Set(try plan.rules().map(\.key))
    for raw in lines {
      var line = raw.components(separatedBy:"#")[0].trimmed
      if line.isEmpty || line.hasPrefix(";") || line.hasPrefix("//") || line.hasPrefix("!") { continue }
      if ini && line.hasPrefix("[") { active = line.lowercased() == "[rule]"; continue }
      if yaml && line.hasSuffix(":") { active = ["rules:", "payload:"].contains(line.lowercased()); continue }
      guard active else { continue }
      if line.hasPrefix("- ") { line = String(line.dropFirst(2)).trimmed }
      line = line.trimmingCharacters(in: CharacterSet(charactersIn:"\"'"))
      let parts = line.components(separatedBy:",").map(\.trimmed)
      let candidate: RoutingRule
      if parts.count == 1 {
        if line.hasPrefix("+.") { line.removeFirst(2) }
        if line.hasPrefix("||") && line.hasSuffix("^") { line = String(line.dropFirst(2).dropLast()) }
        let ip = ipBytes(line.components(separatedBy:"/")[0]) != nil
        guard ip || line.contains(".") else { skipped += 1; continue }
        candidate = RoutingRule(kind: ip ? .network : .suffix, value: line)
      } else {
        let key = parts[0].uppercased()
        guard let kind = RuleKind(rawValue: key == "IP-CIDR6" ? "IP-CIDR" : key),
          parts.count <= 4, parts.count < 4 || parts[3].lowercased() == "no-resolve",
          kind != .keyword || plan.capturesDomains
        else { skipped += 1; continue }
        let action: RuleAction
        switch parts.count > 2 ? parts[2].uppercased() : "PROXY" {
        case "DIRECT", "直连": action = .direct
        case "REJECT", "拒绝": action = .reject
        case "PROXY","NODES","代理","代理节点": action = .proxy
        default: skipped += 1; continue
        }
        candidate = RoutingRule(kind: kind, value: parts[1], action: action)
      }
      guard let t = try? candidate.target(), keys.insert(t.key).inserted else { skipped += 1; continue }
      rules.append(candidate)
      guard rules.count <= 20000 else { throw Problem(L("一次最多导入 20,000 条规则。")) }
    }
    guard !rules.isEmpty else { throw Problem(L("没有可新增的规则。重复、无效或不支持的规则已跳过。")) }
  }
}

// Online updates are domain data only. Never accept remote actions or other config.
struct DomainFeed: Codable {
  static let link = "https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/gfw.txt"
  static var file: URL { Vault.folder.appendingPathComponent("online-domains.json") }
  var updated = Date()
  let domains: [String]
  init(_ data: Data) throws {
    guard data.count <= 2_000_000, let text = String(data:data, encoding:.utf8) else {
      throw Problem(L("在线规则格式无效。"))
    }
    var seen = Set<String>()
    for raw in text.components(separatedBy: .newlines) {
      let line = raw.trimmed.lowercased()
      if line.isEmpty || line.hasPrefix("#") { continue }
      // Some feeds include entire TLDs. Never install a broad DNS suffix
      // from the feed, but keep validating the remaining individual domains.
      if (2...63).contains(line.utf8.count), line.utf8.allSatisfy({ (97...122).contains($0) }) { continue }
      guard line.contains("."), !line.hasSuffix(".local"), !line.hasSuffix(".lan"),
        let t = try? Target(line, to: Plan.nodeTag), t.bytes == nil, t.value == line
      else { throw Problem(L("在线列表包含非域名数据。")) }
      seen.insert(line)
    }
    guard (100...30000).contains(seen.count) else { throw Problem(L("在线列表不完整或过大。")) }
    domains = seen.sorted()
  }
  static func download() throws -> DomainFeed {
    try DomainFeed(FeedRequest().load(link, agent:"Nexora/0.3").content)
  }
  func store() throws {
    try FileManager.default.createDirectory(at: Vault.folder, withIntermediateDirectories:true,
      attributes:[.posixPermissions:0o700])
    try JSONEncoder().encode(self).write(to:Self.file, options:.atomic)
  }
  static func cached() -> DomainFeed? {
    guard let data = try? Data(contentsOf:file), let value = try? JSONDecoder().decode(Self.self, from:data),
      var checked = try? DomainFeed(Data(value.domains.joined(separator:"\n").utf8)) else { return nil }
    checked.updated = value.updated
    return checked
  }
}
