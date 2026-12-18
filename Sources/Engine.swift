import CryptoKit
import Foundation
import LocalAuthentication
import Security
import SystemConfiguration

enum Vault {
  enum AccessError: LocalizedError {
    case needsUnlock
    var errorDescription: String? { L("配置仍处于锁定状态，可稍后重试。") }
  }
  // Verification bundles must never open the active user's configuration.
  static let verification = Bundle.main.object(forInfoDictionaryKey:"NXDistribution") as? String == "Verification"
  static let fm = FileManager.default
  static let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent(verification ? "Nexora Verification" : "Nexora")
  static let path = folder.appendingPathComponent("profiles.enc")
  private static let keyLock = NSLock()
  private static var sessionKey: SymmetricKey?
  static func key(create: Bool, interactive: Bool = true) throws -> SymmetricKey {
    keyLock.lock()
    defer { keyLock.unlock() }
    if let sessionKey { return sessionKey }
    let key = try keychainKey(create: create, interactive: interactive)
    sessionKey = key
    return key
  }
  private static func keychainKey(create: Bool, interactive: Bool) throws -> SymmetricKey {
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: verification ? "local.Nexora.verification.config" : "local.Nexora.config", kSecAttrAccount as String: "v1",
    ]
    var query = q
    query[kSecReturnData as String] = true
    var found: CFTypeRef?
    let result: OSStatus
    if interactive {
      result = SecItemCopyMatching(query as CFDictionary, &found)
    } else {
      // Existing installations use the file-based login keychain. Scope its
      // legacy UI flag to just this lookup, alongside the LAContext for SecItem.
      let context = LAContext()
      context.interactionNotAllowed = true
      query[kSecUseAuthenticationContext as String] = context
      var allowed = DarwinBoolean(true)
      guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess,
            SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
        throw AccessError.needsUnlock
      }
      defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
      result = SecItemCopyMatching(query as CFDictionary, &found)
    }
    if result == errSecSuccess, let data = found as? Data, data.count == 32 {
      return SymmetricKey(data: data)
    }
    if !interactive || [errSecUserCanceled,errSecAuthFailed,errSecInteractionNotAllowed,
                         errSecInteractionRequired].contains(result) {
      throw AccessError.needsUnlock
    }
    guard create && result == errSecItemNotFound else {
      throw Problem(L("无法访问钥匙串中的配置密钥。请解锁并允许访问，再重新打开应用。"))
    }
    let k = SymmetricKey(size: .bits256)
    var item = q
    item[kSecValueData as String] = k.withUnsafeBytes { Data($0) }
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Problem(L("钥匙串保存失败。")) }
    return k
  }
  static func load(interactive: Bool = false) throws -> Plan {
    if !fm.fileExists(atPath: path.path) { return Plan() }
    let box = try AES.GCM.SealedBox(combined: Data(contentsOf: path))
    return try JSONDecoder().decode(Plan.self, from: AES.GCM.open(box, using: key(create: false, interactive: interactive)))
  }
  static func save(_ plan: Plan) throws {
    try fm.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let data = try AES.GCM.seal(
      JSONEncoder().encode(plan), using: key(create: !fm.fileExists(atPath: path.path)))
    guard let encrypted = data.combined else { throw Problem(L("配置加密失败。")) }
    try encrypted.write(to: path, options: .atomic)
  }
}

enum Engine {
  static func resource(_ name: String) -> URL {
    #if NATIVE_NETWORK
    if name == "mihomo" { return Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent(name) }
    #endif
    return Bundle.main.resourceURL!.appendingPathComponent(name)
  }
  #if !NATIVE_NETWORK
  static func quote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
  static func admin(_ cmd: String, prompt: String) throws -> Data {
    let task = Process()
    let out = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    task.arguments = [
      "-e", "on run argv", "-e", "with timeout of 31536000 seconds", "-e",
      "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
      "-e", "end timeout", "-e", "end run", cmd, prompt,
    ]
    task.standardOutput = out
    task.standardError = FileHandle.nullDevice
    try task.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Problem(L("管理员授权已取消或操作未完成。")) }
    return data
  }
  #endif
  static func importProfile(_ url: URL) throws -> Tunnel {
    let file =
      url.pathExtension.lowercased() == "tblk"
      ? url.appendingPathComponent("Contents/Resources/config.ovpn") : url
    let data = try Data(contentsOf: file)
    guard data.count < 2_000_000, let raw = String(data: data, encoding: .utf8),
      raw.contains("remote ") || raw.contains("remote\t")
    else { throw Problem(L("没有找到有效的 OpenVPN 服务器配置。")) }
    return Tunnel(name: url.deletingPathExtension().lastPathComponent, raw: raw)
  }
  #if !NATIVE_NETWORK && !NX_BUNDLED
  // Serialize start/stop and retain only an already authenticated socket.
  // No password storage, permanent daemon or reusable authorization token.
  private static let sessionLock = NSLock()
  private static var sessionFD: Int32 = -1
  static func releaseSession() {
    guard sessionLock.try() else { return }
    defer { sessionLock.unlock() }
    if sessionFD >= 0 { close(sessionFD); sessionFD = -1 }
  }
  static func activate(socket path: String) throws {
    sessionLock.lock()
    defer { sessionLock.unlock() }
    let id = String(URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent.dropFirst(7))
    let failure = Problem(L("分流会话已结束，请重新启动分流。"))
    guard UUID(uuidString: id) != nil, path == "/private/tmp/Nexora-\(id)/control" else { throw failure }
    if sessionFD >= 0 {
      var pending = pollfd(fd:sessionFD, events:Int16(POLLIN), revents:0)
      if poll(&pending,1,0) != 0 { close(sessionFD); sessionFD = -1 }
    }
    if sessionFD < 0 { sessionFD = try authorize(path + ".auth") }
    var reply: UInt8 = 0
    let count = id.withCString { write(sessionFD, $0, 36) }
    guard count == 36, read(sessionFD, &reply, 1) == 1, reply == 82 else {
      close(sessionFD)
      sessionFD = -1
      throw failure
    }
  }

  private static func authorize(_ path: String) throws -> Int32 {
    let failure = Problem(L("系统授权已取消或连接失败。"))
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    guard listener >= 0 else { throw failure }
    defer { close(listener); unlink(path) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    guard path.utf8.count < MemoryLayout.size(ofValue:addr.sun_path) else { throw failure }
    withUnsafeMutableBytes(of:&addr.sun_path) { $0.copyBytes(from:path.utf8) }
    let size = socklen_t(addr.sun_len)
    let result = withUnsafePointer(to:&addr) {
      $0.withMemoryRebound(to:sockaddr.self,capacity:1) { bind(listener,$0,size) }
    }
    guard result == 0, listen(listener,1) == 0, fcntl(listener,F_SETFD,FD_CLOEXEC) == 0 else { throw failure }
    let helper = resource("Network")
    guard let hash = Bundle.main.object(forInfoDictionaryKey: "HelperSHA256") as? String,
      hash.count == 64, hash.allSatisfy({ $0.isHexDigit })
    else { throw Problem(L("网络配置程序的校验信息缺失。")) }
    let cmd = """
      set -eu
      umask 077
      dir=$(/usr/bin/mktemp -d /private/tmp/rd-helper.XXXXXXXX)
      trap '/bin/rm -f "$dir/network"; /bin/rmdir "$dir"' EXIT
      /bin/cp \(quote(helper.path)) "$dir/network"
      /usr/sbin/chown root:wheel "$dir/network"
      /bin/chmod 500 "$dir/network"
      result=$(/usr/bin/shasum -a 256 "$dir/network")
      test "${result%% *}" = "\(hash)"
      "$dir/network" session \(quote(path)) \(getuid()) \(getpid()) >/dev/null
      """
    let finished = DispatchSemaphore(value:0)
    DispatchQueue.global(qos:.utility).async {
      _ = try? admin(cmd, prompt:L("Nexora 需要设置临时网卡和 DNS。停止即撤销，当前应用可在停止后 10 分钟内复用授权。"))
      finished.signal()
    }
    var event = pollfd(fd:listener, events:Int16(POLLIN), revents:0)
    for _ in 0..<640 {
      if finished.wait(timeout:.now()) == .success { break }
      if poll(&event,1,250) <= 0 { continue }
      let peer = accept(listener,nil,nil)
      guard peer >= 0 else { break }
      var uid = uid_t.max, gid = gid_t.max
      if getpeereid(peer,&uid,&gid) == 0 && uid == 0 && fcntl(peer,F_SETFD,FD_CLOEXEC) == 0 {
        return peer
      }
      close(peer)
    }
    throw failure
  }
  #endif
  static func checkNetwork() throws {
    if let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any] {
      for flag in ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable"]
      where (settings[flag] as? NSNumber)?.boolValue == true {
        throw Problem(L("检测到其他系统代理，请先关闭其系统代理 / PAC，再启动分流。"))
      }
    }
    let task = Process()
    let output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
    task.arguments = ["-rn", "-f", "inet"]
    task.standardOutput = output
    try task.run()
    let table = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    for row in table.components(separatedBy: .newlines) where row.contains("utun") {
      #if NX_BUNDLED
      if let target = row.entries.first, ["198.18.0.2","198.18.0/16","198.18.0.0/16"].contains(target) {
        throw Problem(L("已有分流正在使用虚拟网段。请先停止其他版本或客户端的分流。"))
      }
      #endif
      if let target = row.entries.first,
        ["default", "0/1", "128.0/1", "128/1", "0/2", "192/2", "128.0.0.0/1", "0.0.0.0/1"].contains(
          target)
      {
        throw Problem(L("已有 VPN 或 TUN 正在接管网络。请先断开，再启动 Nexora。"))
      }
    }
  }
  static func lookupEndpoint(_ host: String) -> [String] {
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_DGRAM
    var result: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
    defer { freeaddrinfo(first) }
    var addresses = [String]()
    var current = result
    while let node = current {
      let info = node.pointee
      current = info.ai_next
      var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(
        info.ai_addr, info.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0
      {
        addresses.append(String(cString: buf))
      }
    }
    return addresses
  }
  static func primaryInterface() -> String? {
    guard let store = SCDynamicStoreCreate(nil, "Nexora" as CFString, nil, nil),
      let state = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString)
        as? [String: Any],
      let name = state["PrimaryInterface"] as? String,
      !name.hasPrefix("utun"), name != "lo0", if_nametoindex(name) != 0
    else { return nil }
    return name
  }
  static func prepare(_ plan: Plan, dir: URL, connecting: Bool = false, online: [String] = []) throws -> Data {
    let data =
      try connecting
      ? plan.configuration(resolveEndpoint: lookupEndpoint, uplink: primaryInterface(), controller: NodeAPI(dir: dir).path, online: online)
      : plan.configuration(online: online)
    let fm = FileManager.default
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    if plan.policy == .smart && plan.hasNodes {
      for file in ["Country.mmdb", "geosite.dat"] {
        try fm.copyItem(at: resource(file), to: dir.appendingPathComponent(file))
      }
    }
    try plan.writeSources(to: dir)
    let task = Process()
    let input = Pipe()
    let output = Pipe()
    task.executableURL = resource("mihomo")
    task.arguments = ["-t", "-d", dir.path, "-f", "/dev/stdin"]
    task.standardInput = input
    task.standardOutput = output
    task.standardError = output
    try task.run()
    DispatchQueue.global().async {
      try? input.fileHandleForWriting.write(contentsOf: data)
      try? input.fileHandleForWriting.close()
    }
    let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    if task.terminationStatus != 0 {
      let enabled = plan.activeTunnels
      for i in enabled.indices where log.contains("proxy \(i):") {
        throw Problem(L("「%@」未通过内核检查，请核对证书、私钥、加密算法和认证方式。", enabled[i].name))
      }
      throw Problem(L("内核未能加载配置，请检查节点、证书和规则格式。"))
    }
    if connecting { return try plan.networkHeader(online: online) + data }
    return data
  }
}
