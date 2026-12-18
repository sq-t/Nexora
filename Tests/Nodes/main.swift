import Foundation
import CryptoKit
UserDefaults.standard.register(defaults: [AppLanguage.key: "zh-Hans"])
signal(SIGPIPE,SIG_IGN)
let core = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Vendor/mihomo-nexora")
let provider = NodeSource(link: "https://example.invalid/sub?key=a,b", manual: false, index: 0)
let quota = "Upload=100; download=200; total=1024; expire=2000000000"
let empty = Subscription(Data("proxies: []\nproxy-groups: []\nrules: [MATCH,DIRECT]".utf8), info: quota)
precondition(empty.remaining == 724 && empty.expiry != nil)
precondition(Subscription(Data(), info: nil).remaining == nil)
precondition(Subscription(Data(), info:"upload=100;download=200;total=25").remaining == 0)
precondition(Subscription(Data(), info:"upload=9223372036854775807;download=200;total=25").remaining == nil)
var calls = 0
let noNodes = try Subscription.retrieve(provider, download: { _,_ in calls += 1; return empty }, core: core)
precondition(noNodes.issue?.contains("列表为空") == true && noNodes.remaining == 724 && calls == 5)
var requested: [String] = []
let fallback = try Subscription.retrieve(provider, download: { link,agent in
  precondition(link == provider.link)
  requested.append(agent)
  if agent == "clash.meta" { return empty }
  precondition(agent.hasPrefix("ClashMetaForAndroid/"))
  return Subscription(Data("trojan://test@127.0.0.1:1234#node".utf8).base64EncodedData(), info:nil)
}, core: core)
precondition(fallback.remaining == 724 && fallback.nodes(provider).count == 1)
precondition(requested.count == 2 && fallback.compatibility == true && fallback.expiry == empty.expiry)
let generic = try Subscription.retrieve(provider, download: { _,agent in
  if agent == "clash.meta" { return empty }
  if agent != "Nexora/0.2" { throw Problem("temporary") }
  return Subscription(Data("trojan://test@127.0.0.1:1234#node".utf8), info:nil)
}, core: core)
precondition(generic.nodes(provider).count == 1 && generic.remaining == 724)
let full = try Subscription.retrieve(provider, download: { _,agent in
  if agent.hasPrefix("Shadowrocket/") {
    let links = (0..<69).map { "\($0 < 39 ? "trojan" : "anytls")://test@127.0.0.1:1234#node\($0)" }
    return Subscription(Data(links.joined(separator:"\n").utf8).base64EncodedData(),info:nil)
  }
  return empty
}, core: core)
precondition(full.nodes(provider).count == 69 && full.remaining == 724)
precondition(full.nodes(provider).filter { $0.kind == "anytls" }.count == 30)
var explicitFeed = provider
explicitFeed.preferred = .rocket
let forced = try Subscription.retrieve(explicitFeed, download: { _,agent in
  precondition(agent.hasPrefix("Shadowrocket/"))
  return Subscription(Data("anytls://test@127.0.0.1:8443#test".utf8),info:quota)
}, core: core)
precondition(forced.nodes(provider).count == 1 && forced.clientFormat == FeedFormat.rocket.rawValue)
let depleted = try Subscription.retrieve(provider, download: { _,agent in
  precondition(agent == "clash.meta")
  return Subscription(empty.content, info:"total=10;upload=2;download=8")
}, core: core)
precondition(depleted.remaining == 0 && depleted.issue != nil)
let other = NodeSource(link:"https://other.invalid/feed",manual:false,index:1)
var grouped = Plan()
grouped.feeds = [provider.link,other.link].joined(separator:"\n")
grouped.subscriptions = [provider.id:fallback,other.id:generic]
grouped.renameSource(provider, name:"  Work  ")
precondition(grouped.sources[0].title == "Work" && grouped.sources[0].id == provider.id)
let rows = NodeCatalog(plan:grouped).nodes
precondition(rows.count == 2 && rows[0].name == rows[1].name && rows[0].id != rows[1].id)
do {
  var measured = rows
  measured[0].delay = 37
  measured[0].probe = ProbeResult(samples:[30, 37, 40])
  measured[1].delay = 0
  measured[1].probe = ProbeResult(errors:[.timeout])
  var catalog = NodeCatalog(plan:grouped)
  catalog.plan.chosen = rows[0].id
  // A fresh download can contain exactly the previous node list.
  catalog.refresh(ids:[provider.id], live:nil) { source in
    precondition(source.id == provider.id)
    return fallback
  }
  let first = catalog.nodes(preserving:measured)
  precondition(first[0] == rows[0] && first[1] == measured[1] && catalog.plan.chosen == rows[0].id)
  catalog.refresh(ids:nil, live:nil) { _ in fatalError("fresh cache must be reused") }
  precondition(catalog.nodes(preserving:measured) == measured)
  catalog.refresh(ids:[provider.id, other.id], live:nil) { source in
    if source.id == provider.id { throw Problem("offline") }
    return generic
  }
  let partial = catalog.nodes(preserving:measured)
  precondition(partial[0] == measured[0] && partial[1] == rows[1])
  catalog.refresh(ids:[provider.id,other.id], live:nil) { $0.id == provider.id ? fallback : generic }
  precondition(catalog.errors.isEmpty && catalog.nodes(preserving:measured) == rows)
  print("PASS · successful refresh clears delay, failure and stability details only for refreshed sources")
}
try grouped.replaceSource(provider, with:nil, manual:false)
precondition(grouped.sourceNames?[provider.id] == nil && NodeCatalog(plan:grouped).nodes.count == 1)
var plan = Plan()
try plan.replaceSource(nil, with: provider.link, manual: false)
let server = CommandLine.arguments.dropFirst().first ?? "12678"
let uri="http://127.0.0.1:\(server)#%E9%A6%99%E6%B8%AF%20A%2FB%23Test"
try plan.replaceSource(nil, with: uri, manual: true)
let manual = plan.sources[1]
let single = try Subscription.retrieve(manual, core: core)
precondition(single.nodes(manual).first?.name == "香港 A/B#Test")
plan.subscriptions = [provider.id: fallback, manual.id: single]
plan.chosen = single.nodes(manual)[0].id
let config = try plan.configuration(controller: "/tmp/fixture")
precondition(!String(decoding: config, as: UTF8.self).contains("example.invalid"))
let settings = try JSONSerialization.jsonObject(with:config) as! Object
precondition(settings["unified-delay"] as? Bool == true)
let restored = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(plan))
precondition(restored.chosen == plan.chosen && restored.sources.count == 2)
print("PASS · quota, empty YAML, alternate subscription format, individual links, persistence")
// Simulate 26 different ports behind one hostname, plus an unrelated host.
do {
  var cold = NodeBench.Admission()
  for i in 0..<3 { precondition(cold.admit(now:Double(i)/10)) }
  precondition(!cold.admit(now:0.4))
  var healthy = cold, failed = cold
  var dual = cold
  var alternate = ProbeResult(samples:[90])
  alternate.usedPublishedPeer = true
  dual.record(alternate)
  precondition(!dual.admit(now:0.3))
  dual.record(alternate)
  precondition(dual.admit(now:0.4) && !dual.reachable && !dual.fresh)
  var drops = cold
  let disconnected = ProbeResult(errors:[.phase(.warmup,timeout:false)])
  drops.record(disconnected)
  precondition(!drops.admit(now:0.4))
  drops.record(disconnected)
  drops.record(disconnected)
  precondition(drops.admit(now:0.8) && drops.fresh)
  var mixed = cold
  let earlyEOF = ProbeResult(errors:[.phase(.earlyClose,timeout:false)])
  mixed.record(earlyEOF)
  mixed.record(disconnected)
  precondition(!mixed.admit(now:0.6) && mixed.warmupDrops == 2 && !mixed.reachable)
  mixed.record(earlyEOF)
  precondition(mixed.admit(now:0.7) && mixed.fresh && mixed.warmupDrops == 3)
  healthy.record(ProbeResult(samples:[80]))
  precondition(healthy.admit(now:0.5) && !healthy.fresh)
  for _ in 0..<3 { failed.record(ProbeResult(errors:[.phase(.connect,timeout:false)])) }
  precondition(failed.admit(now:0.5) && failed.fresh)
  precondition(cold.admit(now:1.7) && cold.fresh)
  precondition(cold.stalled && failed.stalled && !drops.stalled && !mixed.stalled && !healthy.stalled)
  cold.record(ProbeResult(samples:[120]))
  precondition(cold.admit(now:1.8) && cold.fresh && !cold.stalled)
  var traffic = NodeBench.Admission()
  let delayed = ProbeResult(samples:[140],elapsed:[2100])
  traffic.observeLoad(delayed)
  precondition(traffic.spacing == 0.045)
  traffic.observeLoad(earlyEOF)
  precondition(traffic.spacing == 0.09 && !traffic.fresh)
  traffic.observeLoad(ProbeResult(samples:[520],elapsed:[2800]))
  precondition(traffic.spacing == 0.045 && delayed.median == 140)
  mixed.observeLoad(ProbeResult(samples:[35],elapsed:[150]))
  precondition(mixed.spacing == 0.12)
  print("PASS · shared DNS admission, slow response, early failure and late success")
}
// With the first host saturated, the pool must still schedule the next host.
do {
  let rows: [Object] = (0..<52).map { i in
    ["name":"n\(i)", "type":"anytls", "server":i < 26 ? "a.invalid" : "b.invalid", "port":8000 + i]
  }
  let sub = Subscription(try JSONSerialization.data(withJSONObject:["proxies":rows]), info:nil)
  var sample = Plan()
  sample.feeds = provider.link
  sample.subscriptions = [provider.id:sub]
  let targets = sub.nodes(provider)
  let schedule = ProbeSchedule(targets, plan:sample)
  do {
    let testSchedule = ProbeSchedule(Array(targets.prefix(18)), plan:sample)
    let trials = ProbeSchedule.Pool(testSchedule, retry:false)
    let primaries = (0..<18).map { _ in trials.take()! }
    func candidate(_ index: Int, host:String = "backup.example") -> ProbeSchedule.Endpoint {
      .init(host:host, port:primaries[index].endpoint.port)
    }
    precondition(trials.trial(primaries[0], on:candidate(0,host:"a.invalid")) == nil)
    precondition(trials.trial(primaries[0], on:candidate(0,host:"127.0.0.1")) == nil)
    precondition(trials.trial(primaries[0], on:candidate(1)) == nil)
    let first = (0..<3).map { trials.trial(primaries[$0], on:candidate($0))! }
    precondition(first.allSatisfy { $0.alternate && $0.previous == nil })
    precondition(trials.trial(primaries[3], on:candidate(3)) == nil)
    trials.finish(first[0],result:ProbeResult(samples:[60]))
    precondition(trials.trial(primaries[3], on:candidate(3)) == nil)
    trials.finish(first[1],result:ProbeResult(samples:[65]))
    precondition(trials.trial(primaries[2], on:candidate(2)) == nil)
    let fourth = trials.trial(primaries[3], on:candidate(3))!
    trials.finish(first[2],result:ProbeResult(errors:[.timeout]))
    trials.finish(fourth,result:ProbeResult(errors:[.timeout]))
    precondition(trials.trial(primaries[4], on:candidate(4)) == nil)
    // Failure evidence is scoped to one original/alternate pair.
    let separate = trials.trial(primaries[4], on:candidate(4,host:"other.example"))!
    trials.finish(separate,result:ProbeResult(samples:[83]))
    for job in primaries { trials.finish(job,result:ProbeResult()) }
    precondition(trials.take() == nil)
    let small = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(7)),plan:sample), retry:false)
    precondition(small.trial(small.take()!, on:candidate(0)) == nil)
    let retry = ProbeSchedule.Pool(testSchedule, retry:true)
    precondition(retry.trial(retry.take()!, on:candidate(0)) == nil)
    print("PASS · stalled-gateway trials respect source, socket, port, identity and retry limits")
  }
  let pool = ProbeSchedule.Pool(schedule, retry:false)
  let jobs = (0..<NodeBench.concurrency).compactMap { _ in pool.take() }
  precondition(jobs.count == 36 && pool.take() == nil)
  precondition(jobs.filter { $0.1.host == "a.invalid" }.count == 18)
  precondition(zip(jobs,jobs.dropFirst()).allSatisfy { $1.start - $0.start >= 0.019 })
  pool.finish(jobs[4], result:ProbeResult())
  let replacement = pool.take()
  precondition(replacement?.1.host == jobs[4].1.host && replacement?.0.id != jobs[4].0.id)
  // When there are just four misses retain the existing paired checks.
  // A fifth miss opens the alternate path, sharing the worker and socket caps.
  let overlap = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(18)),plan:sample),retry:false)
  let originalJobs = (0..<18).map { _ in overlap.take()! }
  let down = ProbeResult(errors:[.phase(.connect,timeout:false)])
  do {
    let paired = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(18)), plan:sample),
                                    retry:false, allowPairs:true)
    let first = (0..<18).map { _ in paired.take()! }
    let alternate = ProbeSchedule.Endpoint(host:"alt.example",port:first[0].endpoint.port)
    paired.finish(first[0],result:down,alternate:alternate)
    paired.finish(first[1],result:down,alternate:.init(host:"alt.example",port:"9999"))
    for job in first[2..<11] { paired.finish(job,result:ProbeResult(samples:[120])) }
    precondition(paired.take() == nil)
    paired.finish(first[11],result:ProbeResult(samples:[98]))
    let other = paired.take()!, original = paired.take()!
    precondition(other.node == first[0].node && other.alternate && other.endpoint == alternate)
    precondition(original.node == first[0].node && original.paired && !original.alternate)
    precondition(original.previous == down && original.endpoint == first[0].endpoint)
    precondition(paired.take() == nil)
    paired.finish(original,result:down)
    paired.finish(other,result:ProbeResult(samples:[92]))
    for job in first.suffix(6) { paired.finish(job,result:ProbeResult(samples:[120])) }
    precondition(paired.take() == nil)
    print("PASS · advance one dial failure pair after a majority without duplicating or changing ports")
  }
  do {
    let paired = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(18)),plan:sample),
                                    retry:false,allowPairs:true)
    let jobs = (0..<18).map { _ in paired.take()! }
    let alternate = ProbeSchedule.Endpoint(host:"peer.example",port:jobs[0].endpoint.port)
    let timeout = ProbeResult(errors:[.phase(.warmup,timeout:true)])
    paired.finish(jobs[0],result:timeout,alternate:alternate)
    let verified = ProbeResult(samples:[90],gatewayChanged:true,usedPublishedPeer:true)
    for job in jobs[1...9] { paired.finish(job,result:verified) }
    precondition(paired.take() == nil)
    paired.finish(jobs[10],result:verified)
    let peer = paired.take()!, original = paired.take()!
    precondition(peer.endpoint == alternate && peer.alternate)
    precondition(original.node == jobs[0].node && original.paired && original.previous == timeout)
    paired.finish(peer,result:verified)
    paired.finish(original,result:timeout)
    for job in jobs.dropFirst(11) { paired.finish(job,result:verified) }
    precondition(paired.take() == nil)
    print("PASS · count authenticated peer results toward batch progress and overlap warmup timeout recovery")
  }
  for (i,job) in originalJobs.prefix(16).enumerated() {
    overlap.finish(job,result:down,alternate:.init(host:"alternate.example",port:String(i/2)))
    if i == 3 { precondition(overlap.take() == nil) }
    if i == 4 {
      let early = overlap.take()!
      precondition(early.alternate)
      overlap.finish(early,result:down)
    }
  }
  let spare = (0..<16).compactMap { _ in overlap.take() }
  precondition(spare.count == 8 && spare.allSatisfy { $0.alternate })
  precondition(Set(spare.map { $0.endpoint }).count == 8)
  for job in spare { overlap.finish(job,result:ProbeResult(samples:[42])) }
  let rest = (0..<16).compactMap { _ in overlap.take() }
  precondition(rest.count == 7 && Set((spare + rest).map { $0.node.id }).count == 15)
  for job in rest { overlap.finish(job,result:down) }
  for job in originalJobs.suffix(2) { overlap.finish(job,result:ProbeResult(samples:[100])) }
  precondition(overlap.take() == nil)
  precondition(ProbeFailure.phase(.warmup,timeout:true).retryVerified)
  precondition(ProbeFailure.phase(.measure,timeout:true).retryVerified)
  precondition(!ProbeFailure.phase(.connect,timeout:true).retryVerified)
  precondition(!ProbeFailure.phase(.earlyClose,timeout:false).retryVerified)
  var recentlySwitched = sub
  recentlySwitched.verifiedEndpoints = ["n0","n1"]
  recentlySwitched.retiredUntil["n0"] = 60
  let reset = ProbeFailure.phase(.earlyClose,timeout:false)
  precondition(recentlySwitched.retryCurrent("n0",after:reset,at:59))
  precondition(!recentlySwitched.retryCurrent("n0",after:reset,at:60))
  precondition(!recentlySwitched.retryCurrent("n1",after:reset,at:59))
  precondition(!recentlySwitched.retryCurrent("n0",after:.phase(.connect,timeout:true),at:59))
  let decoded = try JSONDecoder().decode(Subscription.self, from:JSONEncoder().encode(recentlySwitched))
  precondition(decoded.retiredUntil.isEmpty)
  // An isolated, recently verified host has no sibling to validate it.
  // Do not wait for all unrelated timeouts before its one permitted retry.
  for verified in [false,true] {
    var fixture = sample
    if verified { fixture.subscriptions?[provider.id] = recentlySwitched }
    let selected = [targets[0]] + Array(targets.suffix(4))
    let single = ProbeSchedule.Pool(ProbeSchedule(selected, plan:fixture),retry:false)
    let jobs = (0..<5).map { _ in single.take()! }
    let start = ProcessInfo.processInfo.systemUptime
    single.finish(jobs[0],result:ProbeResult(errors:[reset]),deferFailure:true)
    for job in jobs[1...2] { single.finish(job,result:ProbeResult(samples:[101])) }
    precondition(single.take() == nil)
    single.finish(jobs[3],result:ProbeResult(samples:[102]))
    if verified {
      let retry = single.take()!
      precondition(!retry.alternate && retry.node.id == targets[0].id && retry.start >= start + 0.8)
      single.finish(retry,result:ProbeResult(samples:[103]))
      precondition(single.remaining.isEmpty)
    }
    precondition(single.take() == nil)
  }
  let stalled = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(8)),plan:sample),retry:false)
  let stalledJobs = (0..<8).map { _ in stalled.take()! }
  for (i, job) in stalledJobs.prefix(6).enumerated() {
    stalled.finish(job,result:ProbeResult(errors:[.phase(.connect,timeout:true)]),
                   alternate:.init(host:"next.example",port:String(i)))
  }
  precondition(stalled.take() == nil)
  for job in stalledJobs.suffix(2) { stalled.finish(job,result:ProbeResult(samples:[90])) }
  precondition(stalled.take() == nil)
  // Slow primaries may verify three independent backups, and can expand
  // only when all three probes delivered real responses.
  let bounded = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(18)),plan:sample),retry:false)
  let work = (0..<18).map { _ in bounded.take()! }
  for job in work.prefix(3) { bounded.finish(job,result:ProbeResult(samples:[150])) }
  for (i,job) in work.dropFirst(3).prefix(7).enumerated() {
    bounded.finish(job,result:ProbeResult(errors:[.phase(.connect, timeout:true)]),
                   alternate:.init(host:"spare.example",port:String(i)))
  }
  let checks = (0..<3).map { _ in bounded.take()! }
  precondition(bounded.take() == nil)
  for check in checks.prefix(2) { bounded.finish(check,result:ProbeResult(samples:[95])) }
  precondition(bounded.take() == nil)
  bounded.finish(checks[2],result:ProbeResult(samples:[96]))
  precondition(bounded.take()?.alternate == true)

  do {
    // Validate both paths closing before the first byte. Keep the alternate
    // deadline, reject failures on a different phase, and cap the source.
    let checksPool = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(18)),plan:sample),retry:false)
    let workItems = (0..<18).map { _ in checksPool.take()! }
    let eofSample = ProbeResult(errors:[.phase(.earlyClose,timeout:false)])
    for (i,item) in workItems.prefix(7).enumerated() {
      checksPool.finish(item,result:eofSample,alternate:.init(host:"second.example",port:String(i)))
    }
    let beforeMajority = checksPool.take()!
    checksPool.finish(beforeMajority,result:eofSample)
    let now = ProcessInfo.processInfo.systemUptime + 6
    precondition(checksPool.recheck(beforeMajority,after:eofSample,deadline:now+3,now:now) == nil)
    for job in workItems.suffix(10) { checksPool.finish(job,result:ProbeResult(samples:[110])) }
    let backups = (0..<6).map { _ in checksPool.take()! }
    for (i,item) in backups.enumerated() {
      checksPool.finish(item,result:eofSample)
      precondition(checksPool.recheck(item,after:down,deadline:now+3,now:now) == nil)
      precondition(checksPool.recheck(item,after:eofSample,deadline:now+1,now:now) == nil)
      let check = checksPool.recheck(item,after:eofSample,deadline:now+3,now:now)
      precondition((check != nil) == (i < 4))
      if let check {
        precondition(!check.alternate && check.previous == eofSample && check.endpoint == schedule.endpoints[item.node.id])
        checksPool.finish(check,result:ProbeResult(samples:[73]))
        precondition(checksPool.recheck(item,after:eofSample,deadline:now+3,now:now) == nil)
      }
    }
    checksPool.finish(workItems[7],result:eofSample)
    precondition(checksPool.take() == nil)
    // A cluster of failures on host A must not delay host B's one missed
    // port or suppress its recheck when four other ports on B worked.
    let splitTargets = Array(targets.prefix(12) + targets.suffix(5))
    let split = ProbeSchedule.Pool(ProbeSchedule(splitTargets,plan:sample),retry:false)
    let scheduled = splitTargets.map { _ in split.take()! }
    let aJobs = scheduled.filter { $0.endpoint.host == "a.invalid" }
    let bJobs = scheduled.filter { $0.endpoint.host == "b.invalid" }
    for job in aJobs.prefix(4) {
      split.finish(job,result:eofSample,alternate:.init(host:"alt.invalid",port:job.endpoint.port))
    }
    for job in bJobs.prefix(4) { split.finish(job,result:ProbeResult(samples:[160])) }
    let mark = ProcessInfo.processInfo.systemUptime
    split.finish(bJobs[4],result:eofSample,alternate:.init(host:"alt.invalid",port:"9443"))
    let checkB = split.take()!
    precondition(checkB.node.id == bJobs[4].node.id && checkB.start >= mark + 0.8 && checkB.start < mark + 2)
    split.finish(checkB,result:eofSample)
    let originalB = split.recheck(checkB,after:eofSample,deadline:mark+4,now:mark+2)!
    precondition(originalB.endpoint == bJobs[4].endpoint)
    split.finish(originalB,result:ProbeResult(samples:[150]))
    let checkA = split.take()!
    precondition(checkA.start >= mark + 4.9)
    split.finish(checkA,result:eofSample)
    precondition(split.recheck(checkA,after:eofSample,deadline:mark+9,now:mark+6) == nil)
    print("PASS · transient double disconnect checks respect phase, health, deadline, endpoint and source limits")
  }
  // A fifth failure on the final worker must enter the separate batch,
  // where it has the same concurrency budget as any other backlog.
  let late = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(5)),plan:sample),retry:false)
  let last = (0..<5).map { _ in late.take()! }
  for (i,job) in last.enumerated() {
    late.finish(job,result:down,alternate:.init(host:"next.example",port:String(i)))
    precondition(late.take() == nil)
  }
  let delayedAlt = ProbeSchedule.Pool(ProbeSchedule(Array(targets.prefix(12)),plan:sample),retry:false)
  let underway = (0..<12).map { _ in delayedAlt.take()! }.prefix(6)
  let since = ProcessInfo.processInfo.systemUptime
  for (i,job) in underway.enumerated() {
    let error = ProbeResult(errors:[.phase(.earlyClose,timeout:false)])
    delayedAlt.finish(job,result:i<5 ? error : down,alternate:.init(host:"next.example",port:String(i)))
  }
  let immediate = delayedAlt.take()!
  precondition(immediate.previous?.errors.first?.earlyClose == false)
  precondition(immediate.node.id == underway.last!.node.id && immediate.start < since + 1)
  let postponed = (0..<5).map { _ in delayedAlt.take()! }
  precondition(postponed.allSatisfy { $0.alternate && $0.previous?.errors.first?.earlyClose == true && $0.start >= since + 5 })
  precondition(zip(postponed,postponed.dropFirst()).allSatisfy { $1.start - $0.start >= 0.044 })
  var window = ProbeSchedule.Pool.DisconnectWindow(first:10)
  precondition(window.sharedDeadline(since:13.9) == 15)
  precondition(window.sharedDeadline(since:15.2) == 16)
  for _ in 0..<7 { precondition(window.record(at:11) == nil) }
  precondition(window.record(at:12) == 15)
  precondition(window.record(at:16) == 16.8)
  let dns:Object = ["Status":0,"Answer":[
    ["name":"host.example.","type":5,"data":"edge.example."],
    ["name":"other.example.","type":1,"data":"1.2.3.4"],
    ["name":"edge.example.","type":1,"data":"198.18.1.1"],
    ["name":"EDGE.example.","type":1,"data":"8.8.8.8"],
    ["name":"edge.example.","type":1,"data":"8.8.8.8"]]]
  precondition(NodeGateways.addresses(dns,host:"host.example") == ["8.8.8.8"])
  precondition(NodeGateways.addresses(dns,host:"invalid.example").isEmpty)
  print("PASS · overlapping provider recovery and validated DNS answers")
  let retry = ProbeSchedule.Pool(schedule, retry:true)
  precondition((0..<13).compactMap { _ in retry.take() }.count == 12)
  var a = ProbeSchedule.RetryGroup(Array(targets.prefix(26)))
  var b = ProbeSchedule.RetryGroup(Array(targets.suffix(26)))
  precondition(a.testing.count == 2 && b.testing.count == 2)
  let reached = Set([a.testing[0].id])
  precondition(b.advance(successes:reached).count == 24 && b.testing.isEmpty)
  precondition(a.advance(successes:reached).isEmpty && a.testing.count == 10)
  precondition(a.advance(successes:reached).count == 14 && a.testing.isEmpty)
  let hosts = NodeGateways.previewHosts(schedule, progress:Progress(totalUnitCount:52)) { host in
    host == "a.invalid" ? ["1.1.1.1","1.1.1.1","8.8.8.8","127.0.0.1"] : ["198.18.1.1","10.0.0.1"]
  }
  precondition(hosts == ["a.invalid":["1.1.1.1","8.8.8.8"]])
  let small = ProbeSchedule(Array(targets.prefix(5)), plan:sample)
  let rolling = ProbeSchedule.Pool(small, retry:false)
  let first = (0..<5).map { _ in rolling.take()! }
  rolling.finish(first[0],result:ProbeResult(errors:[.timeout]),deferFailure:true)
  for job in first[1...2] { rolling.finish(job,result:ProbeResult(samples:[100])) }
  precondition(rolling.take() == nil)
  rolling.finish(first[3],result:ProbeResult(samples:[100]))
  let early = rolling.take()!
  precondition(early.node.id == first[0].node.id && early.previous?.errors == [.timeout])
  rolling.finish(early,result:ProbeResult(errors:[.timeout]))
  precondition(rolling.take() == nil && rolling.remaining.isEmpty)
  let delayed = ProbeSchedule.Pool(small, retry:false)
  let group = (0..<5).map { _ in delayed.take()! }
  let before = ProcessInfo.processInfo.systemUptime
  delayed.finish(group[0],result:ProbeResult(errors:[.phase(.earlyClose,timeout:false)]),deferFailure:true)
  for job in group.dropFirst() { delayed.finish(job,result:ProbeResult(samples:[100])) }
  let retryJob = delayed.take()!
  precondition(retryJob.start >= before + 0.8 && retryJob.previous?.errors.first?.earlyClose == true)
  delayed.finish(retryJob,result:ProbeResult(errors:[.phase(.earlyClose,timeout:false)]))
  precondition(delayed.take() == nil && delayed.remaining.isEmpty)
  // A healthy majority on one host must never unlock a flood of retries
  // on the other. Model four down ports and five working ones.
  let split = ProbeSchedule(Array(targets.prefix(4)) + Array(targets.suffix(5)), plan:sample)
  let partial = ProbeSchedule.Pool(split, retry:false)
  let launched = (0..<9).map { _ in partial.take()! }
  for job in launched {
    let down = job.endpoint.host == "a.invalid"
    partial.finish(job, result:down ? ProbeResult(errors:[.timeout]) : ProbeResult(samples:[50]),
                   deferFailure:down)
  }
  precondition(partial.take() == nil && partial.remaining.count == 4)
  print("PASS · independent ports, shared host limits and work-conserving scheduling")
}
if CommandLine.arguments.count == 2 {
  try NodeAPI.preview(plan, core: core) { api, nodes in
    precondition(nodes.count == 2)
    guard let row = nodes.first(where: {$0.id == plan.chosen}) else { fatalError("missing node") }
    try api.choose(row.id)
    let sample = api.probe(row, rounds: 1, progress: Progress(totalUnitCount: 1), url: "http://127.0.0.1:1/ping")
    let ms = sample.median
    precondition(sample.elapsed.count == 1 && sample.elapsed[0] >= 450)
    precondition(sample.detail.contains("往返实测") && sample.detail.contains("测速总耗时"))
    precondition(ms >= 20 && ms < 350)
    let fresh = try api.items(plan.sources)
    precondition(fresh.first(where: { $0.id == row.id })?.delay == ms)
    print("PASS · real local proxy, escaped node names, switch and delay", ms)
    let phases: [String: ProbePhase] = ["close": .closed, "drop": .measure, "bad-warmup": .status, "bad-result": .status]
    for (path, phase) in phases {
      let failed = api.probe(row, rounds: 1, progress: Progress(totalUnitCount: 1),
        url: "http://127.0.0.1:1/" + path)
      precondition(failed.samples.isEmpty && failed.elapsed.isEmpty && failed.errors == [.phase(phase, timeout: false)], path)
      let history = try api.items(plan.sources)
      precondition(history.first(where: { $0.id == row.id })?.delay == 0, path)
    }
    let early = api.probe(row, rounds: 1, progress: Progress(totalUnitCount: 1),
      url: "https://127.0.0.1:443/ping")
    precondition(early.samples.isEmpty && early.errors == [.phase(.earlyClose, timeout:false)])
    print("PASS · distinguish TLS EOF before first byte from HTTP close, dropped reuse and non-204")
  }
  var demo = Plan()
  demo.feeds = provider.link
  let entries: [Object] = (0..<4).map {
    ["type":"http", "name":"server-\($0)", "server":"127.0.0.1", "port":Int(server)!]
  }
  var fixture = Subscription(try JSONSerialization.data(withJSONObject:["proxies":entries]), info:nil)
  let targets = fixture.nodes(provider)
  fixture.optimizedServers = ["server-2":"example.invalid", "server-3":"EXAMPLE.invalid"]
  demo.subscriptions = [provider.id:fixture]
  let schedule = ProbeSchedule(targets, plan:demo)
  precondition(schedule.groups.map(\.count) == [2,2])
  precondition(schedule.interleaved.map(\.name) == ["server-0","server-2","server-1","server-3"])
  fixture.optimizedServers = nil
  demo.subscriptions = [provider.id:fixture]
  try NodeAPI.preview(demo, core:core) { api, _ in
    func simulate(_ path:String, rounds:Int = 1, cancel:Bool = false) throws -> [ProbeResult] {
      let queue = OperationQueue()
      queue.maxConcurrentOperationCount = 4
      let progress = Progress(totalUnitCount:4)
      let bench = NodeBench(queue:queue, progress:progress, rounds:rounds, core:core, url:"http://127.0.0.1:1/" + path)
      var results = [ProbeResult]()
      let lock = NSLock()
      let changes = try bench.run(targets, plan:demo, live:api.dir, retesting:{ n in
        precondition(n == 4)
        if cancel { progress.cancel() }
      }) { _, sample in
        lock.lock()
        results.append(sample)
        lock.unlock()
      }
      precondition(changes.isEmpty && queue.maxConcurrentOperationCount == 4 && results.count == (cancel ? 0 : 4))
      return results
    }
    let restored = try simulate("temporary")
    precondition(restored.allSatisfy { $0.median > 0 && $0.firstFailure == .phase(.closed, timeout:false) && $0.detail.contains("首测") })
    let outage = try simulate("outage")
    precondition(outage.filter { $0.firstFailure != nil }.count == 2 && outage.allSatisfy { $0.samples.isEmpty })
    let stability = try simulate("stability", rounds:3)
    precondition(stability.allSatisfy { $0.errors.count == 3 && $0.firstFailure == nil })
    let invalid = try simulate("bad-result")
    precondition(invalid.allSatisfy { $0.errors == [.phase(.status, timeout:false)] && $0.firstFailure == nil })
    _ = try simulate("cancel", cancel:true)
    var parallelPlan = demo
    // Use a single local server for both routes. After two initial failures
    // both paths recover. The original must win, with no provider reload.
    parallelPlan.subscriptions?[provider.id]?.optimizedServers = ["server-0":"127.0.0.1","server-1":"127.0.0.1"]
    let pair = NodeBench(queue:OperationQueue(), progress:Progress(totalUnitCount:2), rounds:1, core:core,
                         url:"http://127.0.0.1:1/paired")
    var count = 0
    let updates = try pair.run(Array(targets.prefix(2)),plan:parallelPlan,live:api.dir) { _, sample in
      precondition(sample.firstFailure == .phase(.closed,timeout:false) && sample.median > 0 && sample.originalFailures == 0)
      count += 1
    }
    precondition(count == 2 && updates.isEmpty)
    print("PASS · host scheduling, recovery, sustained outage, stability, response validation and cancellation")
  }
}
try plan.replaceSource(manual, with:nil, manual:true)
precondition(plan.chosen == nil && plan.subscriptions?[manual.id] == nil)
plan.disabledSources = [provider.id]
precondition(!plan.hasNodes)

// A second client format may supply a different host, never different credentials.
let pin = String(repeating: "a", count: 64)
func pinnedNode(_ server: String, _ port: Int, _ fingerprint: String) -> Subscription {
  let yaml = """
  proxies:
    - {name: test, type: anytls, server: \(server), port: \(port), password: token, sni: local.test, fingerprint: \(fingerprint), alpn: [h2], client-fingerprint: chrome}
  """
  return try! Subscription(Data(yaml.utf8), info: quota).normalized(core: core)
}
let initial = pinnedNode("a.invalid", 1234, pin)
var cached = initial
cached.compatibility = true
cached.clientFormat = FeedFormat.meta.rawValue
precondition(cached.needsFormatUpgrade)
let second = try Subscription(Data("anytls://token@b.invalid:1234?sni=local.test&hpkp=\(pin)&insecure=1#test".utf8), info:nil).normalized(core: core)
cached.attachAlternates(from: second)
precondition(!cached.needsFormatUpgrade && cached.alternateServers?["test"] == "b.invalid")
var formats = [String]()
let merged = try Subscription.retrieve(provider, download: { _, agent in
  formats.append(agent)
  if agent == FeedFormat.standard.agent { return empty }
  if agent == FeedFormat.meta.agent { return initial }
  precondition(agent == FeedFormat.rocket.agent)
  return second
}, core: core)
precondition(formats.count == 3 && merged.alternateServers?["test"] == "b.invalid")
precondition(merged.nodes(provider).count == 1 && merged.remaining == 724)
var forcedMeta = provider
forcedMeta.preferred = .meta
let exact = try Subscription.retrieve(forcedMeta, download: { _, agent in
  precondition(agent == FeedFormat.meta.agent)
  return initial
}, core: core)
precondition(exact.alternateServers == nil && !exact.needsFormatUpgrade)
let optionalFailure = try Subscription.retrieve(provider, download: { _, agent in
  if agent == FeedFormat.standard.agent { return empty }
  if agent == FeedFormat.meta.agent { return initial }
  throw Problem("offline")
}, core: core)
precondition(optionalFailure.nodes(provider).count == 1 && !optionalFailure.needsFormatUpgrade)
for link in ["anytls://other@b.invalid:1234?sni=local.test&hpkp=\(pin)#test",
             "anytls://token@b.invalid:1234?sni=other.test&hpkp=\(pin)#test",
             "anytls://token@b.invalid:1234?sni=local.test&hpkp=\(pin)#different"] {
  var mismatch = initial
  mismatch.attachAlternates(from: try Subscription(Data(link.utf8), info: nil).normalized(core: core))
  precondition(mismatch.alternateServers?.isEmpty == true)
}
let swapped = try cached.swapping(["test"])
let configRows = (try JSONSerialization.jsonObject(with: swapped.content) as! Object)["proxies"] as! [Object]
precondition(configRows[0]["server"] as? String == "b.invalid" && configRows[0]["skip-cert-verify"] == nil)
precondition(configRows[0]["client-fingerprint"] as? String == "chrome" && swapped.remaining == 724)
cached.keepVerifiedServers(from: swapped)
precondition(cached.content == swapped.content)
for invalid in [pinnedNode("z.invalid", 1235, pin), pinnedNode("z.invalid", 1234, String(repeating:"b", count:64))] {
  cached.attachAlternates(from: invalid)
  precondition(cached.alternateServers?.isEmpty == true)
}
let result = ProbeResult(samples: [402, 30, 47], errors: [])
precondition(result.median == 47 && result.attempts == 3)
precondition(ProbeResult(samples: [32, 60], errors:[.timeout]).median == 46)
precondition(ProbeResult(samples: [], errors:[.connection]).median == 0)
precondition(settings["tcp-concurrent"] as? Bool == true)
print("PASS · pinned AnyTLS identity, endpoint retention, median and partial failure")
if CommandLine.arguments.count == 3 {
  var test = Plan()
  test.feeds = provider.link
  let entries: [Object] = (1...2).map {
    ["name":"local-\($0)", "type":"trojan", "server":"127.0.0.1", "port":Int(server)!,
     "sni":"local.test", "password":"test", "fingerprint":CommandLine.arguments[2]]
  }
  let sub = Subscription(try JSONSerialization.data(withJSONObject:["proxies":entries]), info:nil)
  test.subscriptions = [provider.id:sub]
  let bench = NodeBench(queue:OperationQueue(), progress:Progress(totalUnitCount:2), rounds:1,
                        core:core, url:"https://127.0.0.1:443/ping")
  let count = Progress(totalUnitCount:2)
  let lock = NSLock()
  _ = try bench.run(sub.nodes(provider), plan:test, live:nil) { _, result in
    precondition(result.firstFailure == .phase(.earlyClose,timeout:false))
    precondition(result.samples.isEmpty && result.errors == [.phase(.warmup,timeout:false)])
    lock.lock()
    count.completedUnitCount += 1
    lock.unlock()
  }
  precondition(count.completedUnitCount == 2)
  print("PASS · Trojan batch, combined retry only after zero-byte EOF, subsequent TLS alert stays a failure")
}
if CommandLine.arguments.count == 4 {
  let port = Int(CommandLine.arguments[1])!
  let digest = CommandLine.arguments[2]
  let url = "http://127.0.0.1:" + CommandLine.arguments[3] + "/ping"
  var broken = pinnedNode("127.0.0.2", port, digest)
  broken.attachAlternates(from: pinnedNode("127.0.0.1", port, digest))
  var example = Plan()
  example.feeds = provider.link
  example.subscriptions = [provider.id: broken]
  let rows = broken.nodes(provider)
  let bench = NodeBench(queue: OperationQueue(), progress: Progress(totalUnitCount: 1), rounds: 3, core: core, url: url)
  try NodeAPI.preview(example, core: core) { api, _ in
    try api.choose(rows[0].id)
    let updates = try bench.run(rows, plan: example, live: api.dir) { _, result in
      precondition(result.samples.count == 3 && result.median > 0)
    }
    precondition(updates[provider.id]?.alternateServers?["test"] == "127.0.0.2")
    let selection = try api.request("/proxies/Nodes")
    precondition(selection["now"] as? String == rows[0].id)
    let liveDelay = try api.delay(rows[0], url: url)
    precondition(liveDelay > 0)
  }
  // Simulate a whole batch of stale pinned AnyTLS servers. Validate the
  // alternate on the first action, without re-dialing the broken addresses.
  var copies = [Object]()
  for i in 0..<8 {
    var row = broken.entries[0]
    row["name"] = "test-\(i)"
    copies.append(row)
  }
  var batch = Subscription(try JSONSerialization.data(withJSONObject:["proxies":copies]), info:nil)
  batch.alternateServers = Dictionary(uniqueKeysWithValues: (0..<8).map{ ("test-\($0)", "127.0.0.1") })
  example.subscriptions = [provider.id:batch]
  let quickBench = NodeBench(queue:OperationQueue(), progress:Progress(totalUnitCount:8), rounds:1, core:core, url:url)
  let updates = try quickBench.run(batch.nodes(provider),plan:example,live:nil,
    retesting:{ _ in fatalError("unnecessary retry") },retrying:{ precondition($0 == 8) }) { _, result in
    precondition(result.median > 0 && result.originalFailures == 1 && result.firstFailure == nil)
  }
  precondition(updates[provider.id]?.alternateServers?.values.filter { $0 == "127.0.0.2" }.count == 8)
  let pair = Array(batch.nodes(provider).prefix(2))
  let pairedUpdates = try quickBench.run(pair, plan:example, live:nil, retrying:{ precondition($0 == 2) }) { _, result in
    precondition(result.median > 0 && result.originalFailures == 2 && result.firstFailure?.duringConnect == true)
  }
  precondition(pairedUpdates[provider.id]?.alternateServers?.values.filter { $0 == "127.0.0.2" }.count == 2)
  // Both endpoints reach the local server but reject its certificate.
  // No dependency on how the machine routes unused loopback aliases.
  for i in copies.indices {
    copies[i]["server"] = "127.0.0.1"
    copies[i]["fingerprint"] = pin
  }
  batch = Subscription(try JSONSerialization.data(withJSONObject:["proxies":copies]), info:nil)
  batch.alternateServers = Dictionary(uniqueKeysWithValues: (0..<8).map{ ("test-\($0)", "localhost") })
  example.subscriptions = [provider.id:batch]
  var failedBackups = Set<String>()
  let none = try quickBench.run(batch.nodes(provider), plan:example, live:nil) { node, result in
    precondition(result.samples.isEmpty && result.fallbackFailed && result.fallbackError != nil)
    precondition(failedBackups.insert(node.id).inserted)
  }
  precondition(none.isEmpty && failedBackups.count == 8)
  print("PASS · cold AnyTLS batch uses only validated fallback with the original pin")
  example.subscriptions = [provider.id: pinnedNode("127.0.0.1", port, pin)]
  try NodeAPI.preview(example, core: core) { api, _ in
    let bad = api.probe(rows[0], rounds: 1, progress: Progress(totalUnitCount: 1), url: url)
    precondition(bad.errors == [.phase(.connect, timeout: false)] && bad.samples.isEmpty)
  }
  var manualPlan = Plan()
  manualPlan.manual = "anytls://token@127.0.0.1:\(port)?sni=local.test&hpkp=\(digest)#test"
  let manualTarget = manualPlan.sources[0]
  var optimized = pinnedNode("127.0.0.1", port, digest)
  optimized.optimizedServers = ["test": "127.0.0.2"]
  manualPlan.subscriptions = [manualTarget.id: optimized]
  let repaired = try bench.run(optimized.nodes(manualTarget), plan: manualPlan, live: nil) { _, result in
    precondition(result.samples.count == 3 && result.originalFailures == 3)
  }
  precondition(repaired[manualTarget.id]?.failedGateways == ["test"])
  print("PASS · manual node failed-optimization recovery via isolated preview")
  print("PASS · local AnyTLS handshake, three probes, live repair, selection and invalid certificate rejection")
}

// Official IEPL mapping must be scoped to the original subscription and account.
func ieplFixture(_ host: String, secret: String = "example", port: Int = 10443,
                 sni: String = "tls.example", name: String = "Test-IEPL 01") throws -> Subscription {
  let fixture = """
  proxies:
    - {name: "\(name)", type: trojan, server: \(host), port: \(port), sni: \(sni), password: \(secret), skip-cert-verify: true, udp: true}
  rules: [MATCH,DIRECT]
  """
  return try Subscription(Data(fixture.utf8), info: quota).normalized(core: core)
}
// The secondary response comes only from the same subscription URL. Keep
// authentication, transport, and certificate policy exactly as configured.
do {
  func document(_ rows: [Object]) throws -> Subscription {
    Subscription(try JSONSerialization.data(withJSONObject:["proxies":rows]), info:nil)
  }
  let name = "Example"
  let row: Object = ["type":"trojan","name":name,"server":"first.example","port":443,
    "password":"test","sni":"service.example","skip-cert-verify":false,"udp":true]
  do {
    let rows: [Object] = (0..<14).map { i in
      var item = row
      item["name"] = "test-\(i)"
      item["port"] = 5000 + i
      if i == 13 { item["network"] = "ws" }
      return item
    }
    var primary = try document(rows)
    var other: [Object] = rows.map { item in
      var entry = item
      entry["server"] = "second.example"
      return entry
    }
    other[8]["port"] = 9000
    other[9]["password"] = "wrong"
    other[10]["skip-cert-verify"] = true
    primary.attachEndpoints(from:try document(other))
    primary = try primary.swapping(["test-11"])
    primary.optimizedServers = ["test-12":"override.example"]
    let nodes = primary.nodes(provider)
    var plan = Plan()
    plan.subscriptions = [provider.id:primary]
    let pairs = Subscription.probePairs(nodes,plan:plan)
    precondition(pairs.count == 9)
    for i in 0..<8 {
      precondition(pairs[nodes[i].id] == ["first.example:\(5000+i)", "second.example:\(5000+i)"])
    }
    precondition(pairs[nodes[8].id] == ["first.example:5008", "second.example:9000"])
    precondition(Subscription.probePairs(Array(nodes.prefix(7)),plan:plan).isEmpty)
    precondition(Subscription.probePairs(Array(nodes.suffix(8)),plan:plan).isEmpty)
    precondition(Subscription.probePairs(nodes,plan:Plan()).isEmpty)
    print("PASS · published dial peers respect source, port, authentication, transport and overrides")
  }
  var second = row
  second["server"] = "second.example"
  second["port"] = "10443"
  second["client-fingerprint"] = "chrome"
  var agents = [String]()
  let combined = try Subscription.retrieve(provider, download: { link, agent in
    precondition(link == provider.link)
    agents.append(agent)
    return try document([agent == FeedFormat.standard.agent ? row : second])
  }, core:core)
  precondition(agents == [FeedFormat.standard.agent, FeedFormat.mihomo.agent])
  precondition(combined.quickRetryNames == [name] && combined.verifiedEndpoints == nil)
  let switched = try combined.swapping([name])
  let chosen = switched.entries.first!
  precondition(chosen["port"] as? Int == 10443 && chosen["server"] as? String == "second.example")
  precondition(chosen["client-fingerprint"] == nil && chosen["skip-cert-verify"] as? Bool == false)
  precondition(switched.publishedEndpoints?[name]?.port == 443)
  let saved = try JSONDecoder().decode(Subscription.self,from:JSONEncoder().encode(switched))
  var next = combined
  next.keepVerifiedServers(from:saved)
  precondition(next.entries.first!["port"] as? Int == 10443)
  var layered = next
  layered.optimizedServers = [name:"cached.example"]
  let restored = try layered.restoringEndpoints()
  precondition(restored.verifiedEndpoints == nil && restored.optimizedServers == nil)
  precondition(restored.entries.first!["server"] as? String == "first.example")
  let back = try next.swapping([name])
  precondition(back.verifiedEndpoints == nil)
  precondition(back.entries.first!["server"] as? String == "first.example")
  precondition(back.entries.first!["port"] as? Int == 443)
  for (field,bad) in ["server":"127.0.0.1", "password":"changed", "port":"0",
    "name":"unrelated", "sni":"elsewhere.example", "network":"ws", "type":"anytls",
    "skip-cert-verify":true, "udp":false] as Object {
    var invalid = second
    invalid[field] = bad
    var check = combined
    check.attachEndpoints(from:try document([invalid]))
    precondition(check.quickRetryNames.isEmpty, field)
    check.keepVerifiedServers(from:saved)
    precondition(check.entries.first!["port"] as? Int == 443)
  }
  var check = combined
  var omitted = second
  omitted["skip-cert-verify"] = nil
  check.attachEndpoints(from:try document([omitted]))
  precondition(check.quickRetryNames == [name])
  var strictDefault = row
  strictDefault["skip-cert-verify"] = nil
  var defaultCheck = try document([strictDefault])
  defaultCheck.attachEndpoints(from:try document([second]))
  let verified = try defaultCheck.swapping([name])
  precondition(verified.entries.first!["skip-cert-verify"] == nil)
  omitted["skip-cert-verify"] = true
  defaultCheck.attachEndpoints(from:try document([omitted]))
  precondition(defaultCheck.quickRetryNames.isEmpty)
  check.attachEndpoints(from:try document([second,second]))
  precondition(check.quickRetryNames.isEmpty)
  let optional = try Subscription.retrieve(provider, download:{ _, agent in
    guard agent == FeedFormat.standard.agent else { throw Problem("unavailable") }
    return try document([row])
  },core:core)
  precondition(optional.issue == nil && optional.quickRetryNames.isEmpty && optional.entries.count == 1)
  var forced = provider
  forced.preferred = .meta
  let explicit = try Subscription.retrieve(forced, download:{ _, agent in
    precondition(agent == FeedFormat.meta.agent)
    return try document([row])
  },core:core)
  precondition(explicit.publishedEndpoints == nil)
  print("PASS · same-source host and port pairing, eligibility, renewal, persistence and rollback")
}
var original = try ieplFixture("public.example")
let official = try ieplFixture("managed.example")
let mapping = try NodeGateways.match(provider, subscription: original, candidate: official)
let matchedName = "Test-IEPL 01"
precondition(mapping.applicable(to: original)[matchedName] == "managed.example")
for mismatch in try [ieplFixture("other.example", secret: "wrong"), ieplFixture("other.example", sni: "other.example"),
                     ieplFixture("other.example", port: 443), ieplFixture("other.example", name: "Test-IEPL 02"),
                     ieplFixture("127.0.0.1"), ieplFixture("example.local")] {
  precondition((try? NodeGateways.match(provider, subscription: original, candidate: mismatch)) == nil)
}
let ieplKey = SymmetricKey(size: .bits256)
let encrypted = try mapping.sealed(key: ieplKey)
let restoredMap = try NodeGateways.open(encrypted, key: ieplKey, source: provider.id)
precondition(restoredMap.hosts == mapping.hosts)
precondition((try? NodeGateways.open(encrypted, key: ieplKey, source: other.id)) == nil)
var tampered = encrypted
tampered[tampered.startIndex] ^= 1
precondition((try? NodeGateways.open(tampered, key: ieplKey, source: provider.id)) == nil)
let baseline = original.content
original.optimizedServers = mapping.applicable(to: original)
let rendered = try original.providerContent()
let root = try JSONSerialization.jsonObject(with: rendered) as! Object
let mapped = (root["proxies"] as! [Object])[0]
precondition(mapped["server"] as? String == "managed.example" && mapped["skip-cert-verify"] as? Bool == false)
precondition(mapped["sni"] as? String == "tls.example" && mapped["port"] as? Int == 10443 && mapped["udp"] as? Bool == true)
precondition(root["rules"] == nil && original.content == baseline)
let fallbackEntry = try original.swapping([matchedName])
let fallbackBytes = try fallbackEntry.providerContent()
precondition(fallbackBytes == baseline && fallbackEntry.failedGateways == [matchedName])
let savedOriginal = try JSONDecoder().decode(Subscription.self, from: JSONEncoder().encode(original))
precondition(savedOriginal.optimizedServers == nil && savedOriginal.content == baseline)
print("PASS · IEPL account isolation, strict TLS, encrypted cache, original server fallback")

let unlabeled = try ieplFixture("main.example", name: "Anywhere")
let general = try ieplFixture("fast.example", name: "Anywhere")
let plainMap = try NodeGateways.match(other, subscription: unlabeled, candidate: general)
precondition(plainMap.applicable(to: unlabeled)["Anywhere"] == "fast.example")
let pinnedMap = try NodeGateways.match(provider, subscription: initial, candidate: second)
precondition(pinnedMap.applicable(to: initial)["test"] == "b.invalid")
precondition(pinnedMap.applicable(to: pinnedNode("other.invalid", 1234, String(repeating: "b",count: 64))).isEmpty)
var manualSub = initial
manualSub.optimizedServers = pinnedMap.applicable(to: initial)
let realNode = try JSONSerialization.jsonObject(with: manualSub.providerContent()) as! Object
let realEntry = (realNode["proxies"] as! [Object])[0]
precondition(realEntry["fingerprint"] as? String == pin && realEntry["skip-cert-verify"] as? Bool == false)
precondition(realEntry["server"] as? String == "b.invalid")
let altLink = "anytls://token@other.invalid:1234?sni=local.test&hpkp=\(pin)#another"
let manualSource = NodeSource(link:"anytls://token@a.invalid:1234?sni=local.test&hpkp=\(pin)#test", manual:true,index:0)
let progress = Progress(totalUnitCount: 1)
let linked = try GatewayInput.share(altLink).candidates(for:manualSource,subscription:initial,core:core,progress:progress)
precondition(linked.count == 1 && linked[0].applicable(to: initial)["test"] == "other.invalid")
manualSub.alternateServers = ["test":"old.invalid"]
let clean = try manualSub.swapping(["test"])
precondition(clean.content == initial.content && clean.optimizedServers?.isEmpty == true)
let dnsMaps = try NodeGateways.resolved(manualSource, subscription:initial,progress:progress) { h in
  precondition(h == "a.invalid")
  return ["127.0.0.1","10.0.0.2","198.18.0.1","192.168.1.1","1.1.1.1","1.1.1.1","8.8.8.8","9.9.9.9"]
}
precondition(dnsMaps.count == 2 && dnsMaps[0].applicable(to:initial)["test"] == "1.1.1.1")
var expired = dnsMaps[0]
expired.expires = expired.hosts.mapValues { _ in Date.distantPast }
precondition(expired.applicable(to:initial).isEmpty)
let stable = ProbeResult(samples: [90,94,95])
precondition(NodeGateways.improves(stable, over: ProbeResult(samples:[190,204,200])))
precondition(!NodeGateways.improves(stable, over: ProbeResult(samples:[92,98,99])))
precondition(!NodeGateways.improves(ProbeResult(samples:[20,21],errors:[.timeout]), over: stable))
precondition(!NodeGateways.improves(stable, over: ProbeResult(samples:[220,211],errors:[.service])))
precondition(!NodeGateways.improves(ProbeResult(samples:[9],errors:[.timeout,.timeout]), over: ProbeResult(errors:[.timeout,.timeout,.timeout])))
var notices = try ieplFixture("main.example", name:"发布页: www.example.com")
notices.removeNotices()
precondition(notices.nodes(provider).isEmpty && notices.skipped == 1)
progress.cancel()
precondition((try? NodeGateways.resolved(manualSource,subscription:initial,progress:progress)) == nil)
print("PASS · generic gateway matching, pinned identity, manual URI, DNS filtering, expiry, ranking, rollback and cancellation")

let actual = ProbeResult(samples: [240, 238, 800], elapsed: [620, 610, 1210])
precondition(DelayDisplay.label(for: actual.median) == "240 ms")
precondition(DelayDisplay.label(for: 0) == "失败")
precondition(actual.detail.contains("620 ms") && actual.detail.contains("240、238、800"))
precondition(actual.median == 240 && actual.samples == [240, 238, 800])
precondition(!ProbeResult(errors: [.timeout]).detail.contains("≈"))
precondition(!NodeGateways.improves(actual, over: ProbeResult(samples: [244, 245, 250])))
print("PASS · measured delay, raw scoring, elapsed time and failed samples")

let reviewTime = Date(timeIntervalSince1970: 1700000000)
let recent = NodeGateways.Review(at: reviewTime, median: 90, failed: false)
let freshFailure = NodeGateways.Review(at: reviewTime, median: 0, failed: true)
let slow = ProbeResult(samples:[420])
let outage = ProbeResult(errors:[.timeout])
precondition(NodeGateways.priority(stable, current:nil, previous:nil) == 0)
precondition(NodeGateways.priority(slow, current:nil, previous:recent, now:reviewTime) == 0)
precondition(NodeGateways.priority(outage, current:nil, previous:recent, now:reviewTime) == 4)
precondition(NodeGateways.priority(outage, current:nil, previous:freshFailure, now:reviewTime) == 0)
precondition(NodeGateways.priority(outage, current:nil, previous:freshFailure, now:reviewTime.addingTimeInterval(901)) == 4)
precondition(NodeGateways.priority(ProbeResult(errors:[.service]), current:"1.1.1.1", previous:nil) == 0)
precondition(NodeGateways.priority(ProbeResult(samples:[160]), current:nil, previous:recent, now:reviewTime.addingTimeInterval(21601)) == 3)
precondition(NodeGateways.priority(stable, current:"1.1.1.1", previous:nil) == 2)
precondition(NodeGateways.budget == 4)
var rotated = general
rotated.retainPublishedAlternatives(other, from:unlabeled)
precondition(rotated.alternateServers?["Anywhere"] == "main.example" && rotated.quickRetryNames.isEmpty)
var unrelated = try ieplFixture("new.example",secret:"unrelated",name:"Anywhere")
unrelated.retainPublishedAlternatives(other, from:unlabeled)
precondition(unrelated.alternateServers == nil)
var lookups = [String]()
let discovered = try NodeGateways.discover(other,subscription:rotated,progress:Progress(totalUnitCount:1)) { name in
  lookups.append(name)
  return ["10.0.0.1","127.0.0.1","1.1.1.1","1.1.1.1","8.8.8.8"]
}
precondition(discovered.count == 2 && Set(lookups) == ["fast.example","main.example"])
precondition(discovered.map{$0.applicable(to:rotated)["Anywhere"]} == ["main.example","1.1.1.1"])
rotated.optimizedServers = ["Anywhere":"1.1.1.1"]
let freshIPs = try NodeGateways.discover(other,subscription:rotated,progress:Progress(totalUnitCount:1)) { _ in
  ["1.1.1.1","8.8.8.8","9.9.9.9"]
}
precondition(freshIPs.count == 1 && freshIPs.first?.applicable(to:rotated)["Anywhere"] == "8.8.8.8")
let skippedIPs = try NodeGateways.discover(other,subscription:rotated,names:["untested"],progress:Progress(totalUnitCount:1)) { _ in fatalError() }
precondition(skippedIPs.isEmpty)
precondition((try? NodeGateways.discover(other,subscription:rotated,progress:progress)) == nil)
var checked = plainMap
checked.reviews = checked.hosts.mapValues { _ in recent }
let roundtrip = try NodeGateways.open(checked.sealed(key:ieplKey),key:ieplKey,source:other.id)
precondition(roundtrip.reviews?.values.first?.median == 90 && restoredMap.reviews == nil)
print("PASS · bounded discovery, public address filtering, identity, expiry, retry cooldown, encrypted reviews")

// A review without usable alternatives must not start a core or touch the network.
let noOptions = try NodeGateways.optimize(other, subscription: unlabeled, candidates: [],
  core: URL(fileURLWithPath:"/nonexistent"), queue:OperationQueue(),progress:Progress(totalUnitCount:1),
  automatic:["Anywhere":slow])
precondition(noOptions.winners.isEmpty && noOptions.map.hosts.isEmpty)
precondition(noOptions.map.reviews?.values.first?.median == 420)
let cancelledReview = try? NodeGateways.optimize(other, subscription: unlabeled, candidates: [plainMap],
  core:URL(fileURLWithPath:"/nonexistent"),queue:OperationQueue(),progress:progress,automatic:["Anywhere":slow])
precondition(cancelledReview == nil)
let reloadedSub = try JSONDecoder().decode(Subscription.self, from:JSONEncoder().encode(rotated))
precondition(reloadedSub.gatewayMap == nil && reloadedSub.optimizedServers == nil)
print("PASS · no-candidate and cancelled reviews use no network")

let fallbackCandidates = try NodeGateways.discover(other,subscription:rotated,progress:Progress(totalUnitCount:1),failedFallbacks:["Anywhere"]) { _ in ["1.1.1.1","8.8.8.8"] }
precondition(fallbackCandidates.map{$0.applicable(to:rotated)["Anywhere"]} == ["main.example","8.8.8.8"])
let legacyFormat = try JSONDecoder().decode(FeedFormat.self, from: JSONEncoder().encode("Shadowrocket"))
precondition(legacyFormat == .rocket && legacyFormat.rawValue == "分享链接")
precondition(NodeGateways.file(provider).lastPathComponent.hasPrefix("gateways-v2-"))
print("PASS · isolated gateway cache and legacy subscription preference migration")

// User data must never be treated as a localized template or changed on disk.
UserDefaults.standard.register(defaults: [AppLanguage.key: "en"])
precondition(AppLanguage.preferred == .english)
precondition(L("收起 %@", "demo %s 香港") == "Collapse demo %s 香港")
precondition(serverCount(1) == "1 server" && serverCount(2) == "2 servers")
precondition(legacyFormat.title == "Share link" && legacyFormat.rawValue == "分享链接")
precondition(RuleKind.suffix.title == "Domain suffix" && RuleKind.suffix.rawValue == "DOMAIN-SUFFIX")
precondition(noNodes.issueText?.hasPrefix("The provider returned an empty server list.") == true)
let httpIssue = AppLanguage.english.notice("订阅下载失败（HTTP 503）。")
precondition(httpIssue == "Subscription download failed (HTTP 503).")
precondition(AppLanguage.chinese.notice(httpIssue) == "订阅下载失败（HTTP 503）。")
let previewEN = try Plan().preview("www.example.org")
precondition(previewEN == "No custom match → Direct")
UserDefaults.standard.register(defaults: [AppLanguage.key: "zh-Hans"])
precondition(serverCount(1) == "1 个节点" && noNodes.issueText == noNodes.issue)
print("PASS · bilingual labels, rule previews, diagnostics and stable user data")
