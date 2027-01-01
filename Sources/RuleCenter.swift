import SwiftUI
import UniformTypeIdentifiers

struct RuleCenter: View {
  @ObservedObject var m: Model
  @State private var draft: RoutingRule?
  @State private var pending: RuleImport?
  @State private var search = ""
  @State private var warning = ""
  @State private var removed: (index: Int, rule: RoutingRule)?
  private var rules: [RoutingRule] { m.plan.routes ?? [] }

  @State private var query = ""
  @State private var response = ""
  private func test() {
    guard !m.rulesLocked, m.running, !query.trimmed.isEmpty else { return }
    do {
      let url = try RuleProbe.url(query)
      response = ""
      Task { response = await m.probe(url) }
    } catch { response = error.localizedDescription }
  }
  private var preview: String {
    do { return try (m.running ? m.committedPlan : m.plan).preview(query,online:m.online) }
    catch { return error.localizedDescription }
  }
  private var policyNote: String {
    if m.plan.policy == .global {
      return m.plan.hasNodes ? L("所有未匹配的公网域名都使用代理，包括中国大陆域名。局域网域名和未匹配的 IP 地址直连。") : m.plan.policySummary
    }
    guard m.plan.hasNodes else { return L("尚未配置代理，未匹配的流量将直连。") }
    return m.plan.policy == .smart ? L("中国大陆及局域网直连，其他域名使用代理。未匹配的 IP 地址直连。") : m.plan.policySummary
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Panel(L("默认策略"), "arrow.triangle.branch") {
        HStack {
          Text(L("未匹配的域名"))
          Spacer()
          Picker(L("未匹配的域名"), selection: Binding(get:{m.plan.policy},set:{ value in
            m.updatePreferences { $0.policy = value }
          })) {
            ForEach(RoutingPolicy.allCases,id:\.self) { policy in
              Text(policy.title).tag(policy)
            }
          }.pickerStyle(.segmented).labelsHidden().frame(width:340).actionCursor().disabled(m.disabled)
        }
        Text(policyNote)
          .font(.callout).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
        Divider()
        HStack {
          Toggle(L("在线代理规则"), isOn: Binding(get: { m.plan.dailyRules == true }, set: { value in
            m.changeRules { $0.dailyRules = value }
          })).toggleStyle(.switch).actionCursor().disabled(m.rulesLocked)
          Spacer()
          if m.plan.dailyRules == true {
            if let feed = m.domainFeed {
              Text(L("%@ 个域名", feed.domains.count)).foregroundStyle(ice)
              Text(feed.updated, format:.dateTime.month().day().hour().minute()).foregroundStyle(muted)
            }
            Button(m.updatingRules ? L("更新中…") : L("立即更新")) { m.updateRules() }
              .buttonStyle(CommandStyle()).actionCursor().disabled(m.updatingRules || m.rulesLocked)
          }
        }
        Text(L("Loyalsoldier GFW 域名列表每天更新，命中时使用所选节点。更新后立即用于新连接。"))
          .font(.callout).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
        if m.plan.dailyRules == true, let error = m.feedError { Text(error).foregroundStyle(.orange) }
      }
      Panel(L("自定义规则 · %@", rules.count), "list.bullet") {
        HStack(spacing:10) {
          if !rules.isEmpty {
            TextField(L("搜索规则"), text:$search).inputChrome()
          }
          Button { draft = RoutingRule() } label: { Label(L("添加规则"), systemImage:"plus") }
            .buttonStyle(CommandStyle(.primary)).actionCursor().disabled(m.rulesLocked)
          Button { pickFile() } label: { Label(L("导入规则"), systemImage:"square.and.arrow.down") }
            .buttonStyle(CommandStyle()).actionCursor().disabled(m.rulesLocked)
        }
        if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
        if let removed {
          HStack {
            Text(L("已移除规则 · %@",removed.rule.value)).foregroundStyle(muted).lineLimit(1)
            Spacer()
            Button(L("撤销")) {
              var next = rules
              next.insert(removed.rule, at:min(removed.index,next.count))
              commit(next)
            }.buttonStyle(.borderless).actionCursor().disabled(m.rulesLocked)
          }
        }
        if rules.isEmpty {
          Text(L("可导入 [Rule]、YAML rules / payload 和纯文本域名列表。"))
            .foregroundStyle(.secondary)
        } else {
          let visible = rules.filter { search.isEmpty || $0.value.localizedCaseInsensitiveContains(search) }
          ScrollView {
            LazyVStack(spacing: 6) {
              ForEach(visible) { rule in
                HStack {
                  Text(rule.kind.title).font(.caption).frame(width: 110, alignment: .leading).foregroundStyle(.secondary)
                  Text(rule.value).lineLimit(1).truncationMode(.middle).help(rule.value)
                  Spacer()
                  Text(rule.action.title).foregroundStyle(rule.action == .proxy ? ice : rule.action == .reject ? .orange : .secondary)
                  Button { draft = rule } label: { Image(systemName:"pencil").frame(width:22,height:22) }
                    .accessibilityLabel(L("编辑规则")).help(L("编辑规则")).actionCursor().disabled(m.rulesLocked)
                  Button {
                    guard let index = rules.firstIndex(of:rule) else { return }
                    var next = rules
                    next.remove(at:index)
                    commit(next, undo:(index,rule))
                  } label: {
                    Image(systemName:"trash").frame(width:22,height:22)
                  }.accessibilityLabel(L("移除规则")).help(L("移除规则")).actionCursor().disabled(m.rulesLocked)
                }.buttonStyle(.borderless).padding(.horizontal, 10).padding(.vertical,5)
                  .background(Color.white.opacity(0.04), in:RoundedRectangle(cornerRadius:7))
              }
            }
          }.frame(height: min(240, CGFloat(max(visible.count,1)) * 38))
          if visible.isEmpty { Text(L("没有匹配的规则")).foregroundStyle(.secondary) }
        }
      }
      Panel(L("规则匹配测试"),"signpost.right") {
        HStack {
          TextField(L("输入网址、域名或 IP 地址"),text:$query).inputChrome()
            .autocorrectionDisabled().onSubmit { test() }.disabled(m.probing)
          Button(m.probing ? L("测试中…") : L("发送请求")) { test() }
            .buttonStyle(CommandStyle(.primary)).actionCursor()
            .disabled(!m.running || m.rulesLocked || query.trimmed.isEmpty)
        }
        .onChange(of:query) { _ in response = "" }
        .onChange(of:m.running) { _ in response = "" }
        .onChange(of:m.busy) { _ in response = "" }
        Text(m.running ? L("发送 HEAD 请求，不含查询参数，不跟随重定向。未指定协议时使用 HTTPS。") : L("启动分流后可发送真实请求。"))
          .font(.callout).foregroundStyle(muted)
        if !query.trimmed.isEmpty {
          Text(L("预计匹配 · %@", preview)).foregroundStyle(muted).textSelection(.enabled)
        }
        if !response.isEmpty { Text(response).foregroundStyle(ice).textSelection(.enabled) }
      }
    }
    .sheet(item:$draft) { item in
      RuleEditor(plan:m.running ? m.committedPlan : m.plan, rule:item) { edited in
        var next = rules
        if let i = next.firstIndex(where: { $0.id == edited.id }) { next[i] = edited }
        else { next.append(edited) }
        commit(next)
        search = ""
      }
    }
    .alert(L("合并规则文件？"),isPresented:Binding(get: { pending != nil },set: { if !$0 { pending = nil } }),presenting:pending) { batch in
      Button(L("取消"),role:.cancel) {}
      Button(L("导入")) { commit(rules + batch.rules); search = "" }
    } message: { batch in
      Text(L("将新增 %@ 条，跳过 %@ 条重复、无效或不支持的规则。保留现有配置，不导入脚本、默认策略或其他设置。", batch.rules.count, batch.skipped))
    }
  }

  private func commit(_ items:[RoutingRule], undo: (index:Int, rule:RoutingRule)? = nil) {
    warning = ""
    m.changeRules({ $0.installRules(items) }, applied: { removed = undo })
  }
  private func pickFile() {
    let panel = NSOpenPanel()
    panel.message = L("选择 .conf、.list、.txt、.yaml 或 .yml 规则文件")
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let file = try FileHandle(forReadingFrom:url)
      defer { try? file.close() }
      pending = try RuleImport(file.read(upToCount: 4*1024*1024+1) ?? Data(), plan:m.running ? m.committedPlan : m.plan)
      warning = ""
    } catch { warning = (error as? Problem)?.errorDescription ?? L("无法读取规则文件。") }
  }
}

private struct RuleEditor: View {
  let plan: Plan
  @State var rule: RoutingRule
  let submit: (RoutingRule) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var message = ""
  var body: some View {
    VStack(alignment:.leading, spacing:16) {
      Text(plan.editableRules.contains(where: { $0.id == rule.id }) ? L("编辑规则") : L("添加规则")).font(.title2.bold())
      Picker(L("匹配"),selection:$rule.kind) {
        ForEach(RuleKind.allCases,id:\.self) { Text($0.title).tag($0) }
      }.pickerStyle(.segmented).actionCursor()
      TextField(rule.kind == .network ? L("10.20.0.0/16 或单个 IP") : L("输入匹配目标"),text:$rule.value)
        .inputChrome()
      Picker(L("策略"),selection:$rule.action) {
        ForEach(RuleAction.allCases,id:\.self) { Text($0.title).tag($0) }
      }.pickerStyle(.segmented).actionCursor()
      if !message.isEmpty { Text(message).foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button(L("取消")) { dismiss() }.buttonStyle(CommandStyle()).keyboardShortcut(.cancelAction).actionCursor()
        Button(L("保存")) {
          do {
            var checked = plan
            checked.installRules(plan.editableRules.filter { $0.id != rule.id })
            let t = try rule.target()
            guard rule.kind != .keyword || plan.capturesDomains else {
              throw Problem(L("关键词规则需要选择智能分流或全局代理，并启用代理节点。"))
            }
            if try checked.rules().contains(where: { $0.key == t.key }) { throw Problem(L("目标已存在，请编辑原规则。")) }
            rule.value = t.value
            submit(rule)
            dismiss()
          } catch { message = error.localizedDescription }
        }.buttonStyle(CommandStyle(.primary)).keyboardShortcut(.defaultAction).actionCursor().disabled(rule.value.trimmed.isEmpty)
      }
    }.padding(24).frame(width:550).background(space).preferredColorScheme(.dark)
  }
}
