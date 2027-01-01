import Foundation

// Exercise the same preference writes as the app without reading VPN profiles,
// contacting a provider, or opening Keychain.
@MainActor func testPreferences() {
  var saved = Plan()
  var fail = false
  var writes = 0
  let m = Model { plan in
    if fail { throw Problem("Unavailable") }
    saved = plan
    writes += 1
  }
  let previous = UserDefaults.standard.object(forKey: AppLanguage.key)
  defer { UserDefaults.standard.set(previous, forKey: AppLanguage.key) }
  m.plan.tunnels = [Tunnel(name: "Office"), Tunnel(name: "Cloud")]
  m.plan.feeds = "https://example.invalid/sub"
  m.plan.chosen = "Demo 香港 %s"
  precondition(m.hasEdits && m.save(includingVPN: true) && !m.hasEdits)
  let original = saved.tunnels
  m.plan.tunnels[0].username = "draft"
  m.plan.tunnels[0].password = "temporary"
  let draft = m.plan.tunnels
  for language: AppLanguage in [.english, .chinese, .system] {
    m.language = language
    precondition(AppLanguage.preferred == language)
    precondition(m.hasEdits && m.plan.tunnels == draft && m.plan.chosen == saved.chosen)
    precondition(m.plan.feeds == saved.feeds && writes == 1)
  }
  precondition(m.updatePreferences { $0.policy = .global })
  precondition(saved.policy == .global && saved.tunnels == original && m.hasEdits)
  let profile = m.plan.tunnels.removeLast()
  precondition(m.save(removing: profile.id))
  precondition(saved.tunnels == [original[0]] && m.hasEdits)
  m.running = true
  precondition(!m.updatePreferences { $0.smart = false })
  precondition(!m.updatePreferences { $0.policy = .direct })
  m.running = false
  fail = true
  precondition(!m.updatePreferences { $0.smart = false })
  precondition(m.plan.smart && m.error && m.hasEdits && saved.tunnels == [original[0]])
  fail = false
  precondition(m.save(includingVPN: true) && !m.hasEdits && saved.tunnels == [draft[0]])
  print("PASS · live language changes, draft isolation, profile deletion and rollback")
}
MainActor.assumeIsolated { testPreferences() }

import ServiceManagement

private final class FakeLoginService: LoginItemService {
  var status = SMAppService.Status.notRegistered
  var fail = false
  var requests = 0
  func register() throws {
    requests += 1
    if fail { throw Problem("Rejected") }
    status = .requiresApproval
  }
  func unregister() throws { status = .notRegistered }
}
MainActor.assumeIsolated {
  let service = FakeLoginService()
  let login = LoginItem(service: service)
  precondition(!login.registered && service.requests == 0)
  login.setEnabled(true)
  login.setEnabled(true)
  precondition(login.registered && login.status == .requiresApproval && service.requests == 1)
  service.status = .enabled
  login.refresh()
  precondition(login.status == .enabled && !login.failed)
  login.setEnabled(false)
  precondition(!login.registered && service.status == .notRegistered)
  service.fail = true
  login.setEnabled(true)
  precondition(login.failed && !login.registered)
  print("PASS · login item registration, external approval, removal and failure")
}

MainActor.assumeIsolated {
  let state = Model { _ in preconditionFailure("Locked configuration was overwritten") }
  var prompts = [Bool]()
  func read(_ interactive: Bool) throws -> Plan {
    prompts.append(interactive)
    throw Vault.AccessError.needsUnlock
  }
  state.load(read:read)
  state.load(read:read)
  precondition(state.locked && state.unlockNeeded && !state.save() && prompts == [false])
  state.load(interactive:true,read:read)
  precondition(state.locked && state.unlockNeeded && !state.save() && prompts == [false,true])
  state.load(interactive:true) { interactive in
    precondition(interactive)
    var example = Plan()
    example.auto = true
    return example
  }
  precondition(!state.locked && !state.busy && !state.pending && !state.running && !state.plan.auto)
  print("PASS · silent startup, cancelled unlock, protected snapshot and no chained admin prompt")
}

MainActor.assumeIsolated {
  let state = Model { _ in preconditionFailure("Opening a window must not overwrite saved settings") }
  state.load { interactive in
    precondition(!interactive)
    var old = Plan()
    old.auto = true
    old.tunnels = [Tunnel(name: "Office")]
    return old
  }
  precondition(state.plan.tunnels.count == 1 && !state.hasEdits && !state.plan.auto)
  precondition(!state.locked && !state.busy && !state.pending && !state.running && state.process == nil)
  print("PASS · legacy automatic routing cannot request authorization at launch")
}

#if NX_BUNDLED
func testLiveRouting() throws {
  let dir = URL(fileURLWithPath:"/private/tmp/Nexora-" + UUID().uuidString)
  try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
  defer { try? FileManager.default.removeItem(at:dir) }
  let api = NodeAPI(dir:dir)
  var pair = [Int32](repeating:0,count:2)
  precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&pair) == 0)
  let channel = FileHandle(fileDescriptor:pair[0],closeOnDealloc:true)
  let peer = FileHandle(fileDescriptor:pair[1],closeOnDealloc:true)
  let config: Object = ["tun":["enable":false], "rules":["MATCH,DIRECT"],
    "external-controller-unix":api.path,"log-level":"silent"]
  let bytes = try JSONSerialization.data(withJSONObject:config,options:[.sortedKeys,.withoutEscapingSlashes])
  let core = Process(), input = Pipe()
  let archSuffix = ProcessInfo.processInfo.environment["NX_ARCH"] == "x86_64" ? "-x86_64" : ""
  core.executableURL = URL(fileURLWithPath:FileManager.default.currentDirectoryPath + "/Vendor/mihomo-nexora" + archSuffix)
  core.arguments = ["-d",dir.path,"-f","/dev/stdin"]
  core.standardInput = input
  core.standardOutput = FileHandle.nullDevice
  core.standardError = FileHandle.nullDevice
  try core.run()
  defer { if core.isRunning { core.terminate() }; core.waitUntilExit() }
  try input.fileHandleForWriting.write(contentsOf:bytes)
  try input.fileHandleForWriting.close()
  for _ in 0..<100 {
    if (try? api.request("/rules")) != nil { break }
    usleep(50000)
  }
  _ = try api.request("/rules")
  var plan = Plan()
  let old = try LiveRouting(plan.networkHeader() + bytes, dir:dir, channel:channel)
  plan.installRules([RoutingRule(value:"example.test",action:.reject)])
  let next = try old.replacing(plan,domains:[])
  for reply in ["E","R"] {
    try peer.write(contentsOf:Data(reply.utf8))
    do {
      try next.apply(over:old)
      precondition(reply == "R")
    } catch LiveRouting.Failure.rejected { precondition(reply == "E") }
    precondition(peer.readData(ofLength:next.header.count) == next.header)
    let rules = try api.request("/rules")["rules"] as! [Object]
    precondition(rules.first?["proxy"] as? String == (reply == "R" ? "REJECT" : "DIRECT"))
  }
  var vpn = Tunnel(name:"Test")
  vpn.targets = "internal.test\n192.0.2.0/24"
  plan.tunnels = [vpn]
  var installed = config
  installed["proxies"] = [["name":vpn.tag,"server":"192.0.2.3"]]
  let start = try LiveRouting(plan.networkHeader() + JSONSerialization.data(withJSONObject:installed), dir:dir, channel:channel)
  plan.tunnels[0].targets = "new.test\n198.51.100.0/24"
  let changed = try start.replacing(plan,domains:["online.test"])
  let header = String(decoding:changed.header.dropFirst(4),as:UTF8.self)
  precondition(header.contains("Dnew.test") && header.contains("Donline.test") && header.contains("R198.51.100.0/24") && !header.contains("internal.test"))
  let parsed = try JSONSerialization.jsonObject(with:changed.config) as! Object
  precondition((parsed["proxies"] as! [Object]).first?["server"] as? String == "192.0.2.3")
  precondition((parsed["rules"] as! [String]).contains("DOMAIN-SUFFIX,new.test," + vpn.tag))
  print("PASS · live core commit, service rejection rollback, VPN target replacement and endpoint preservation")
}
try testLiveRouting()
#endif

#if NX_BUNDLED
// The test runner provides only a loopback port. No real profile or system DNS.
if let port = UInt16(ProcessInfo.processInfo.environment["NX_TEST_HTTP_PORT"] ?? "") {
  let url = try RuleProbe.url("http://127.0.0.1:\(port)/check?discard=1")
  Task {
    let (status, local) = await RuleProbe().send(url)
    precondition(status.hasPrefix("HTTP 302") && local != nil, status)
    print("PASS · loopback HEAD, metrics, no redirects")
    exit(0)
  }
  dispatchMain()
}
#endif
