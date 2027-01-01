import ServiceManagement
import AppKit
import SwiftUI

@main struct Nexora: App {
  @StateObject var model = Model()
  init() {
    signal(SIGPIPE, SIG_IGN)
    #if NX_BUNDLED
    if Array(CommandLine.arguments.dropFirst()) == ["--verify-service"] {
      do { try RoutingService.checkInstalledSession(); exit(0) }
      catch { fputs("Nexora self-test failed: " + error.localizedDescription + "\n",stderr); exit(1) }
    }
    #endif
  }
  var body: some Scene {
    Window("Nexora", id: "main") {
      Dashboard(m: model).frame(minWidth: 910, minHeight: 645)
        .environment(\.locale, model.language.locale)
        .onAppear { model.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
          model.shutdown()
        }
    }
    .defaultSize(width: 1060, height: 740)
    .commands {
      CommandGroup(replacing: .newItem) {}
      SettingsCommand(model: model)
    }
    MenuBarExtra("Nexora", systemImage: model.running ? "arrow.triangle.branch" : "point.3.connected.trianglepath.dotted") {
      MenuCommands(m: model).environment(\.locale, model.language.locale)
    }
  }
}

struct SettingsCommand: Commands {
  @ObservedObject var model: Model
  @Environment(\.openWindow) private var open
  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button(L("设置…")) {
        model.page = "settings"
        open(id: "main")
      }.keyboardShortcut(",", modifiers: .command)
    }
  }
}

struct MenuCommands: View {
  @Environment(\.openWindow) var open
  @ObservedObject var m: Model
  var body: some View {
    Text(m.status)
    if let node = m.selectedNode { Text(node.name) }
    Divider()
    Button(L("显示 Nexora")) {
      open(id: "main")
      NSApp.activate(ignoringOtherApps: true)
    }
    Button(m.running || m.pending ? L("停止分流") : L("启动分流")) {
      if m.running || m.pending { m.stop() } else { m.start(true) }
    }.disabled(m.running || m.pending ? m.stopping : m.disabled || (m.plan.tunnels.isEmpty && !m.plan.hasNodes))
    Divider()
    Button(L("退出 Nexora")) { NSApp.terminate(nil) }.keyboardShortcut("q")
  }
}

struct Dashboard: View {
  @ObservedObject var m: Model
  @State private var deleting = false
  private var selected: Int? { m.plan.tunnels.firstIndex { $0.tag == m.page } }
  private var title: String {
    switch m.page {
    case "home": return L("概览")
    case "nodes": return L("代理节点")
    case "rules": return L("分流规则")
    case "settings": return L("设置")
    default: return selected.map { m.plan.tunnels[$0].name } ?? L("VPN 配置")
    }
  }
  private func nav(_ id: String, _ name: String, _ icon: String) -> some View {
    let active = m.page == id
    return Button {
      if !active { m.page = id }
    } label: {
      HStack(spacing: 11) {
        Image(systemName: icon).font(.system(size: 14, weight: .medium))
          .frame(width: 19).foregroundStyle(active ? violet : muted)
        Text(name.isEmpty ? L("未命名") : name).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
      }
      .font(.system(size: 13, weight: active ? .semibold : .medium))
      .foregroundStyle(active ? .white : .white.opacity(0.82))
      .padding(.horizontal, 12).frame(height: 38)
      .background(active ? accent.opacity(0.21) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).actionCursor()
      .accessibilityAddTraits(active ? .isSelected : [])
  }
  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 4) {
      Brand().padding(.horizontal, 6).padding(.top, 7).padding(.bottom, 21)
      nav("home", L("概览"), "square.grid.2x2")
      nav("nodes", L("代理节点"), "globe")
      nav("rules", L("分流规则"), "arrow.triangle.branch")
      Divider().padding(.vertical, 13)
      HStack {
        Text(L("VPN 配置")).font(.callout.weight(.semibold)).foregroundStyle(muted)
        Spacer()
        if !m.plan.tunnels.isEmpty || m.page != "home" {
          Button { m.pick() } label: {
            Image(systemName: "plus").font(.system(size: 13,weight:.semibold)).frame(width:25,height:25)
            .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:7)).contentShape(Rectangle())
        }.buttonStyle(.plain).actionCursor().disabled(m.disabled)
            .help(L("导入 VPN 配置")).accessibilityLabel(L("导入 VPN 配置"))
        }
      }.padding(.horizontal, 10).padding(.bottom, 4)
      ScrollView {
        LazyVStack(alignment:.leading, spacing:3) {
          ForEach(m.plan.tunnels) { tunnel in
            let skipped = m.plan.redundantDraft(tunnel)
            nav(tunnel.tag, tunnel.name, skipped ? "doc.on.doc" : tunnel.enabled ? "lock.shield" : "shield.slash")
              .help(skipped ? L("重复配置，已跳过") : tunnel.name)
          }
          if m.plan.tunnels.isEmpty && !m.locked {
            Text(L("尚未导入配置")).font(.callout).foregroundStyle(muted).padding(.leading, 11).padding(.top, 5)
          }
        }
      }
      Divider().padding(.bottom, 8)
      nav("settings", L("设置"), "gearshape")
    }
    .padding(14).frame(width:205).background(Color(red:0.069,green:0.073,blue:0.112))
  }

  private var toolbar: some View {
    HStack(spacing: 12) {
      Text(title).font(.system(size:23,weight:.bold)).lineLimit(1).truncationMode(.middle)
      Spacer()
      if m.busy || m.pending { ProgressView().controlSize(.small) }
      if m.hasEdits && !m.pending {
        Button(m.running ? L("保存并应用") : L("保存更改")) { m.saveTargets() }.keyboardShortcut("s")
          .buttonStyle(CommandStyle()).actionCursor().disabled(m.rulesLocked)
      }
      if m.page == "home" && !m.running && !m.pending && (!m.plan.tunnels.isEmpty || m.plan.hasNodes) {
        Button { m.start(false) } label: { Label(L("检查配置"), systemImage:"checkmark.shield") }
          .buttonStyle(CommandStyle()).actionCursor().disabled(m.disabled)
          .help(L("仅在本地检查配置，不连接 VPN 或下载订阅。"))
      }
      if m.locked {
        Button { m.load(interactive:true) } label: {
          Label(m.unlockNeeded ? L("解锁配置") : L("重试"), systemImage:"lock.open")
        }.buttonStyle(CommandStyle(.primary)).actionCursor().disabled(m.busy)
      } else if m.pending || m.running {
        Button { m.stop() } label: {
          Label(m.pending ? L("取消启动") : L("停止分流"),systemImage:"stop.fill")
        }.buttonStyle(CommandStyle(.stop)).actionCursor().disabled(m.stopping)
      } else {
        Button { m.start(true) } label: { Label(L("启动分流"),systemImage:"play.fill") }
          .buttonStyle(CommandStyle(.primary)).actionCursor().disabled(m.disabled || (m.plan.tunnels.isEmpty && !m.plan.hasNodes))
      }
    }.padding(.horizontal,24).padding(.vertical,21)
  }

  var body: some View {
    HStack(spacing:0) {
      sidebar
      Divider()
      VStack(spacing:0) {
        toolbar
        if m.locked && m.page != "settings" {
          Panel(L("配置已锁定"),"lock.shield") {
            Text(m.unlockNeeded ?
              L("点击「解锁配置」允许 Nexora 访问钥匙串。若希望下次自动解锁，可在系统提示中选择「始终允许」。") :
              L("暂时无法读取已保存的配置。原文件已保留，请检查钥匙串后重试。"))
              .foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
          }.padding(.horizontal,24)
          Spacer()
        } else if m.page == "nodes" {
          NodeCenter(m:m).disabled(m.locked)
        } else {
          ScrollView {
            VStack(alignment:.leading,spacing:16) {
              if m.running && selected != nil {
                Label(L("访问目标保存后立即生效。修改身份验证或 DNS 需先停止分流。"),systemImage:"lock").font(.callout).foregroundStyle(muted)
              }
              switch m.page {
              case "home": overview
              case "rules": RuleCenter(m:m)
              case "settings": settings
              default:
                if let i = selected { vpn($m.plan.tunnels[i]).id(m.page).disabled(m.rulesLocked) }
              }
            }.padding(.horizontal,24).padding(.bottom,24)
          }.id(m.page)
        }
        if !m.message.isEmpty || (m.page == "nodes" && !m.nodes.isEmpty) {
          Divider()
          HStack(spacing:9) {
            if m.message.isEmpty {
              Image(systemName: m.selectedNode == nil ? "info.circle" : "checkmark.circle").foregroundStyle(ice)
              Text(m.selectedNode.map { L("所选节点 · %@",$0.name) } ?? L("请选择一个节点"))
                .font(.callout).lineLimit(1).truncationMode(.middle)
            } else {
              Image(systemName: m.error ? "exclamationmark.triangle.fill" : "info.circle")
              Text(m.message).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
          }.foregroundStyle(m.error ? Color.orange : muted)
            .padding(.horizontal,24).padding(.vertical,12).background(card.opacity(0.48))
        }
      }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }.background(space).tint(accent).preferredColorScheme(.dark)
      .alert(L("移除此 VPN 配置？"),isPresented:$deleting) {
        Button(L("取消"),role:.cancel) {}
        Button(L("移除"),role:.destructive) {
          if let i=selected {
            let removed=m.plan.tunnels.remove(at:i)
            if m.save(removing:removed.id) { m.page="home" } else { m.plan.tunnels.insert(removed,at:i) }
          }
        }
      } message: { Text(L("关联的访问目标会一并移除，原始文件将保留。")) }
  }

  private var overview: some View {
    let node=m.selectedNode
    let active=m.plan.activeTunnels
    let summary = m.plan.policySummary
    return VStack(alignment:.leading,spacing:18) {
      HStack(spacing:0) {
        VStack(alignment:.leading,spacing:12) {
          HStack(spacing:8) {
            Circle().fill(m.pending ? Color.orange : m.running ? positive : muted).frame(width:9,height:9)
            Text(m.status).font(.system(size:22,weight:.semibold))
          }
          Text(summary).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal:false,vertical:true)
          if !active.isEmpty {
            Label(L("VPN 按需连接"), systemImage:"lock.shield")
              .font(.callout).foregroundStyle(ice)
          }
        }.padding(23)
        Spacer(minLength:0)
        RoutingArt().frame(maxWidth:300).frame(height:150)
      }.frame(maxWidth:.infinity)
        .background(LinearGradient(colors:[Color(red:0.16,green:0.127,blue:0.31), Color(red:0.125,green:0.119,blue:0.253), Color(red:0.085,green:0.12,blue:0.2)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:17))
        .overlay { RoundedRectangle(cornerRadius:17).strokeBorder(violet.opacity(0.16)) }
      VStack(spacing:0) {
        homeRow("globe", L("代理节点"), node?.name ?? (m.nodes.isEmpty ? L("添加订阅或单个代理节点") : L("请选择一个节点")),
          node?.delay.map(DelayDisplay.label) ?? serverCount(m.nodes.count), ice) { m.page="nodes" }
        Divider().padding(.leading,72)
        homeRow("arrow.triangle.branch",L("分流规则"),L("自定义规则 · %@", m.plan.editableRules.count),
          m.plan.capturesDomains || m.plan.policy == .global ? m.plan.policy.title : L("默认直连"), violet) { m.page="rules" }
      }.background(card,in:RoundedRectangle(cornerRadius:15))
        .overlay { RoundedRectangle(cornerRadius:15).strokeBorder(hairline).allowsHitTesting(false) }
      if !m.plan.tunnels.isEmpty {
        Text(L("VPN 访问目标")).font(.headline).foregroundStyle(muted).padding(.top,3)
        VStack(spacing:0) {
          ForEach(m.plan.tunnels) { profile in
            if profile.id != m.plan.tunnels.first?.id { Divider().padding(.leading,72) }
            let targets = profile.targets.entries
            homeRow("lock.shield",profile.name,targets.isEmpty ? L("未设置访问目标") : targets.joined(separator:"   ·   "),
              !profile.enabled ? L("已停用") : m.plan.redundantDraft(profile) ? L("重复配置") : (targets.count == 1 ? L("1 个目标") : L("%@ 个目标",targets.count)),ice) {
              m.page=profile.tag
            }
          }
        }.background(card,in:RoundedRectangle(cornerRadius:15))
          .overlay { RoundedRectangle(cornerRadius:15).strokeBorder(hairline).allowsHitTesting(false) }
      } else {
        HStack(spacing:12) {
          Image(systemName:"lock.shield").font(.title2).foregroundStyle(ice)
          Text(L("导入 OpenVPN 配置，为指定域名和网段设置专用连接。"))
            .foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
          Spacer()
          Button(L("导入 VPN 配置")) { m.pick() }.buttonStyle(CommandStyle()).actionCursor().disabled(m.disabled)
        }.padding(.horizontal,6).padding(.top,6)
      }
    }
  }

  private func homeRow(_ symbol:String, _ name:String, _ detail:String, _ value:String, _ tone:Color,
                       action:@escaping () -> Void) -> some View {
    Button(action:action) {
      HStack(spacing:14) {
        Image(systemName:symbol).font(.system(size:17,weight:.medium)).foregroundStyle(tone)
          .frame(width:38,height:38).background(tone.opacity(0.10),in:RoundedRectangle(cornerRadius:11))
        VStack(alignment:.leading,spacing:5) {
          Text(name).font(.headline).lineLimit(1)
          Text(detail).foregroundStyle(muted).lineLimit(1).truncationMode(.middle).help(detail)
        }
        Spacer(minLength:4)
        Text(value).font(.callout.weight(.medium)).foregroundStyle(tone).fixedSize()
        Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(muted)
      }.padding(.horizontal,20).padding(.vertical,17).contentShape(Rectangle())
    }.buttonStyle(.plain).actionCursor()
  }

  private var settings: some View {
    VStack(alignment:.leading,spacing:16) {
      Panel(L("通用"),"slider.horizontal.3") {
        HStack {
          Text(L("界面语言"))
          Spacer()
          Picker(L("界面语言"),selection:$m.language) {
            ForEach(AppLanguage.allCases,id:\.self) { option in Text(option.title).tag(option) }
          }.labelsHidden().frame(width:176).actionCursor()
        }
        Divider()
        LaunchAtLogin()
        #if NATIVE_NETWORK
        Divider()
        NetworkPreferences(model:m)
        #elseif NX_BUNDLED
        Divider()
        RoutingPreferences(model:m)
        #endif
      }
      Panel(L("关于 Nexora"),"info.circle") {
        HStack {
          Brand()
          Spacer()
          Text(L("版本 %@", Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "–"))
            .foregroundStyle(muted)
        }
        Text(L("配置加密保存在本机，密钥由 macOS 钥匙串管理。"))
          .foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
      }
    }
  }

  private func vpn(_ t: Binding<Tunnel>) -> some View {
    VStack(alignment:.leading,spacing:16) {
      if m.plan.redundantDraft(t.wrappedValue) {
        Label(L("已有相同的 VPN 配置，启动时将跳过此空白副本。"),systemImage:"doc.on.doc").foregroundStyle(.orange)
      }
      Panel(L("OpenVPN 配置"),"lock.shield") {
        HStack(alignment:.bottom,spacing:16) {
          FormField(L("配置名称")) { TextField("OpenVPN",text:t.name).inputChrome() }
          Toggle(L("启用"),isOn:t.enabled).toggleStyle(.switch).actionCursor().frame(height:30)
        }
        HStack(spacing:14) {
          FormField(L("用户名")) { TextField("",text:t.username).inputChrome() }
          FormField(L("密码")) { SecureField("",text:t.password).inputChrome() }
        }
        Text(L("仅使用证书认证时，用户名和密码均可留空。")).font(.callout).foregroundStyle(muted)
      }.disabled(m.disabled)
      Panel(L("访问目标"),"point.3.connected.trianglepath.dotted",
            action: (L("导入目标"),"square.and.arrow.down",{ m.pickDestinations(for:t.wrappedValue.id) })) {
        ZStack(alignment:.topLeading) {
          TextEditor(text:t.targets).font(.system(.body,design:.monospaced)).scrollContentBackground(.hidden)
            .autocorrectionDisabled().padding(7).accessibilityLabel(L("访问目标"))
          if t.wrappedValue.targets.isEmpty {
            Text("git.example.com\n10.24.0.0/16").foregroundStyle(muted).padding(.horizontal,12).padding(.vertical,8)
              .allowsHitTesting(false)
          }
        }.frame(height:94).background(space.opacity(0.62),in:RoundedRectangle(cornerRadius:9))
        Text(L("每行一个域名、IP 地址或 CIDR 网段。域名包含所有子域名。")).font(.callout).foregroundStyle(muted)
        Divider()
        DisclosureGroup {
          FormField(L("DNS 服务器")) {
            TextField(L("多个 IPv4 地址用空格分隔，留空自动获取"),text:t.dns).inputChrome()
          }.padding(.top,10)
        } label: {
          HStack {
            Text("DNS")
            Spacer()
            Text(t.dns.wrappedValue.trimmed.isEmpty ? L("自动获取") : L("手动配置")).font(.callout).foregroundStyle(ice)
          }.contentShape(Rectangle()).actionCursor()
        }.disabled(m.disabled)
      }
      Button(L("移除 VPN 配置"),role:.destructive) { deleting=true }.disabled(m.disabled)
        .buttonStyle(.plain).foregroundStyle(danger).actionCursor().padding(.leading,4)
    }.textFieldStyle(.roundedBorder).controlSize(.large)
  }
}

struct LaunchAtLogin: View {
  @StateObject private var item = LoginItem()
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Toggle(isOn: Binding(get: { item.registered }, set: item.setEnabled)) {
        Text(L("开机自启")).frame(maxWidth:.infinity,alignment:.leading)
      }.toggleStyle(.switch).actionCursor()
      if item.status == .requiresApproval || item.failed {
        HStack {
          Text(item.failed ? L("无法更改登录项，请在系统设置中检查 Nexora。") :
            L("等待 macOS 批准，请允许 Nexora 在登录时打开。"))
            .foregroundStyle(.orange).fixedSize(horizontal:false, vertical:true)
          Spacer()
          Button(L("打开登录项设置")) {
            SMAppService.openSystemSettingsLoginItems()
          }.buttonStyle(.borderless).actionCursor()
        }.font(.callout)
      } else {
        #if NATIVE_NETWORK || NX_BUNDLED
        Text(L("登录 Mac 后自动打开 Nexora。")).foregroundStyle(muted).font(.callout)
        #else
        Text(L("登录 Mac 后自动打开 Nexora。分流需手动启动。")).foregroundStyle(muted).font(.callout)
        #endif
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      item.refresh()
    }
  }
}
