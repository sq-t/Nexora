#if NX_BUNDLED
import Foundation
import ServiceManagement
import SwiftUI

enum RoutingService {
  static let socketPath = "/private/var/run/local.Nexora.routing.sock"
  static let executable = "/Library/PrivilegedHelperTools/local.Nexora.routing"
  static let plist = "/Library/LaunchDaemons/local.Nexora.routing.plist"
  static var problem: Problem {
    Problem(L("网络服务不可用。请使用 DMG 内的安装包安装 Nexora，并允许它在后台运行。"))
  }
  static func owned(_ path:String, socket:Bool = false) -> Bool {
    var info = stat()
    guard lstat(path,&info) == 0, info.st_uid == 0 else { return false }
    let mode = info.st_mode & S_IFMT
    return socket ? mode == S_IFSOCK : mode == S_IFREG && (info.st_mode & 0o022) == 0
  }
  static var installed: Bool { owned(plist) && owned(executable) }
  static var available: Bool { installed && owned(socketPath,socket:true) }

  // Only the signed GUI opens this connection. The child inherits one end
  // via stderr. Its stdin stays private between the GUI and the user core.
  static func open() throws -> FileHandle {
    guard available else { throw problem }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw problem }
    let connection = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    guard fcntl(fd,F_SETFD,FD_CLOEXEC) == 0, fcntl(fd,F_SETFL,O_NONBLOCK) == 0,
          socketPath.utf8.count < MemoryLayout.size(ofValue:address.sun_path) else { throw problem }
    withUnsafeMutableBytes(of:&address.sun_path) { $0.copyBytes(from:socketPath.utf8) }
    let len = socklen_t(address.sun_len)
    let result = withUnsafePointer(to:&address) {
      $0.withMemoryRebound(to:sockaddr.self,capacity:1) { connect(fd,$0,len) }
    }
    var user = uid_t.max, group = gid_t.max
    guard result == 0, getpeereid(fd,&user,&group) == 0, user == 0,
          fcntl(fd,F_SETFL,0) == 0 else { throw problem }
    // Do not transfer this socket until the service has checked the GUI's
    // audit token. The kernel can change the peer token on descriptor handoff.
    try acceptService(fd)
    return connection
  }
  static func acceptService(_ fd:Int32) throws {
    var pending = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
    var reply = UInt8(0)
    guard poll(&pending,1,8000) > 0,read(fd,&reply,1) == 1,reply == 65 else {
      throw Problem(L("网络服务未响应或版本不匹配。请确认后台项目已启用，或重新安装完整的 Nexora 安装包。"))
    }
  }

  // The sole authorization in the running app is an explicit uninstall.
  static func remove() throws {
    let action = """
    set -eu
    if /bin/launchctl print system/local.Nexora.routing >/dev/null 2>&1; then
      /bin/launchctl bootout system/local.Nexora.routing
    fi
    /bin/rm -f /Library/LaunchDaemons/local.Nexora.routing.plist /Library/PrivilegedHelperTools/local.Nexora.routing
    """
    _ = try Engine.admin(action,prompt:L("移除 Nexora 的网络服务。此操作将停用系统分流。"))
  }
}

struct RoutingPreferences: View {
  @ObservedObject var model: Model
  @AppStorage("NXConnectOnOpen") private var automatic = false
  @State private var confirm = false
  @State private var installed = RoutingService.installed
  @State private var available = RoutingService.available
  private func refresh() {
    installed = RoutingService.installed
    available = RoutingService.available
  }
  var body: some View {
    VStack(alignment:.leading,spacing:12) {
      Toggle(isOn:$automatic) {
        Text(L("打开时自动连接")).frame(maxWidth:.infinity,alignment:.leading)
      }.toggleStyle(.switch).actionCursor().disabled(!available && !automatic)
      Divider()
      HStack {
        Text(L("系统分流服务"))
        Spacer()
        Text(available ? L("已安装") : installed ? L("不可用") : L("未安装"))
          .foregroundStyle(available ? ice : muted)
        if installed {
          Button(L("移除服务…")) { confirm = true }
            .buttonStyle(.borderless).actionCursor().disabled(model.busy || model.running || model.pending)
        }
      }
      Text(available ? L("仅在分流时运行。卸载应用前，可在此移除服务。") :
             L("请使用完整安装包安装 Nexora，并在系统设置中允许其在后台运行。"))
        .font(.callout).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
      if installed && !available {
        Button(L("打开登录项设置")) { SMAppService.openSystemSettingsLoginItems() }
          .buttonStyle(.borderless).actionCursor()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    .alert(L("移除系统分流服务？"),isPresented:$confirm) {
      Button(L("取消"),role:.cancel) {}
      Button(L("移除"),role:.destructive) {
        guard !model.busy && !model.running && !model.pending else { return }
        model.busy = true
        DispatchQueue.global(qos:.userInitiated).async {
          let result = Result { try RoutingService.remove() }
          DispatchQueue.main.async {
            model.busy = false
            refresh()
            switch result {
            case .success:
              automatic = false
              model.report(L("已移除网络服务。"))
            case .failure(let error): model.report(error.localizedDescription,failure:true)
            }
          }
        }
      }
    } message: {
      Text(L("移除时需要管理员确认。VPN 和订阅将保留，重新安装 Nexora 后可恢复分流。"))
    }
  }
}
#endif

#if NX_BUNDLED
extension RoutingService {
  // Fixed offline diagnostic. No user settings, route arguments, DNS override
  // or outgoing probes. Both ends enforce an independent lifetime bound.
  static func checkInstalledSession() throws {
    alarm(24)
    let dir = URL(fileURLWithPath:"/private/tmp/Nexora-Check-" + UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? FileManager.default.removeItem(at:dir) }
    let process = Process(), input = Pipe(), output = Pipe()
    let control = try open()
    process.standardError = control
    process.standardInput = input
    process.standardOutput = output
    process.executableURL = Engine.resource("Network")
    process.arguments = [Engine.resource("mihomo").path,dir.path,"--verify-service"]
    let policy = Data("split\nR192.0.2.254/32".utf8)
    let config = Data(#"{"mode":"rule","log-level":"info","ipv6":false,"geo-auto-update":false,"rules":["MATCH,REJECT"],"dns":{"enable":false},"tun":{"enable":true,"file-descriptor":3,"stack":"gvisor","auto-route":false,"auto-detect-interface":false,"mtu":1500}}"#.utf8)
    var n = UInt32(policy.count).bigEndian
    let payload = withUnsafeBytes(of:&n) { Data($0) } + policy + config
    try process.run()
    try control.close()
    defer {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
    }
    try input.fileHandleForWriting.write(contentsOf:payload)
    try input.fileHandleForWriting.close()
    let fd = output.fileHandleForReading.fileDescriptor
    var pending = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
    guard poll(&pending,1,9000) > 0, output.fileHandleForReading.availableData == Data("READY\n".utf8)
      else { throw Problem("Network service did not reach READY") }
    print("READY")
    fflush(stdout)
    sleep(2)
    guard process.isRunning else { throw Problem("Unexpected service exit") }
  }
}

// The service sees only route prefixes and DNS suffixes. The core receives the
// original in-memory transports (including pre-resolved VPN endpoints).
struct LiveRouting {
  let channel: FileHandle
  let api: NodeAPI
  let header: Data
  let config: Data
  enum Failure: Error { case rejected, uncertain }

  init(_ payload: Data, dir: URL, channel: FileHandle) throws {
    guard payload.count > 4 else { throw Failure.rejected }
    let length = payload.prefix(4).reduce(0) { $0 * 256 + Int($1) } + 4
    guard length < payload.count else { throw Failure.rejected }
    self.channel = channel
    api = NodeAPI(dir: dir)
    header = payload.prefix(length)
    config = Data(payload.dropFirst(length))
  }

  func replacing(_ plan: Plan, domains: [String]) throws -> LiveRouting {
    let nextHeader = try plan.networkHeader(online: domains)
    guard var base = try JSONSerialization.jsonObject(with:config) as? Object else { throw Failure.rejected }
    for tunnel in plan.activeTunnels where tunnel.targets.entries.isEmpty {
      throw Problem(L("请填写「%@」的访问目标，或先停用这条通道。", tunnel.name))
    }
    let installed = (base["proxies"] as? [Object] ?? []).compactMap { $0["name"] as? String }
    guard installed == plan.activeTunnels.map(\.tag) else { throw Failure.rejected }
    base["rules"] = try plan.coreRules(plan.rules(), online:domains)
    return try updated(base, header:nextHeader, choice:plan.chosen)
  }

  func withSelection(_ choice: String?) throws -> LiveRouting {
    guard let base = try JSONSerialization.jsonObject(with:config) as? Object else { throw Failure.rejected }
    return try updated(base, header:header, choice:choice)
  }

  private func updated(_ config: Object, header: Data, choice: String?) throws -> LiveRouting {
    var base = config
    if var groups = base["proxy-groups"] as? [Object], !groups.isEmpty {
      groups[0]["default-selected"] = choice ?? "REJECT"
      base["proxy-groups"] = groups
    }
    let bytes = try JSONSerialization.data(withJSONObject:base, options:[.sortedKeys,.withoutEscapingSlashes])
    return try LiveRouting(header + bytes, dir:api.dir, channel:channel)
  }

  private func loadCore() throws {
    _ = try api.request("/configs", "PUT", body:["payload":String(decoding:config,as:UTF8.self)])
    if let json = try JSONSerialization.jsonObject(with:config) as? Object,
       let groups = json["proxy-groups"] as? [Object],
       let choice = groups.first?["default-selected"] as? String {
      try api.choose(choice)
    }
  }

  func apply(over previous: LiveRouting) throws {
    if config != previous.config {
      do { try loadCore() }
      catch {
        do { try previous.loadCore() } catch { throw Failure.uncertain }
        throw Failure.rejected
      }
    }
    guard header != previous.header else { return }
    let fd = channel.fileDescriptor
    var timeout = timeval(tv_sec:15,tv_usec:0)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    do { try channel.write(contentsOf:header) } catch { throw Failure.uncertain }
    var p = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
    var reply: UInt8 = 0
    guard poll(&p,1,15000) > 0, read(fd,&reply,1) == 1 else { throw Failure.uncertain }
    if reply == 82 { return }
    guard reply == 69 else { throw Failure.uncertain }
    do { try previous.loadCore() } catch { throw Failure.uncertain }
    throw Failure.rejected
  }
}
#endif
