import Foundation
UserDefaults.standard.register(defaults: [AppLanguage.key: "zh-Hans"])

func reject(_ f: () throws -> Void) {
  do {
    try f()
    fatalError("Invalid input accepted")
  } catch {}
}
var plan = Plan()
let cert = try String(contentsOfFile: "build/demo.pem", encoding: .utf8)
for index in 1...5 {
  var t = Tunnel(name: "Office \(index)")
  t.targets = "team\(index).example.org,10.\(index).0.0/16"
  t.dns = "10.0.0.53"
  t.raw = """
    client
    dev tun
    remote 127.0.0.1 1194 udp
    auth-user-pass
    cipher AES-256-CBC
    remote-cert-tls server
    redirect-gateway def1
    <ca>
    \(cert)
    </ca>
    """
  t.username = "test"
  t.password = "fixture"
  plan.tunnels.append(t)
}
plan.tunnels[0].targets += " example.org 10.0.0.0/8 fd00::/8"
plan.tunnels[1].targets += " 10.1.1.1 fd01::/16"
for (h, v) in [
  ("a.team2.example.org", 2), ("TEAM5.EXAMPLE.ORG", 5), ("example.org", 1),
  ("somethingexample.org", 0), ("10.2.1.1", 2), ("10.1.1.1", 2), ("10.90.0.4", 1), ("fd01::5", 2),
  ("fd00::6", 1), ("11.0.0.0", 0),
] {
  let s = try plan.preview(h)
  precondition(s.contains(v == 0 ? "本地直连" : "→ Office \(v)"), s)
}
var duplicate = plan
duplicate.direct = "10.1.1.1/32"
reject { _ = try duplicate.configuration() }
duplicate.direct = "*.EXAMPLE.ORG"
reject { _ = try duplicate.configuration() }
for bad in [
  "h://a", "192.168.0.2/24", "a,b", "1.2.3.4/0", "2.3.4.256", "2001:db8::/129",
  "vpn.example.org:443",
] {
  reject { _ = try Target(bad, to: "test") }
}
var bad = plan.tunnels[0]
bad.raw += "\nup /bin/echo"
reject { _ = try bad.parse() }
bad = plan.tunnels[0]
bad.dns = "not-an-ip"
reject { _ = try bad.parse() }
plan.tunnels[0].dns = ""
plan.tunnels[1].dns = "  "
plan.tunnels[1].raw +=
  "\ndhcp-option DNS 10.8.0.1\ndhcp-option DNS 10.8.0.1\ndhcp-option DNS 10.8.0.2\ndhcp-option DOMAIN office.example"
plan.tunnels[2].raw += "\ndhcp-option DNS 10.9.0.1"
let automatic = try plan.tunnels[0].parse()
precondition(automatic["data-ciphers"] == nil)
precondition(automatic["cipher"] as? String == "AES-256-CBC")
for directive in ["data-ciphers", "ncp-ciphers"] {
  var custom = plan.tunnels[0]
  custom.raw += "\n\(directive) AES-128-GCM:AES-256-GCM"
  let parsed = try custom.parse()
  precondition(parsed["data-ciphers"] as? [String] == ["AES-128-GCM", "AES-256-GCM"])
}
precondition(
  automatic["remote-dns-resolve"] as? Bool == true && automatic["use-pushed-dns"] as? Bool == true
    && automatic["dns"] == nil)
let fallback = try plan.tunnels[1].parse()
precondition(
  fallback["use-pushed-dns"] as? Bool == true
    && fallback["dns"] as? [String] == ["10.8.0.1", "10.8.0.2"])
let manual = try plan.tunnels[2].parse()
precondition(manual["use-pushed-dns"] == nil && manual["dns"] as? [String] == ["10.0.0.53"])
let restored = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(plan))
precondition(restored.tunnels[2].dns == "10.0.0.53")
bad = plan.tunnels[0]
bad.password = ""
reject { _ = try bad.parse() }
var importedTwice = plan
let draft = Tunnel(name: plan.tunnels[0].name, raw: plan.tunnels[0].raw)
importedTwice.tunnels.insert(draft, at: 0)
precondition(importedTwice.redundantDraft(draft) && importedTwice.activeTunnels.count == 5)
_ = try importedTwice.configuration()
importedTwice.tunnels[0].raw += "\n# different"
reject { _ = try importedTwice.configuration() }
var named = plan
for i in [0, 1] {
  named.tunnels[i].raw = named.tunnels[i].raw.replacingOccurrences(
    of: "127.0.0.1", with: "gateway.example.org")
}
var lookups = [String]()
let launch = try named.configuration(
  resolveEndpoint: { host in
    lookups.append(host)
    return ["198.18.0.3", "198.19.0.2", "192.0.2.9"]
  }, uplink: "en7")
let rendered = try JSONSerialization.jsonObject(with: launch) as! Object
let endpoints = rendered["proxies"] as! [Object]
precondition(lookups == ["gateway.example.org"])
precondition(
  endpoints[0]["server"] as? String == "192.0.2.9"
    && endpoints[1]["server"] as? String == "192.0.2.9")
precondition(
  endpoints[0]["interface-name"] as? String == "en7"
    && endpoints[2]["server"] as? String == "127.0.0.1")
precondition(endpoints[0]["use-pushed-dns"] as? Bool == true)
precondition(endpoints[0]["data-ciphers"] == nil && endpoints[0]["cipher"] as? String == "AES-256-CBC")
let offline = try named.configuration()
precondition(String(decoding: offline, as: UTF8.self).contains("gateway.example.org"))
reject { _ = try named.configuration(resolveEndpoint: { _ in ["198.18.0.3"] }) }
reject { _ = try named.configuration(resolveEndpoint: { _ in [] }) }
let refreshed = try named.configuration(resolveEndpoint: { _ in ["192.0.2.12"] })
precondition(String(decoding: refreshed, as: UTF8.self).contains("192.0.2.12"))
print("PASS · pre-TUN endpoint resolution and isolation")
let data = try plan.configuration()
let result = try JSONSerialization.jsonObject(with: data) as! Object
precondition((result["proxies"] as! [Object]).count == 5)
precondition(!String(decoding: data, as: UTF8.self).contains("redirect-gateway"))
try data.write(to: URL(fileURLWithPath: "build/five.json"))
plan.manual = "trojan://test@127.0.0.1:23456#Demo"
plan.proxy = "outside.example.net"
plan.feeds = "https://example.invalid/demo"
try plan.configuration().write(to: URL(fileURLWithPath: "build/complete.json"))
plan.feeds = ""
try plan.configuration().write(to: URL(fileURLWithPath: "build/manual.json"))
try plan.manual.write(toFile: "build/manual.txt", atomically: true, encoding: .utf8)
print(
  "PASS · routing, overlap, invalid input, DNS, credentials, 5 VPN profiles and proxy providers")

func networkLines(_ p: Plan) throws -> [String] {
  let header = try p.networkHeader()
  let body = header.dropFirst(4)
  precondition(header.prefix(4).reduce(0) { ($0 << 8) | Int($1) } == body.count)
  return String(decoding: body, as: UTF8.self).components(separatedBy: "\n")
}
var scoped = Plan()
scoped.tunnels = [Tunnel(name: "Active", targets: "*.team.example"),
                  Tunnel(name: "Other", enabled: false, targets: "other.example")]
scoped.direct = "direct.example"
let domainOnly = try networkLines(scoped)
precondition(domainOnly == ["split", "R198.18.0.0/16", "Dteam.example"])
scoped.tunnels[0].targets = "192.0.2.9 fd00::/8"
let ipOnly = try networkLines(scoped)
precondition(ipOnly == ["split", "R192.0.2.9/32", "Rfd00::/8"])
let automaticProxy = try networkLines(plan)
precondition(automaticProxy.prefix(2) == ["domains","R198.18.0.0/16"])
precondition(automaticProxy.contains("R10.1.1.1/32") && automaticProxy.contains("Rfd01::/16"))
precondition(!automaticProxy.contains { $0.hasPrefix("D") || $0.hasSuffix("/1") || $0.hasSuffix("/3") })
var unsafe = plan
unsafe.proxy = "0.0.0.0/1"
reject { _ = try unsafe.networkHeader() }
var onlyNodes = Plan()
onlyNodes.manual = plan.manual
let domainCapture = try networkLines(onlyNodes)
precondition(domainCapture == ["domains","R198.18.0.0/16"])
plan.smart = false
let explicit = try networkLines(plan)
precondition(explicit.first == "split" && explicit.contains("Doutside.example.net")
  && explicit.contains("R10.1.1.1/32") && explicit.contains("Dteam5.example.org"))
print("PASS · split mode routes and smart mode selection")

let rulesText = """
[General]
dns-server = example.org
[Rule]
DOMAIN,only.example,PROXY
DOMAIN-SUFFIX,all.example,DIRECT
DOMAIN-KEYWORD,tracking,REJECT
IP-CIDR,192.0.2.0/24,PROXY,no-resolve
IP-CIDR6,2001:db8::/32,DIRECT
DOMAIN,only.example,DIRECT
RULE-SET,https://example.org/unsupported,PROXY
FINAL,DIRECT
[Host]
other.example = 127.0.0.1
"""
var rulePlan = Plan()
rulePlan.manual = plan.manual
let batch = try RuleImport(Data(rulesText.utf8), plan:rulePlan)
precondition(batch.rules.count == 5 && batch.skipped == 3)
rulePlan.installRules(batch.rules)
let exact = try rulePlan.preview("only.example")
let sub = try rulePlan.preview("sub.only.example")
let keyword = try rulePlan.preview("tracking.test")
precondition(exact.hasSuffix("代理节点") && sub.hasPrefix("未命中") && keyword.hasSuffix("拒绝连接"))
let payload = try RuleImport(Data("payload:\n  - '+.other.example'\n  - 'DOMAIN-SUFFIX,all.example,PROXY'".utf8),plan:rulePlan)
precondition(payload.rules.count == 1 && payload.skipped == 1)
let restoredRules = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(rulePlan))
precondition(restoredRules.routes == rulePlan.routes)
let sample = URL(fileURLWithPath:ProcessInfo.processInfo.environment["NX_TEST_FEED"] ?? "build/gfw-sample.txt")
let domains = try DomainFeed(FileManager.default.fileExists(atPath:sample.path) ? Data(contentsOf:sample) : Data((0..<150).map{"a\($0).example"}.joined(separator:"\n").utf8))
let mixedFeed = (0..<110).map { "item\($0).example" }.joined(separator:"\n") + "\ngle\ngoog\ngoogle"
let filtered = try DomainFeed(Data(mixedFeed.utf8))
precondition(filtered.domains.count == 110 && filtered.domains.allSatisfy { $0.contains(".") })
reject { _ = try DomainFeed(Data((mixedFeed + "\nMATCH,PROXY").utf8)) }
reject { _ = try DomainFeed(Data("example.com\nMATCH,PROXY".utf8)) }
print("PASS · online list", domains.domains.count)
let expanded = try rulePlan.configuration(online:domains.domains)
try expanded.write(to:URL(fileURLWithPath:"build/expanded.json"))
rulePlan.smart = false
rulePlan.installRules(batch.rules.filter { $0.kind != .keyword })
let expandedHeader = try rulePlan.networkHeader(online:domains.domains)
let contents = String(decoding:expandedHeader.dropFirst(4),as:UTF8.self)
precondition(contents.contains("Donly.example") && contents.contains("D"+domains.domains[0]))
print("PASS · exact, keyword, CIDR, YAML, deduplication and scoped DNS")

var global = named
global.manual = "trojan://test@127.0.0.1:23456#Demo"
global.policy = .global
global.installRules([
  RoutingRule(kind:.keyword,value:"blocked",action:.reject),
  RoutingRule(kind:.suffix,value:"home.cn",action:.direct),
])
let globalBytes = try global.configuration()
let globalConfig = try JSONSerialization.jsonObject(with:globalBytes) as! Object
let globalRules = globalConfig["rules"] as! [String]
precondition(globalRules.last == "MATCH,Nodes" && !globalRules.contains { $0.hasPrefix("GEO") })
precondition(globalRules.contains("DOMAIN-SUFFIX,home.cn,DIRECT"))
precondition(globalRules.contains("DOMAIN-KEYWORD,blocked,REJECT"))
precondition(globalRules.first?.contains(",VPN-") == true)
let globalHeader = try networkLines(global)
precondition(globalHeader.prefix(2) == ["domains","R198.18.0.0/16"])
precondition(!globalHeader.contains { $0.hasSuffix("/1") || $0.hasSuffix("/0") })
let globalRestored = try JSONDecoder().decode(Plan.self, from:JSONEncoder().encode(global))
precondition(globalRestored.policy == .global)
precondition(restored.policy == .smart)
let directPlan = try JSONDecoder().decode(Plan.self,from:JSONEncoder().encode(plan))
precondition(directPlan.policy == .direct)
try globalBytes.write(to:URL(fileURLWithPath:"build/global.json"))
var noProxy = named
noProxy.policy = .global
reject { _ = try noProxy.configuration() }
reject { _ = try noProxy.networkHeader() }
print("PASS · global domain policy, precedence, route isolation and legacy plan migration")

for (value, result) in [
  ("https://www.example.cn/a?x=hello#title", "全局代理 → 代理节点"),
  ("HTTPS://team2.example.org:443/path?a=b#foo", "Office 2"),
  ("https://user:password@sub.team2.example.org/blocked", "Office 2"),
  ("www.home.cn:444/blocked?x=foo", "本地直连"),
  ("blocked.example.cn/path", "拒绝连接"),
  ("https://x.local./any", "本地直连"),
  ("https://[fd01::5]:443/test", "Office 2"),
  ("http://10.1.1.1:8080/?x=2", "Office 2"),
  ("10.90.0.4", "Office 1"),
  ("https://outside.test/?r=https://blocked.example", "全局代理 → 代理节点"),
  ("203.0.113.200", "本地直连")
] {
  let verdict = try global.preview(value)
  precondition(verdict.contains(result) && !verdict.contains("password"), verdict)
}
for value in ["https://", "file:///etc/passwd", "ftp://test.com", "https://a.test:99999", "https://bad host/foo", "10.1.1.1/24", "127.0.0.1/0"] {
  reject { _ = try global.preview(value) }
}
print("PASS · full URL rule preview, ports, query, IPv6 and invalid input")

let original = global.tunnels[0]
let imported = try DestinationImport(Data("""
  \u{feff}# examples
  git.company.example
  *.GIT.COMPANY.example.
  https://dashboard.company.example:8080/path?q=1#x
  192.0.2.10
  192.0.2.10/32
  IP-CIDR,192.0.2.0/24
  - '2001:db8::/32'
  10.1.0.0/16
  team2.example.org
  home.cn
  0.0.0.0/1
  invalid address
  192.0.2.1/24
  DOMAIN-SUFFIX,api.example
  """.utf8),plan:global,profile:original)
precondition(imported.added == ["git.company.example","dashboard.company.example","192.0.2.10","192.0.2.0/24","2001:db8::/32","api.example"],String(describing:imported.added))
precondition(imported.skipped == 8)
precondition(imported.appending(to: original.targets).hasPrefix(original.targets + "\n"))
reject { _ = try DestinationImport(Data([0xff]),plan:global,profile:original) }
reject { _ = try DestinationImport(Data("team2.example.org".utf8),plan:global,profile:original) }
reject { _ = try DestinationImport(Data(count:DestinationImport.limit+1),plan:global,profile:original) }
print("PASS · VPN destination import, append, deduplication, safety limits and conflict handling")

let sampleNodes = [42, nil, 0, 5, 42, -1].enumerated().map {
  ProxyNode(source:"test", id:String($0.offset), name:"node", kind:"test", delay:$0.element)
}
precondition(NodeOrder.original.ordered(sampleNodes) == sampleNodes)
precondition(NodeOrder.ascending.ordered(sampleNodes).map(\.id) == ["3","0","4","1","2","5"])
precondition(NodeOrder.descending.ordered(sampleNodes).map(\.id) == ["0","4","3","1","2","5"])
for (raw, result) in [("example.org","https://example.org"),
  ("http://example.org:8080/path?secret=test#hash","http://example.org:8080/path"),
  ("::1","https://[::1]")] {
  let url = try RuleProbe.url(raw)
  precondition(url.absoluteString == result)
}
for raw in ["ftp://example.org","http://user:password@example.org","192.0.2.0/24","*.example.org",""] {
  reject { _ = try RuleProbe.url(raw) }
}
print("PASS · stable latency ordering, request URLs, credentials and CIDR rejection")
