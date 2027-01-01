import Darwin
import Foundation

struct Problem: LocalizedError {
  var errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
  var entries: [String] {
    components(separatedBy: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，；;")))
      .filter { !$0.isEmpty }
  }
}
struct Tunnel: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var enabled = true
  var raw = ""
  var username = ""
  var password = ""
  var targets = ""
  var dns = ""
  var tag: String { "VPN-" + id.uuidString }
}
enum RoutingPolicy: CaseIterable {
  case smart, global, direct
  var title: String {
    switch self {
    case .smart: return L("智能分流")
    case .global: return L("全局代理")
    case .direct: return L("直连")
    }
  }
}
struct Plan: Codable {
  var tunnels: [Tunnel] = []
  var subscriptions: [String: Subscription]?
  var feedFormats: [String: FeedFormat]?
  var sourceNames: [String: String]?
  var disabledSources: Set<String>?
  var chosen: String?
  var feeds = ""
  var manual = ""
  var proxy = ""
  var direct = ""
  var routes: [RoutingRule]?
  var dailyRules: Bool?
  var smart = true
  // An absent override keeps both legacy values of "smart" meaningful.
  private(set) var globalProxy: Bool?
  var policy: RoutingPolicy {
    get { globalProxy == true ? .global : smart ? .smart : .direct }
    set {
      globalProxy = newValue == .global ? true : nil
      smart = newValue != .direct
    }
  }
  var capturesDomains: Bool { policy != .direct && hasNodes }
  var policySummary: String {
    if policy == .global {
      return hasNodes ? L("未匹配的公网域名全部使用所选代理节点") : L("全局代理需要先添加并启用代理节点。")
    }
    return capturesDomains ? L("中国大陆及局域网直连，其他域名使用代理") : L("未匹配规则的流量直连")
  }
  var auto = false
  var hasNodes: Bool { !enabledSources.isEmpty }
  static let nodeTag = "Nodes"
  func label(_ tag: String) -> String {
    switch tag {
    case "REJECT": return L("拒绝连接")
    case "DIRECT": return L("本地直连")
    case Self.nodeTag: return L("代理节点")
    default: return tunnels.first { $0.tag == tag }?.name ?? L("未知通道")
    }
  }
}
typealias Object = [String: Any]

func ipBytes(_ s: String) -> [UInt8]? {
  for family in [AF_INET, AF_INET6] {
    var data = [UInt8](repeating: 0, count: family == AF_INET ? 4 : 16)
    if inet_pton(family, s, &data) == 1 { return data }
  }
  return nil
}
struct Target {
  let value: String
  let destination: String
  var bytes: [UInt8]?
  var width = 0
  var kind: RuleKind = .suffix
  init(keyword: String, to tag: String) {
    value = keyword
    destination = tag
    kind = .keyword
  }
  var key: String { bytes.map { "\($0)/\(width)" } ?? kind.rawValue + "," + value }
  var rule: String {
    if let ip = bytes {
      return "\(ip.count == 4 ? "IP-CIDR" : "IP-CIDR6"),\(value),\(destination),no-resolve"
    }
    return "\(kind.rawValue),\(value),\(destination)"
  }
  init(_ input: String, to tag: String) throws {
    destination = tag
    guard !input.isEmpty else { throw Problem(L("请填写规则目标。")) }
    let text = input.lowercased()
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    if let ip = ipBytes(String(parts[0])) {
      let maxBits = ip.count * 8
      guard parts.count < 3, let bits = parts.count == 2 ? Int(parts[1]) : maxBits,
        (1...maxBits).contains(bits)
      else {
        throw Problem(L("网段前缀无效或范围过大 · %@", input))
      }
      kind = .network
      width = bits
      bytes = Self.mask(ip, bits)
      guard ip == bytes else { throw Problem(L("请填写网段起始地址，或去掉前缀改为单个 IP · %@", input)) }
      value = "\(parts[0])/\(bits)"
    } else {
      var host = text
      if host.hasPrefix("*.") { host.removeFirst(2) }
      if host.hasSuffix(".") { host.removeLast() }
      let labels = host.components(separatedBy: ".")
      guard host.count <= 253, host.contains(where: { $0.isLetter }),
        labels.allSatisfy({
          !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-")
            && $0.allSatisfy {
              $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
            }
        })
      else { throw Problem(L("请填写域名、IP 或 CIDR，不含协议、端口或路径 · %@", input.prefix(70))) }
      value = host
      width = 1000 + labels.count
    }
  }
  static func mask(_ ip: [UInt8], _ n: Int) -> [UInt8] {
    ip.enumerated().map { i, b in b & (UInt8.max << min(8, max(0, 8 * (i + 1) - n))) }
  }
  func matches(_ host: String) -> Bool {
    if let data = bytes {
      guard let ip = ipBytes(host), data.count == ip.count else { return false }
      return Self.mask(ip, width) == data
    }
    if kind == .exact { return host == value }
    if kind == .keyword { return ipBytes(host) == nil && host.contains(value) }
    return host == value || host.hasSuffix("." + value)
  }
}
extension Plan {
  // Keep blank duplicates editable, but don't let a second import of the same
  // profile block the entry the user already configured.
  func redundantDraft(_ tunnel: Tunnel) -> Bool {
    guard tunnel.enabled, tunnel.targets.entries.isEmpty, !tunnel.raw.isEmpty else { return false }
    return tunnels.contains {
      $0.id != tunnel.id && $0.enabled && !$0.targets.entries.isEmpty
        && $0.name.trimmed == tunnel.name.trimmed && $0.raw == tunnel.raw
    }
  }
  var activeTunnels: [Tunnel] { tunnels.filter { $0.enabled && !redundantDraft($0) } }

  func rules() throws -> [Target] {
    var targets = [Target]()
    var seen = [String: String]()
    func insert(_ t: Target) throws {
      if let previous = seen[t.key] {
        if previous == t.destination { return }
        throw Problem(L("%@ 同时指向「%@」和「%@」，请保留一条。", t.value, label(previous), label(t.destination)))
      }
      seen[t.key] = t.destination
      targets.append(t)
    }
    for vpn in tunnels.filter(\.enabled) {
      for text in vpn.targets.entries { try insert(Target(text, to:vpn.tag)) }
    }
    for rule in editableRules { try insert(rule.target()) }
    return targets.sorted { a, b in
      let vpn = a.destination.hasPrefix("VPN-")
      if vpn != b.destination.hasPrefix("VPN-") { return vpn }
      return a.width > b.width
    }
  }
  // The supervisor consumes this length-prefixed header before handing stdin
  // to the core. Only routing data crosses the privileged socket.
  func networkHeader(online: [String] = []) throws -> Data {
    let captureDomains = capturesDomains
    guard policy != .global || hasNodes else { throw Problem(L("全局代理需要先添加并启用代理节点。")) }
    let routed = try rules().filter { $0.destination != "DIRECT" }
    var lines = [captureDomains ? "domains" : "split"]
    if !captureDomains && routed.contains(where: { $0.kind == .keyword }) {
      throw Problem(L("关键词规则需要选择智能分流或全局代理，并启用代理节点。"))
    }
    // Keep the physical default routes reachable by the core, including its
    // DNS, VPN and proxy transports. Only fake addresses and explicit targets
    // belong to the utun. The root DNS match supplies domain-based coverage.
    if captureDomains || !online.isEmpty || routed.contains(where: { $0.bytes == nil }) {
      lines.append("R198.18.0.0/16")
    }
    if !captureDomains { lines += online.map { "D" + $0 } }
    for target in routed {
      if let ip = target.bytes {
        guard target.width > 1, !(ip.count == 16 && target.width <= 3) else {
          throw Problem(L("路由范围过大，可能切断网络。请缩小网段 · %@", target.value))
        }
        lines.append("R" + target.value)
      } else if !captureDomains { lines.append("D" + target.value) }
      #if NATIVE_NETWORK
      if captureDomains && target.bytes == nil && target.destination.hasPrefix("VPN-") {
        lines.append("D" + target.value)
      }
      #endif
    }
    var unique = Set<String>()
    let body = Data(lines.filter { unique.insert($0).inserted }.joined(separator: "\n").utf8)
    guard body.count <= 1_048_576 else { throw Problem(L("分流规则过多，请缩减访问目标。")) }
    var size = UInt32(body.count).bigEndian
    return withUnsafeBytes(of: &size) { Data($0) } + body
  }
  func preview(_ input: String, online: [String] = []) throws -> String {
    let host = try Target.destination(input).value.components(separatedBy: "/")[0]
    let matches = try rules().filter { $0.matches(host) }
    if let first = matches.first {
      let rest = matches.dropFirst().map { "\($0.value) → \(label($0.destination))" }.joined(
        separator: L("、"))
      return "\(first.value) → \(label(first.destination))"
        + (rest.isEmpty ? "" : L("   ·   优先于 %@", rest))
    }
    if ipBytes(host) != nil { return L("未匹配 IP 规则 → 本地直连") }
    if let domain = online.first(where: { host == $0 || host.hasSuffix("." + $0) }) {
      return domain + L(" → 代理节点 · 在线规则")
    }
    if ["localhost","local","lan"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
      return L("本地域名 → 本地直连")
    }
    if policy == .global {
      return hasNodes ? L("全局代理 → 代理节点") : L("全局代理需要先添加并启用代理节点。")
    }
    return capturesDomains ? L("未命中自定义规则 · 中国大陆及局域网直连，其他域名使用代理") : L("未命中自定义规则 → 本地直连")
  }
  func coreRules(_ custom: [Target], online: [String]) throws -> [String] {
    if !capturesDomains && custom.contains(where: { $0.kind == .keyword }) {
      throw Problem(L("关键词规则需要选择智能分流或全局代理，并启用代理节点。"))
    }
    guard hasNodes || !custom.contains(where: { $0.destination == Self.nodeTag }) else { throw Problem(L("有规则指向代理，请添加节点或清空代理规则。")) }
    var rules = custom.map(\.rule)
    rules += online.map { "DOMAIN-SUFFIX," + $0 + ",Nodes" }
    rules += [
      "DOMAIN-SUFFIX,local,DIRECT", "DOMAIN-SUFFIX,localhost,DIRECT", "DOMAIN-SUFFIX,lan,DIRECT",
    ]
    for cidr in [
      "127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10",
      "169.254.0.0/16", "224.0.0.0/4",
    ] {
      rules.append("IP-CIDR,\(cidr),DIRECT,no-resolve")
    }
    rules += [
      "IP-CIDR6,::1/128,DIRECT,no-resolve", "IP-CIDR6,fc00::/7,DIRECT,no-resolve",
      "IP-CIDR6,fe80::/10,DIRECT,no-resolve",
    ]
    if policy == .smart && hasNodes {
      rules += ["GEOSITE,cn,DIRECT", "GEOIP,CN,DIRECT,no-resolve"]
    }
    rules.append(capturesDomains ? "MATCH,Nodes" : "MATCH,DIRECT")
    return rules
  }

  // Resolve only VPN transport endpoints while macOS still has its original
  // network and DNS. No addresses are persisted across starts.
  func configuration(resolveEndpoint: ((String) throws -> [String])? = nil, uplink: String? = nil, controller: String? = nil, online: [String] = [])
    throws -> Data
  {
    var endpointCache = [String: String]()
    let custom = try rules()
    var proxies = [Object]()
    var names = Set<String>()
    for vpn in activeTunnels {
      guard !vpn.name.trimmed.isEmpty, names.insert(vpn.name.trimmed.lowercased()).inserted else {
        throw Problem(L("请为已启用的 VPN 设置不同的名称。"))
      }
      guard !vpn.targets.entries.isEmpty else { throw Problem(L("请填写「%@」的访问目标，或先停用这条通道。", vpn.name)) }
      do {
        var proxy = try vpn.parse()
        if let resolveEndpoint, let server = proxy["server"] as? String {
          if ipBytes(server) == nil {
            let key = server.lowercased()
            if endpointCache[key] == nil {
              let addresses = try resolveEndpoint(server)
              endpointCache[key] = addresses.first { address in
                guard let octets = ipBytes(address), octets.count == 4 else { return false }
                return !(octets[0] == 198 && (octets[1] == 18 || octets[1] == 19)) && octets[0] != 0
              }
            }
            guard let address = endpointCache[key] else {
              throw Problem(L("启动前无法取得 VPN 服务器的真实 IPv4 地址。请检查当前网络、DNS 和其他代理设置。"))
            }
            proxy["server"] = address
          }
          if let uplink { proxy["interface-name"] = uplink }
        }
        proxies.append(proxy)
      } catch {
        throw Problem("\(vpn.name) · \(error.localizedDescription)")
      }
    }
    guard policy != .global || hasNodes else { throw Problem(L("全局代理需要先添加并启用代理节点。")) }
    guard !proxies.isEmpty || hasNodes else { throw Problem(L("请先添加 VPN、订阅或手动节点。")) }
    let inputs = enabledSources.filter {
      controller == nil || subscriptions?[$0.id]?.content.isEmpty == false
    }
    if hasNodes && inputs.isEmpty { throw Problem(L("没有可用节点，请在「代理节点」中更新或停用空订阅。")) }
    for source in inputs {
      try source.validate()
    }
    let providers = Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0.provider) })
    var groups = [Object]()
    if hasNodes {
      // Keep REJECT first. If a provider drops the selected name, the selector
      // must never silently start forwarding traffic through another node.
      groups.append(["name": Self.nodeTag, "type": "select", "proxies": ["REJECT"],
        "use": inputs.map(\.id), "default-selected": chosen ?? "REJECT", "empty-fallback": "REJECT"])
    }
    let rules = try coreRules(custom, online:online)
    var dns = Self.nodeDNS
    dns["enhanced-mode"] = "fake-ip"
    dns["fake-ip-range"] = "198.18.0.1/16"
    #if !NATIVE_NETWORK
    dns["fake-ip-filter"] = ["localhost", "+.local"]
    let tun: Object = [
      "enable": true, "file-descriptor": 3, "stack": "gvisor", "mtu": 1500,
      "auto-route": false, "auto-detect-interface": true, "dns-hijack": ["any:53", "tcp://any:53"],
      "inet6-address": ["fdfe:dcba:9876::1/126"],
    ]
    #endif
    var config: Object = [
      "allow-lan": false, "mode": "rule", "ipv6": true, "log-level": "info", "dns": dns,
      "proxies": proxies, "proxy-providers": providers, "proxy-groups": groups, "rules": rules,
      "profile": ["store-selected": false, "store-fake-ip": false],
    ]
    #if !NATIVE_NETWORK
    config["tun"] = tun
    #endif
    if hasNodes {
      config["unified-delay"] = true
      config["tcp-concurrent"] = true
    }
    if let controller { config["external-controller-unix"] = controller }
    if hasNodes, let uplink { config["interface-name"] = uplink }
    return try JSONSerialization.data(
      withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
  }
}

extension Tunnel {
  func parse() throws -> Object {
    var map: Object = [
      "name": tag, "type": "openvpn", "udp": true, "proto": "udp", "port": 1194,
      "handshake-timeout": 25,
    ]
    var block = ""
    var content = ""
    var needsAuth = false
    var remote = [String]()
    var profileDNS = [String]()
    let allowed = ["ca", "cert", "key", "tls-auth", "tls-crypt", "tls-crypt-v2", "auth-user-pass"]
    func setCredentials(_ user: String, _ pass: String) {
      map["username"] = user
      map["password"] = pass
    }
    for source in raw.components(separatedBy: .newlines) {
      let line = source.trimmed
      if !block.isEmpty {
        if line == "</\(block)>" {
          if block == "auth-user-pass" {
            let pair = content.components(separatedBy: "\n")
            guard pair.count >= 2 else { throw Problem(L("配置中的账号格式不完整。")) }
            setCredentials(pair[0], pair[1])
          } else {
            if block == "cert", let range = content.range(of: "-----BEGIN CERTIFICATE-----") {
              content = String(content[range.lowerBound...])
            }
            map[block] = content
          }
          block = ""
          content = ""
        } else if !line.isEmpty {
          content += line + "\n"
        }
        continue
      }
      if line.hasPrefix("#") || line.hasPrefix(";") || line.isEmpty { continue }
      if line.hasPrefix("<") {
        block = String(line.dropFirst().dropLast())
        guard allowed.contains(block) else { throw Problem(L("包含不支持的内联配置段，请使用带内嵌证书的标准 .ovpn。")) }
        continue
      }
      let parts = line.split(whereSeparator: { $0.isWhitespace }).map {
        String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
      }
      guard let opt = parts.first else { continue }
      let arg = parts.count > 1 ? parts[1] : ""
      switch opt {
      case "dhcp-option":
        if arg.uppercased() == "DNS", parts.count >= 3, ipBytes(parts[2])?.count == 4,
          !profileDNS.contains(parts[2])
        {
          profileDNS.append(parts[2])
        }
      case "remote":
        guard remote.isEmpty else { throw Problem(L("含多个 remote，请拆成每个服务器一份配置。")) }
        remote = Array(
          parts.dropFirst().prefix(while: { !$0.hasPrefix("#") && !$0.hasPrefix(";") }))
      case "port", "rport": map["port"] = Int(arg) ?? 0
      case "proto", "cipher", "auth", "key-direction", "data-ciphers-fallback": map[opt] = arg
      case "data-ciphers", "ncp-ciphers": map["data-ciphers"] = arg.components(separatedBy: ":")
      case "comp-lzo": map[opt] = arg.isEmpty ? "adaptive" : arg
      case "auth-user-pass": needsAuth = true
      case "ping", "ping-restart", "tran-window", "tun-mtu":
        map[opt == "tun-mtu" ? "mtu" : opt] = Int(arg)
      case "dev", "dev-type": if !arg.hasPrefix("tun") { throw Problem(L("只支持 tun 设备。")) }
      case "remote-cert-tls": if arg != "server" { throw Problem(L("只支持验证服务器证书。")) }
      case "ca", "key", "cert", "tls-auth", "tls-crypt", "tls-crypt-v2":
        guard arg == "[inline]" else { throw Problem(L("请将 %@ 文件嵌入 .ovpn 后导入。", opt)) }
        if opt == "tls-auth", parts.count > 2 { map["key-direction"] = parts[2] }
      case "client", "tls-client", "persist-key", "persist-tun", "nobind", "resolv-retry", "verb",
        "mute", "mute-replay-warnings", "auth-nocache", "auth-retry", "explicit-exit-notify",
        "redirect-gateway", "route", "route-ipv6", "route-nopull", "pull", "float",
        "remote-random", "reneg-sec", "connect-retry", "connect-timeout", "sndbuf", "rcvbuf",
        "fast-io", "mssfix", "tun-mtu-extra", "block-outside-dns", "register-dns", "setenv",
        "ignore-unknown-option", "windows-driver", "keepalive", "ping-timer-rem",
        "persist-remote-ip":
        break
      default: throw Problem(L("暂不支持指令 %@，请检查原始配置。", opt.prefix(40)))
      }
    }
    guard block.isEmpty, !remote.isEmpty, map["ca"] != nil else {
      throw Problem(L("请导入包含 remote 和内嵌 CA 的 .ovpn 文件。"))
    }
    map["server"] = remote[0]
    if remote.count > 1 { map["port"] = Int(remote[1]) ?? 0 }
    guard (1...65535).contains(map["port"] as? Int ?? 0) else { throw Problem(L("服务器端口有误。")) }
    let proto = remote.count > 2 ? remote[2] : map["proto"] as? String ?? ""
    guard ["tcp", "tcp-client", "tcp4", "tcp4-client", "udp", "udp4"].contains(proto) else {
      throw Problem(L("需要 TCP 或 UDP 协议。"))
    }
    map["proto"] = proto.hasPrefix("tcp") ? "tcp" : "udp"
    // Preserve the imported cipher policy, including an absent data-ciphers list.
    if !username.isEmpty && !password.isEmpty { setCredentials(username, password) }
    if needsAuth || !username.isEmpty || !password.isEmpty || map["cert"] == nil
      || map["key"] == nil
    {
      guard !(map["username"] as? String ?? "").isEmpty, !(map["password"] as? String ?? "").isEmpty
      else { throw Problem(L("请填写 VPN 用户名和密码。")) }
    }
    // The DNS resolver belongs to this OpenVPN session, never to the global DNS list.
    let manual = dns.entries
    guard manual.allSatisfy({ ipBytes($0)?.count == 4 }) else {
      throw Problem(L("自定义 DNS 需要填写 IPv4 地址，清空即可恢复自动获取。"))
    }
    map["remote-dns-resolve"] = true
    if manual.isEmpty {
      map["use-pushed-dns"] = true
      if !profileDNS.isEmpty { map["dns"] = profileDNS }
    } else {
      map["dns"] = manual
    }
    return map
  }
}


extension Plan {
  static var nodeDNS: Object {
    let resolvers = ["223.5.5.5", "119.29.29.29"]
    return ["enable": true, "ipv6": false, "nameserver": resolvers, "proxy-server-nameserver": resolvers]
  }
}
