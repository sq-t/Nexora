import Foundation

enum AppLanguage: String, CaseIterable {
  case system
  case chinese = "zh-Hans"
  case english = "en"

  static let key = "NexoraLanguage"
  static var preferred: Self {
    Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
  }
  var resolved: Self {
    if self != .system { return self }
    return Locale.preferredLanguages.first?.hasPrefix("zh") == true ? .chinese : .english
  }
  var locale: Locale { Locale(identifier: resolved == .chinese ? "zh_Hans_CN" : "en_US") }
  var title: String {
    switch self {
    case .system: return L("跟随系统")
    case .chinese: return "简体中文"
    case .english: return "English"
    }
  }

  // Explicit resource selection also works while macOS is running in another language.
  private static let englishTable: [String: String] = {
    guard let path = Bundle.main.resourceURL?.appendingPathComponent("en.lproj/Localizable.strings"),
          let data = try? Data(contentsOf: path),
          let table = try? PropertyListDecoder().decode([String: String].self, from: data)
    else { return [:] }
    return table
  }()

  func string(_ key: String, arguments: [String] = []) -> String {
    let template = resolved == .english ? Self.englishTable[key] ?? key : key
    guard !arguments.isEmpty else { return template }
    return String(format: template, locale: locale, arguments: arguments)
  }
}

// Only literal templates are translated. Names and data are passed separately.
func L(_ key: String, _ arguments: Any...) -> String {
  AppLanguage.preferred.string(key, arguments: arguments.map { String(describing: $0) })
}

extension AppLanguage {
  // Subscription errors can outlive a language change. Translate known diagnostics
  // in old snapshots without rewriting the stored profile or provider data.
  func notice(_ text: String) -> String {
    let stored = text.components(separatedBy: " 兼容格式")
    if stored.count == 2 {
      return string("%@ 备用格式请求失败。%@", arguments:[notice(stored[0]),notice(stored[1])])
    }
    for suffix in [" 已保留上次列表。", " Kept the previous list."] where text.hasSuffix(suffix) {
      return notice(String(text.dropLast(suffix.count))) + string(" 已保留上次列表。")
    }
    if let entry = Self.englishTable[text] { return resolved == .english ? entry : text }
    if let previous = Self.englishTable.first(where: { $0.value == text })?.key {
      return resolved == .english ? text : previous
    }
    // Older downloads could include an HTTP or URL error code.
    let numbered = ["订阅被拒绝（HTTP %@），请核对链接或套餐有效期。","订阅下载失败（HTTP %@）。","无法连接订阅服务器（%@）。"]
    for key in numbered {
      for format in [key,Self.englishTable[key] ?? key] {
        let parts = format.components(separatedBy: "%@")
        if parts.count == 2, text.hasPrefix(parts[0]), text.hasSuffix(parts[1]),
           let code = Int(text.dropFirst(parts[0].count).dropLast(parts[1].count)) {
          return string(key, arguments:[String(code)])
        }
      }
    }
    return text
  }
}

func serverCount(_ count: Int) -> String {
  count == 1 ? L("1 个节点") : L("%@ 个节点", count)
}
