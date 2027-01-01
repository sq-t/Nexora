import Foundation

extension Target {
  // A URL is input convenience only. Never send or store its path, credentials,
  // query or fragment. Target itself remains strict for stored network rules.
  static func destination(_ input: String) throws -> Target {
    let text = input.trimmed
    if let target = try? Target(text, to: "") { return target }
    let invalid = Problem(L("请输入有效的网址、域名或 IP 地址。"))
    guard !text.isEmpty, text.utf8.count <= 16384,
          !text.contains("\\"), !text.contains(where: { $0.isNewline }) else { throw invalid }
    let explicit = text.range(of: "://").map { !$0.isEmpty && !text[..<$0.lowerBound].contains(where: { "/?#".contains($0) }) } ?? false
    if !explicit && !text.hasPrefix("//") {
      let parts = text.components(separatedBy: "/")
      // Don't turn an invalid IP network (for example 10.0.0.1/24) into a single host.
      if parts.count > 1 && ipBytes(parts[0]) != nil && parts[1].first?.isNumber == true { throw invalid }
    }
    let url = explicit ? text : (text.hasPrefix("//") ? "https:" : "https://") + text
    guard let parts = URLComponents(string: url),
          ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
          parts.port.map({ (1...65535).contains($0) }) ?? true,
          var host = parts.url?.host, !host.isEmpty else { throw invalid }
    if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    guard let result = try? Target(host, to:"") else { throw invalid }
    return result
  }
}

struct DestinationImport {
  static let limit = 4 * 1024 * 1024
  var added: [String] = []
  var skipped = 0

  init(_ data: Data, plan: Plan, profile: Tunnel) throws {
    guard data.count <= Self.limit, let text = String(data:data,encoding:.utf8), !text.contains("\0") else {
      throw Problem(L("请选择不超过 4 MB 的 UTF-8 规则文件。"))
    }
    // Preserve the current draft, including unfinished lines. Only append valid
    // destinations, and don't steal an exact match from another active profile.
    var seen = Set(profile.targets.entries.compactMap { try? Target($0,to:"").key })
    for other in plan.tunnels where other.enabled && other.id != profile.id {
      for value in other.targets.entries {
        if let key = try? Target(value,to:"").key { seen.insert(key) }
      }
    }
    for rule in plan.editableRules {
      if let key = try? rule.target().key { seen.insert(key) }
    }
    for raw in text.trimmingCharacters(in:CharacterSet(charactersIn:"\u{feff}")).split(whereSeparator: \.isNewline) {
      var line = String(raw).trimmed
      if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") || line.hasPrefix("//") { continue }
      if let index = line.range(of:" #") { line = String(line[..<index.lowerBound]).trimmed }
      if line.hasPrefix("- ") { line = String(line.dropFirst(2)).trimmed }
      line = line.trimmingCharacters(in: CharacterSet(charactersIn:"\"'"))
      if line.hasPrefix("+.") { line.removeFirst(2) }
      let fields = line.components(separatedBy:",")
      var expected: String?
      if fields.count == 2 && ["DOMAIN-SUFFIX","IP-CIDR","IP-CIDR6"].contains(fields[0].uppercased()) {
        expected = fields[0].uppercased()
        line = fields[1].trimmed
      }
      guard (!line.hasSuffix(":") || ipBytes(line) != nil), !line.contains("@"), line.utf8.count <= 16384,
            let target = try? Target.destination(line),
            expected == nil || expected == (target.bytes == nil ? "DOMAIN-SUFFIX" : (target.bytes?.count == 4 ? "IP-CIDR" : "IP-CIDR6")),
            target.bytes == nil || target.width > (target.bytes?.count == 4 ? 1 : 3),
            seen.insert(target.key).inserted else {
        skipped += 1
        continue
      }
      if let bytes = target.bytes, target.width == bytes.count * 8 {
        added.append(String(target.value.prefix(while:{ $0 != "/" })))
      } else {
        added.append(target.value)
      }
      guard added.count <= 20000 else { throw Problem(L("一次最多导入 20,000 条规则。")) }
    }
    guard !added.isEmpty else { throw Problem(L("没有可新增的访问目标。请检查文件格式、重复项和规则冲突。")) }
  }
  func appending(to existing: String) -> String {
    existing + (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n") + added.joined(separator:"\n")
  }
}

// One explicit request. No cookies, cached responses, credentials or redirects.
final class RuleProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var port: Int?
  static func url(_ input: String) throws -> URL {
    let invalid = Problem(L("请输入有效的网址、域名或 IP 地址。"))
    let text = input.trimmed
    let host = try Target.destination(text)
    guard !text.contains("*"), !text.contains("\\"), !text.contains(where: { $0.isNewline }),
          !(host.bytes != nil && text.contains("/") && !text.contains("://") && !text.hasPrefix("//") && (try? Target(text,to:"")) != nil)
    else { throw invalid }
    let address = ipBytes(text)?.count == 16 ? "[\(text)]" : text
    let raw = address.hasPrefix("//") ? "https:" + address :
      (address.contains("://") ? address : "https://" + address)
    guard var parts = URLComponents(string:raw), parts.user == nil, parts.password == nil,
          ["http","https"].contains(parts.scheme?.lowercased() ?? ""),
          parts.url?.host != nil else { throw invalid }
    parts.fragment = nil
    parts.query = nil
    guard let url = parts.url else { throw invalid }
    return url
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
    lock.withLock { port = metrics.transactionMetrics.last?.localPort }
  }
  func send(_ url: URL) async -> (String, Int?) {
    let options = URLSessionConfiguration.ephemeral
    options.urlCache = nil
    options.urlCredentialStorage = nil
    options.httpCookieStorage = nil
    options.timeoutIntervalForResource = 15
    let session = URLSession(configuration:options,delegate:self,delegateQueue:nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url:url)
    request.httpMethod = "HEAD"
    let start = ProcessInfo.processInfo.systemUptime
    let status: String
    do {
      let (_, response) = try await session.data(for:request)
      guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      status = "HTTP \(http.statusCode)"
    } catch {
      status = L("请求失败（%@）", (error as NSError).code)
    }
    let duration = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    return ("\(status) · \(duration) ms", lock.withLock { port })
  }
}
