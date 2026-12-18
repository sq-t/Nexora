import AppKit
import Foundation

extension Model {
    func consentToDNS() async -> Bool {
        guard !Task.isCancelled, !stopping else { return false }
        let alert = NSAlert()
        alert.messageText = L("允许 Nexora 处理 DNS 查询？")
        alert.informativeText = L("macOS 同时只允许一个 DNS 代理，启用后会停用其他 DNS 代理。停止分流后，系统扩展按原 DNS 服务器转发。可在设置中移除网络配置。")
        alert.addButton(withTitle:L("允许"))
        alert.addButton(withTitle:L("取消"))
        if let window = NSApp.keyWindow {
            return await alert.beginSheetModal(for:window) == .alertFirstButtonReturn
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
    func removeNetworkPreferences() {
        guard !disabled else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await native.remove()
                UserDefaults.standard.set(false,forKey:"NXConnectOnOpen")
                report(L("已移除 Nexora 的系统网络配置。"))
            } catch { report(L("无法移除网络配置，请在系统设置中检查。"),failure:true) }
        }
    }

    func nativeFailure(_ reason:Error) {
        let message:String
        switch reason {
        case let e as Problem: message = e.localizedDescription
        case NativeError.reboot: message = L("扩展更新将在重新启动 Mac 后生效。")
        case NativeError.conflicting: message = L("已有 Nexora 连接，请先停止原连接。")
        case NativeError.unapproved: message = L("网络配置未启用。请手动启动分流并检查系统设置。")
        case NativeError.timeout: message = L("网络扩展启动超时，请检查系统设置。")
        default: message = L("无法启用网络扩展。请将 Nexora 放入「应用程序」，检查签名和系统权限。")
        }
        report(message,failure:true)
        native.stop()
        if let process, process.isRunning { process.terminate() }
    }

    func connectNative(_ task: Process, dir: URL, pipe: FileHandle, key: Data, needsDNS: Bool) -> (String)->Void {
        native.notice = { [weak self] text in self?.report(text) }
        native.ended = { [weak self] in self?.nativeFailure(NativeError.disconnected) }
        native.ready = { [weak self] in
            guard let self, self.process === task, !self.stopping else { return }
            self.running = true
            self.pending = false
            self.report(L("分流已开启，VPN 将按需连接。"))
            self.trackNodes(dir)
        }
        return native.begin(corePID:task.processIdentifier,input:pipe,key:key,needsDNS:needsDNS,manual:!automaticStart,consent:{ [weak self] in
            await self?.consentToDNS() ?? false
        },failure:{ [weak self] error in self?.nativeFailure(error) })
    }

    // The native child writes core diagnostics, which can include server
    // details. Preserve only the original allowlist and a validated VPN UUID.
    nonisolated static func nativeEvent(_ line:String) -> String? {
        guard !line.utf8.contains(0) else { return nil }
        if line.hasPrefix("NXREADY ") { return line }
        return line.withCString { ptr -> String? in
            guard let code = networkEvent(ptr) else { return nil }
            let event = String(cString:code)
            var id = [CChar](repeating:0,count:37)
            if channelID(ptr,&id) != 0 { return event + " " + String(cString:id) }
            return event == "CONNECTED" ? nil : event
        }
    }
}
