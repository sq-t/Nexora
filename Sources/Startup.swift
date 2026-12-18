import ServiceManagement
import Combine

// The OS owns registration. A saved preference alone cannot launch an app.
protocol LoginItemService {
  var status: SMAppService.Status { get }
  func register() throws
  func unregister() throws
}
extension SMAppService: LoginItemService {}

@MainActor final class LoginItem: ObservableObject {
  private let service: LoginItemService
  @Published private(set) var status: SMAppService.Status
  @Published private(set) var failed = false
  init(service: LoginItemService = SMAppService.mainApp) {
    self.service = service
    status = service.status
  }
  var registered: Bool { status == .enabled || status == .requiresApproval }

  func refresh() {
    let current = service.status
    if current != status { failed = false }
    status = current
  }
  func setEnabled(_ enabled: Bool) {
    refresh()
    guard enabled != registered else { return }
    do {
      if enabled { try service.register() } else { try service.unregister() }
      refresh()
      failed = enabled != registered
    } catch {
      refresh()
      failed = enabled != registered
    }
  }
}
