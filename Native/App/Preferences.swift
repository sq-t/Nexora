import SwiftUI

struct NetworkPreferences: View {
    @ObservedObject var model: Model
    @AppStorage("NXConnectOnOpen") private var automatic = false
    @State private var confirming = false
    var body: some View {
        if Vault.verification {
            Label(L("此构建仅用于验证。启用分流需要正式签名和网络扩展权限。"),systemImage:"info.circle")
                .foregroundStyle(muted).font(.callout)
        } else {
        VStack(alignment:.leading,spacing:7) {
            Toggle(isOn:$automatic) {
                Text(L("打开时自动连接")).frame(maxWidth:.infinity,alignment:.leading)
            }.toggleStyle(.switch).actionCursor()
            Text(L("仅使用已批准的网络配置。首次连接请手动启动分流。"))
                .foregroundStyle(muted).font(.callout)
            Button(L("移除系统网络配置…")) { confirming = true }
                .buttonStyle(.borderless).actionCursor().disabled(model.disabled)
                .alert(L("移除 Nexora 网络配置？"),isPresented:$confirming) {
                    Button(L("取消"),role:.cancel) {}
                    Button(L("移除"),role:.destructive) { model.removeNetworkPreferences() }
                } message: {
                    Text(L("移除系统中的透明代理和 DNS 代理，关闭自动连接。保留所有 VPN、订阅和规则。"))
                }
        }
        }
    }
}
