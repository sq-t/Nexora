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
