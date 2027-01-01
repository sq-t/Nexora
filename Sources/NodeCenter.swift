import SwiftUI

private struct EntryDraft: Identifiable {
  let id = UUID()
  var single: Bool
  var old: NodeSource?
}

private struct SourceEditor: View {
  let draft: EntryDraft
  let submit: (String, String, FeedFormat) -> Void
  @State var format = FeedFormat.standard
  @State var nickname = ""
  @Environment(\.dismiss) var dismiss
  @State var link = ""
  @State var show = false
  @State var mode = "link"
  @State var name = ""
  @State var host = ""
  @State var sni = ""
  @State var port = ""
  @State var user = ""
  @State var password = ""
  @State var cipher = "aes-256-gcm"
  @State var error = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 17) {
      Text(draft.single ? (draft.old == nil ? L("添加节点") : L("编辑节点")) :
        (draft.old == nil ? L("添加订阅") : L("编辑订阅"))).font(.title2.bold())
      if !draft.single {
        FormField(L("订阅名称")) {
          TextField(L("留空时使用服务商域名"), text: $nickname).inputChrome()
        }
        Picker(L("订阅格式"), selection: $format) {
          ForEach(FeedFormat.allCases, id: \.self) { Text($0.title).tag($0) }
        }.actionCursor()
      }
      if draft.single {
        Picker(L("节点类型"), selection: $mode) {
          Text(L("分享链接")).tag("link")
          Text("Shadowsocks").tag("ss")
          Text("Trojan").tag("trojan")
          Text("AnyTLS").tag("anytls")
          Text("Hysteria2").tag("hysteria2")
          Text("VLESS · TCP + TLS").tag("vless")
          Text("SOCKS5").tag("socks5")
          Text("HTTP").tag("http")
        }.pickerStyle(.menu).actionCursor()
      }
      if mode == "link" {
        FormField(draft.single ? L("节点链接") : L("订阅地址")) {
          HStack {
            let hint = draft.single ? "ss://, vmess://, vless://, trojan:// …" : "https://…"
            if show { TextField(hint, text: $link).inputChrome() } else { SecureField(hint, text: $link).inputChrome() }
            Button { show.toggle() } label: { Image(systemName: show ? "eye.slash" : "eye") }
              .actionCursor().accessibilityLabel(show ? L("隐藏链接") : L("显示链接"))
              .help(show ? L("隐藏链接") : L("显示链接"))
            Button(L("粘贴")) { link = NSPasteboard.general.string(forType: .string)?.trimmed ?? "" }.actionCursor()
          }
        }
        Text(draft.single ? L("粘贴一条完整的节点分享链接，支持 Hysteria2、TUIC 等协议。") :
          L("支持 YAML、Base64 和分享链接列表。请只添加可信服务商的 HTTPS 地址。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        FormField(L("节点名称")) { TextField(L("自定义名称"), text: $name).inputChrome() }
        HStack {
          FormField(L("服务器")) { TextField(L("域名或 IP 地址"), text: $host).inputChrome() }
          FormField(L("端口")) { TextField("1–65535", text: $port).inputChrome() }.frame(width: 104)
        }
        if mode == "ss" {
          Picker(L("加密方式"), selection: $cipher) {
            ForEach(["aes-256-gcm","aes-128-gcm","chacha20-ietf-poly1305"], id: \.self) { Text($0) }
          }.actionCursor()
        } else if mode == "http" || mode == "socks5" {
          FormField(L("用户名（可选）")) { TextField("",text:$user).inputChrome() }
        } else {
          FormField(L("TLS 服务器名称 SNI（可选）")) { TextField("",text:$sni).inputChrome() }
        }
        FormField(mode == "vless" ? "UUID" : mode == "http" || mode == "socks5" ? L("密码（可选）") : L("密码")) {
          SecureField("", text: $password).inputChrome()
        }
      }
      if !error.isEmpty { Text(error).foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button(L("取消")) { dismiss() }.buttonStyle(CommandStyle()).keyboardShortcut(.cancelAction).actionCursor()
        Button(draft.old == nil ? L("添加") : L("保存")) {
          do {
            let value = try makeLink()
            try NodeSource(link: value, manual: draft.single, index: 0).validate()
            submit(value, nickname, format)
            dismiss()
          } catch { self.error = error.localizedDescription }
        }.buttonStyle(CommandStyle(.primary)).keyboardShortcut(.defaultAction).actionCursor()
          .disabled(mode == "link" ? link.trimmed.isEmpty : name.trimmed.isEmpty || host.trimmed.isEmpty || port.trimmed.isEmpty)
      }
    }.textFieldStyle(.roundedBorder).controlSize(.large).padding(24).frame(width: 540)
      .background(space).preferredColorScheme(.dark).onAppear {
        link = draft.old?.link ?? ""
        nickname = draft.old?.nickname ?? ""
        format = draft.old?.preferred ?? .standard
      }
  }
  func makeLink() throws -> String {
    if mode == "link" { return link.trimmed }
    guard !name.trimmed.isEmpty, !host.trimmed.isEmpty,
      let number = UInt16(port.trimmed), number > 0 else { throw Problem(L("请填写名称、服务器和有效端口。")) }
    _ = try Target(host.trimmed, to: "")
    guard !host.contains("/"), !host.contains("*") else { throw Problem(L("请填写单个服务器地址。")) }
    var url = URLComponents()
    url.scheme = mode
    url.host = host.contains(":") ? "[\(host.trimmed)]" : host.trimmed
    url.port = Int(number)
    url.fragment = name.trimmed
    if mode != "http" && mode != "socks5" {
      guard !password.isEmpty else { throw Problem(mode == "vless" ? L("请填写有效 UUID。") : L("请填写密码。")) }
      if mode == "ss" {
        url.user = Data("\(cipher):\(password)".utf8).base64EncodedString()
          .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
          .replacingOccurrences(of: "=", with: "")
      } else {
        var query: [URLQueryItem] = []
        if mode == "vless" {
          guard UUID(uuidString: password) != nil else { throw Problem(L("请填写有效 UUID。")) }
          query = [URLQueryItem(name: "security", value: "tls"), URLQueryItem(name: "type", value: "tcp")]
        }
        if !sni.trimmed.isEmpty { query.append(URLQueryItem(name: "sni", value: sni.trimmed)) }
        if !query.isEmpty { url.queryItems = query }
        url.percentEncodedUser = password.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
      }
    } else if !user.isEmpty || !password.isEmpty {
      guard !user.contains(":") else { throw Problem(L("用户名不能包含冒号。")) }
      url.percentEncodedUser = Data("\(user):\(password)".utf8).base64EncodedString()
        .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "+", with: "-")
    }
    guard let value = url.string else { throw Problem(L("节点参数有误。")) }
    return value
  }
}

private extension ProxyNode {
  var protocolName: String {
    switch kind.lowercased() {
    case "ss", "shadowsocks": return "Shadowsocks"
    case "ssr", "shadowsocksr": return "ShadowsocksR"
    case "anytls": return "AnyTLS"
    case "trojan": return "Trojan"
    case "vmess": return "VMess"
    case "hysteria": return "Hysteria"
    case "hysteria2", "hy2": return "Hysteria2"
    case "wireguard": return "WireGuard"
    case "socks", "socks5": return "SOCKS5"
    default: return kind.uppercased()
    }
  }
}

private struct NodeGroup: Identifiable {
  let source: NodeSource?
  let nodes: [ProxyNode]
  var manual: [NodeSource] = []
  var id: String { source?.id ?? "manual" }
  var title: String { source?.title ?? L("手动节点") }
}

struct NodeCenter: View {
  @ObservedObject var m: Model
  @State private var editor: EntryDraft?
  @State private var matching: NodeSource?
  @State private var removing: NodeSource?
  @AppStorage("nodeGrid") private var grid = true
  @AppStorage("nodeOrder") private var order = NodeOrder.original
  @State private var expandedID: String?
  private var groups: [NodeGroup] {
    let sources = m.plan.sources
    let bySource = Dictionary(grouping: m.nodes, by: \.source)
    var groups = sources.filter { !$0.manual }.map {
      NodeGroup(source: $0, nodes: bySource[$0.id] ?? [])
    }
    let manual = sources.filter(\.manual)
    if !manual.isEmpty {
      let nodes = manual.flatMap { bySource[$0.id] ?? [] }
      groups.append(NodeGroup(source: nil, nodes: nodes, manual: manual))
    }
    return groups
  }
  private var layoutSwitch: some View {
    HStack(spacing: 2) {
      ForEach([true, false], id: \.self) { isGrid in
        Button { grid = isGrid } label: {
          Image(systemName: isGrid ? "square.grid.2x2.fill" : "list.bullet")
            .font(.system(size: 13, weight: .semibold)).frame(width: 32, height: 25)
            .foregroundStyle(grid == isGrid ? Color.white : .secondary)
            .background(grid == isGrid ? accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(isGrid ? L("网格展示") : L("列表展示")).actionCursor()
          .accessibilityLabel(isGrid ? L("网格展示") : L("列表展示"))
          .accessibilityAddTraits(grid == isGrid ? .isSelected : [])
      }
    }.padding(3).background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
  }
  var body: some View {
    let groups = self.groups
    let active = groups.first { $0.id == expandedID }
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Button { editor = EntryDraft(single: false) } label: { Label(L("添加订阅"), systemImage: "plus") }
          .buttonStyle(CommandStyle(.primary)).actionCursor().disabled(m.disabled)
        Button { editor = EntryDraft(single: true) } label: { Label(L("添加节点"), systemImage: "plus.circle") }
          .buttonStyle(CommandStyle()).actionCursor().disabled(m.disabled)
        Spacer()
        let feeds = m.plan.enabledSources.filter { !$0.manual }
        if active == nil && feeds.count > 1 {
          Button { m.refreshNodes(ids: Set(feeds.map(\.id))) } label: {
            Label(L("全部更新"), systemImage: "arrow.clockwise")
          }.buttonStyle(CommandStyle()).actionCursor().disabled(m.nodesLocked)
        }
        if let active, !active.nodes.isEmpty {
          Picker(L("节点排序"), selection: $order) {
            ForEach(NodeOrder.allCases, id: \.self) { Text($0.title).tag($0) }
          }.labelsHidden().frame(width: 155).actionCursor().help(L("节点排序"))
          layoutSwitch
        }
      }.controlSize(.large)
      .padding(.horizontal, 24)
      ZStack(alignment: .top) {
        // Keep the overview's scroll position, but only the visible pane accepts input.
        overview(groups)
          .opacity(active == nil ? 1 : 0)
          .scrollDisabled(active != nil)
          .disabled(active != nil)
          .allowsHitTesting(active == nil)
          .accessibilityHidden(active != nil)
        if let active {
          detail(active)
        }
      }
    }
    .onChange(of: active?.id) { id in
      // Removing the last manual node or replacing a subscription can invalidate the selection.
      if id == nil && expandedID != nil { expandedID = nil }
    }
    .onAppear {
      if m.running { m.syncNodes() }
      else {
        let missing = m.plan.enabledSources.filter { source in
          guard let cache = m.plan.subscriptions?[source.id] else { return true }
          return !source.manual && (cache.needsFormatUpgrade || (cache.content.isEmpty && cache.compatibility == nil && cache.issue != nil))
            && cache.remaining != 0 && (cache.expiry.map { $0 > Date() } ?? true)
        }
        if !missing.isEmpty { m.refreshNodes(ids: Set(missing.map(\.id))) }
      }
    }
    .sheet(item: $editor) { draft in
      SourceEditor(draft: draft) { value, nickname, format in
        m.editSource(draft.old, link: value, single: draft.single, nickname: nickname, format: format)
      }
    }
    .sheet(item: $matching) { source in
      GatewayEditor(source: source) { m.updateGateways(source, input: $0) }
    }
    .alert(L("移除此配置及关联节点？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { source in
      Button(L("取消"), role: .cancel) {}
      Button(L("移除"), role: .destructive) {
        m.editSource(source, link: nil, single: source.manual)
      }
    }
  }

  private func options(_ source: NodeSource) -> some View {
    Menu {
      Button(L("编辑…")) { editor = EntryDraft(single: source.manual, old: source) }
      Button(m.plan.disabledSources?.contains(source.id) == true ? L("启用") : L("停用")) {
        m.toggleSource(source)
      }
      Divider()
      if let data = m.plan.subscriptions?[source.id], !data.content.isEmpty {
        Button(L("优化服务器地址…")) { matching = source }
          .disabled(m.plan.disabledSources?.contains(source.id) == true)
        if data.optimizedServers != nil || data.failedGateways != nil {
          Button(L("重新测试备用地址")) { m.updateGateways(source, input: .recheck) }
            .disabled(m.plan.disabledSources?.contains(source.id) == true)
        }
        if data.optimizedServers != nil || data.failedGateways != nil || data.verifiedEndpoints != nil {
          Button(L("恢复原始地址")) { m.updateGateways(source, input: .restore) }
        }
        Divider()
      }
      Button(L("移除…"), role: .destructive) { removing = source }
    } label: { Image(systemName: "ellipsis.circle") }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().actionCursor().disabled(m.disabled)
      .accessibilityLabel(L("更多操作")).help(L("更多操作"))
  }

  private func bytes(_ n: Int64) -> String {
    n.formatted(.byteCount(style: .binary, allowedUnits: .all, spellsOutZero: false).locale(m.language.locale))
  }
  private func header(_ group: NodeGroup, expanded: Bool, off: Bool) -> some View {
    let source = group.source
    let all = group.nodes
    let remaining = all.filter { m.testing.contains($0.id) }.count
    let testing = remaining > 0
    return HStack(spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width: 12)
        Image(systemName: source == nil ? "point.3.connected.trianglepath.dotted" : "antenna.radiowaves.left.and.right")
          .foregroundStyle(ice)
        Text(group.title).font(.system(size:14,weight:.semibold)).lineLimit(1).truncationMode(.middle)
        Text(off ? L("已停用") : serverCount(all.count)).font(.caption.bold()).foregroundStyle(ice)
          .padding(.horizontal, 8).padding(.vertical, 4).background(ice.opacity(0.1), in: Capsule()).fixedSize()
        Spacer(minLength: 2)
      }.allowsHitTesting(false).accessibilityHidden(true)
      // Keep the focused control and its row in place throughout the batch.
      Button {
        if testing {
          m.measurementProgress?.cancel()
          m.measurements?.cancelAllOperations()
        } else {
          m.measure(all)
        }
      } label: {
        Label(testing ? L("取消 · %@", remaining) : L("测试延迟"), systemImage: testing ? "stop.circle" : "speedometer")
          .monospacedDigit()
      }
      .buttonStyle(.bordered).tint(testing ? danger : violet)
      .fixedSize().actionCursor().disabled(!testing && (off || m.nodesLocked || all.isEmpty))
      .help(testing ? L("取消剩余测试") : L("测试本组全部 %@ 个节点", all.count))
      Menu {
        Button(L("稳定性测试 · 3 次")) { m.measure(all, stability: true) }
        let failed = all.filter { $0.delay == 0 }
        Button(L("仅重测失败节点（%@）", failed.count)) { m.measure(failed) }.disabled(failed.isEmpty)
      } label: {
        Image(systemName: "slider.horizontal.3").frame(width: 20,height: 22)
      }.menuStyle(.borderlessButton).fixedSize().actionCursor()
        .disabled(off || m.nodesLocked || all.isEmpty)
        .accessibilityLabel(L("测试选项")).help(L("测试选项"))
        // Disabled borderless menus otherwise pass clicks to the card behind them.
        .background { Color.clear.contentShape(Rectangle()) }
      if let source {
        Button { m.refreshNodes(ids: [source.id]) } label: { Image(systemName: "arrow.clockwise") }
          .buttonStyle(.borderless).actionCursor().disabled(off || m.nodesLocked)
          .accessibilityLabel(L("更新此订阅")).help(L("更新此订阅"))
        options(source).background { Color.clear.contentShape(Rectangle()) }
      }
    }
    .frame(height: 28)
  }

  private func overview(_ groups: [NodeGroup]) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 15) {
        if groups.isEmpty {
          Panel(L("尚未添加代理节点"), "globe.asia.australia") {
            Text(L("添加订阅以批量导入，或通过分享链接和服务器参数添加单个节点。"))
              .foregroundStyle(.secondary)
          }
        }
        ForEach(groups) { group in
          summary(group, expanded: false)
            .overlay { cardShape.strokeBorder(.quaternary).allowsHitTesting(false) }
        }
      }
      .padding(.horizontal, 24).padding(.bottom, 24)
    }
    .accessibilityIdentifier("node-catalog")
  }

  private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 14) }

  private func summary(_ group: NodeGroup, expanded: Bool) -> some View {
    let off = m.plan.disabledSources?.contains(group.id) == true
    return VStack(alignment: .leading, spacing: 10) {
      header(group, expanded: expanded, off: off)
      if let source = group.source {
        feedDetails(source, data: m.plan.subscriptions?[group.id], off: off)
          .allowsHitTesting(false)
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 14)
    .background {
      // Only the summary toggles. The controls above it handle their own clicks.
      Button {
        expandedID = expanded ? nil : group.id
      } label: {
        let bottom: CGFloat = expanded ? 0 : 14
        UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: bottom,
          bottomTrailingRadius: bottom, topTrailingRadius: 14)
          .fill(card).contentShape(Rectangle())
      }
      .buttonStyle(.plain).actionCursor().help(expanded ? L("收起并返回订阅列表") : L("展开节点"))
      .accessibilityLabel((expanded ? L("收起 %@", group.title) : L("展开 %@", group.title)))
      .accessibilityValue(off ? L("已停用") : serverCount(group.nodes.count))
    }
  }

  private func detail(_ group: NodeGroup) -> some View {
    VStack(spacing: 0) {
      summary(group, expanded: true)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if group.source == nil {
            manualNodes(group.manual, group.nodes)
          } else if m.plan.disabledSources?.contains(group.id) == true {
            Text(L("此订阅已停用。")).foregroundStyle(.secondary)
          } else if group.nodes.isEmpty {
            Text(L("暂无可用节点，请尝试更新订阅。")).foregroundStyle(.secondary)
          } else {
            tiles(group.nodes)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 16)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityIdentifier("node-list")
    }
    .background(card)
    .clipShape(cardShape)
    .overlay { cardShape.strokeBorder(.quaternary).allowsHitTesting(false) }
    .padding(.horizontal, 24).padding(.bottom, 9)
  }

  @ViewBuilder
  private func feedDetails(_ source: NodeSource, data: Subscription?, off: Bool) -> some View {
    if let data {
      HStack(alignment: .firstTextBaseline) {
        Text(L("剩余")).foregroundStyle(.secondary)
        Text(data.remaining.map(bytes) ?? L("未提供")).font(.title3.bold()).monospacedDigit()
        if let total = data.total, total > 0 { Text("/ " + bytes(total)).foregroundStyle(.secondary) }
        Spacer()
        if let expiry = data.expiry {
          let date = expiry.formatted(.dateTime.year().month().day().locale(m.language.locale))
          Text(expiry < Date() ? L("已到期 · %@",date) : L("到期日 · %@",date))
            .font(.callout).foregroundStyle(expiry < Date() ? Color.orange : muted)
        }
      }
      if let total = data.total, total > 0, let used = data.used {
        GeometryReader { bounds in
          Capsule().fill(Color.white.opacity(0.09)).overlay(alignment: .leading) {
            Capsule().fill(LinearGradient(colors: [accent, ice], startPoint: .leading, endPoint: .trailing))
              .frame(width: bounds.size.width * min(1, Double(used) / Double(total)))
          }
        }.frame(height: 6).accessibilityLabel(L("已用流量 %@", bytes(used)))
      }
      HStack(spacing: 12) {
        if let used = data.used { Text(L("已用 %@", bytes(used))) }
        if let up = data.upload { Label(bytes(up), systemImage: "arrow.up") }
        if let down = data.download { Label(bytes(down), systemImage: "arrow.down") }
        if let skipped = data.skipped, skipped > 0 { Text(L("跳过 %@ 条", skipped)).help(L("无效或非节点信息")) }
        if data.optimizedServers?.isEmpty == true {
          Text(L("待复测")).foregroundStyle(.secondary).help(L("缓存已过期、失效或节点身份已更新，可从菜单复测。"))
        } else if let matched = data.optimizedServers, !matched.isEmpty {
          Text(L("已优化 %@", matched.count)).foregroundStyle(ice)
            .help(L("使用验证过的备用地址的节点数，可从订阅菜单恢复原始地址。"))
        }
        if let active = data.verifiedEndpoints, !active.isEmpty {
          Text(L("备用地址 %@", active.count)).foregroundStyle(ice)
            .help(L("已使用同一订阅提供并经测速验证的备用地址。可从订阅菜单恢复原始地址。"))
        }
        if let format = data.clientFormat { Text(FeedFormat.fromStored(format).title).foregroundStyle(ice) }
        Spacer()
        Text(data.updated, format: .dateTime.month().day().hour().minute())
      }.font(.caption).foregroundStyle(muted).lineLimit(1).minimumScaleFactor(0.84)
    }
    if !off, let issue = m.sourceErrors[source.id] ?? data?.issueText {
      Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder
  private func manualNodes(_ manual: [NodeSource], _ all: [ProxyNode]) -> some View {
    let indexed = Dictionary(uniqueKeysWithValues: manual.map { ($0.id, $0) })
    let available = Set(all.map(\.source))
    ForEach(manual.filter { !available.contains($0.id) }) { source in
      HStack {
        Text(source.title)
        Text(m.sourceErrors[source.id] ?? (m.plan.disabledSources?.contains(source.id) == true ? L("已停用") : L("暂不可用")))
          .foregroundStyle(.secondary)
        Spacer()
        options(source)
      }
    }
    if !all.isEmpty { tiles(all, manual: indexed) }
  }

  private func tiles(_ list: [ProxyNode], manual: [String: NodeSource] = [:]) -> some View {
    let layout = grid ? GridItem(.adaptive(minimum: 192), spacing: 9) : GridItem(.flexible())
    return LazyVGrid(columns: [layout], alignment: .leading, spacing: 9) {
      ForEach(order.ordered(list)) { node in
        HStack(spacing: 6) {
          tile(node)
          if let source = manual[node.source] { options(source) }
        }
      }
    }
  }

  private func tile(_ node: ProxyNode) -> some View {
    let selected = m.plan.chosen == node.id
    let current = m.running && m.currentNode == node.id
    let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                      : AnyLayout(HStackLayout(spacing: 12))
    let shape = RoundedRectangle(cornerRadius: 9)
    return Button {
      m.selectNode(node.id)
    } label: {
      layout {
        HStack(spacing: 7) {
          Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(selected ? ice : .secondary)
          Text(node.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          if m.plan.subscriptions?[node.source]?.optimizedServers?[node.name] != nil {
            Image(systemName: "link").font(.caption).foregroundStyle(ice).help(L("使用已验证的优化地址"))
          } else if m.plan.subscriptions?[node.source]?.verifiedEndpoints?.contains(node.name) == true {
            Image(systemName: "link").font(.caption).foregroundStyle(ice).help(L("使用已验证的订阅备用地址"))
          }
          if current { Text(L("当前")).font(.caption).foregroundStyle(ice) }
        }.frame(height: 18)
        HStack(spacing: 7) {
          Text(node.protocolName).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
          if grid { Spacer(minLength: 0) }
          if m.testing.contains(node.id) {
            ProgressView().controlSize(.small)
          } else {
            delayBadge(node)
          }
          // The independent test button occupies this slot in both layouts.
          Color.clear.frame(width: 26, height: 24)
        }.frame(height: 24)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 11).padding(.vertical, 9)
      .background(selected ? accent.opacity(0.16) : Color.white.opacity(0.04), in: shape)
      .overlay { shape.strokeBorder(selected ? accent : Color.white.opacity(0.045), lineWidth: selected ? 1.5 : 1) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).actionCursor()
    .accessibilityLabel(node.name + " · " + node.protocolName)
    .accessibilityValue(node.delay.map(DelayDisplay.label) ?? L("未测试"))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .help(node.name)
    .overlay(alignment: .bottomTrailing) {
      Button { m.measure([node]) } label: {
        Image(systemName: "waveform.path.ecg").frame(width: 26, height: 24).contentShape(Rectangle())
      }
      .buttonStyle(.plain).foregroundStyle(accent).actionCursor()
      .accessibilityLabel(L("测试 %@ 的延迟",node.name)).help(L("测试延迟，右键可测试稳定性"))
      .contextMenu {
        Button(L("稳定性测试 · 3 次")) { m.measure([node], stability: true) }
          .disabled(m.nodesLocked)
      }
      .padding(.trailing, 11).padding(.bottom, 9)
    }
    .disabled(m.nodesLocked)
  }

  private func delayBadge(_ node: ProxyNode) -> some View {
    let delay = node.delay
    let result = node.probe
    let count = result.map { $0.attempts > 1 ? " · \($0.samples.count)/\($0.attempts)" : "" } ?? ""
    let reason = result?.errors.last?.title ?? L("失败")
    let value = delay ?? 0
    let color: Color
    if delay == nil { color = .secondary }
    else if value == 0 { color = .red }
    else if result?.errors.isEmpty == false { color = .orange }
    else { color = value < 300 ? .mint : value < 600 ? ice : .orange }
    return Text((delay == nil ? L("未测试") : value == 0 ? reason : DelayDisplay.label(for: value)) + count)
      .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(color)
      .padding(.horizontal, 7).padding(.vertical, 3).background(color.opacity(0.11), in: Capsule())
      .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1).help(result?.detail ?? (delay == nil ? L("经该节点预热 HTTPS 连接，仅显示同一连接的第二次请求耗时。") : DelayDisplay.comparison(value)))
  }
}

private struct GatewayEditor: View {
  let source: NodeSource
  let submit: (GatewayInput) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var mode = "discover"
  @State private var file: URL?
  @State private var link = ""

  private var input: GatewayInput? {
    if mode == "discover" { return .discover }
    if mode == "dns" { return .dns }
    if mode == "file" { return file.map(GatewayInput.file) }
    if !source.manual { return .formats }
    return link.trimmed.isEmpty ? nil : .share(link.trimmed)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(L("优化服务器地址")).font(.title2.bold())
      Text(source.title).foregroundStyle(ice).lineLimit(1).truncationMode(.middle)
      Picker(L("地址来源"), selection: $mode) {
        Text(L("自动检测")).tag("discover")
        Text(source.manual ? L("备用分享链接") : L("其他订阅格式")).tag("default")
        Text(L("DNS 解析")).tag("dns")
        Text(L("配置文件")).tag("file")
      }.pickerStyle(.segmented).labelsHidden().actionCursor()
      if mode == "discover" {
        Text(L("从订阅和 DNS 解析结果中为每个节点选取最多两个备用地址。"))
      } else if mode == "dns" {
        Text(L("比较同一域名的多个 IPv4 地址。已验证的地址缓存 7 天。"))
      } else if mode == "file" {
        HStack {
          Button(L("选择文件…")) {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            if panel.runModal() == .OK { file = panel.url }
          }.actionCursor()
          Text(file?.lastPathComponent ?? L("尚未选择")).lineLimit(1).truncationMode(.middle)
        }
        Text(L("选择同账号的 YAML、Base64 或分享链接列表。只匹配节点地址。"))
      } else if source.manual {
        SecureField(L("同一节点的另一条分享链接"), text: $link).inputChrome()
      } else {
        Text(L("向原订阅地址请求扩展 YAML 或分享链接格式，仅对比匹配的地址。"))
      }
      Text(L("适用于已设置 TLS 服务器名的 AnyTLS、Trojan、Hysteria2 及 TCP + TLS 的 VLESS / VMess。"))
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Text(L("每个地址测试 3 次 HTTPS 连接。优先比较成功率，再比较延迟中位数。仅保存表现更好的地址。"))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button(L("取消")) { dismiss() }.buttonStyle(CommandStyle()).keyboardShortcut(.cancelAction).actionCursor()
        Button(L("开始对比")) {
          if let input { dismiss(); submit(input) }
        }.buttonStyle(CommandStyle(.primary)).keyboardShortcut(.defaultAction).actionCursor().disabled(input == nil)
      }
    }.textFieldStyle(.roundedBorder).controlSize(.large).padding(24).frame(width: 565)
      .background(space).preferredColorScheme(.dark)
  }
}
