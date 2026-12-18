import Foundation

@main struct Verify {
    @MainActor static func main() throws {
        let certificate = try String(contentsOfFile:"build/demo.pem",encoding:.utf8)
        var plan = Plan()
        plan.manual = "trojan://example@127.0.0.1:23456#Test"
        for i in 1...5 {
            let file = "client\ndev tun\nremote 127.0.0.1 1194 udp\nauth-user-pass\nremote-cert-tls server\n<ca>\n" + certificate + "</ca>"
            var t = Tunnel(name:"Office \(i)",raw:file,targets:"git\(i).corp.lan 10.\(i).0.0/16")
            t.username = "user"
            t.password = "secret-not-for-extension"
            plan.tunnels.append(t)
        }
        for mode in RoutingPolicy.allCases {
            plan.policy = mode
            let routes = try plan.networkHeader()
            let policy = try Policy(Data(routes.dropFirst(4)))
            precondition(policy.networks.count == 6 && policy.suffixes.count == 5)
            precondition(policy.allDomains == (mode != .direct))
            let configuration = try plan.configuration()
            let config = try JSONSerialization.jsonObject(with:configuration) as! Object
            precondition(config["tun"] == nil && config["mixed-port"] == nil)
            precondition(!String(decoding:routes,as:UTF8.self).contains("secret-not-for-extension"))
            let transport = try Session.input(routes + configuration,key:Session.key())
            precondition(transport.count == 36 + routes.count + configuration.count)
            try configuration.write(to:URL(fileURLWithPath:"build/native/\(mode).json"))
        }
        print("PASS · five VPN profiles, all three policies, no raw TUN, credential isolation")
        let model = Model { _ in fatalError("Verification build attempted to save") }
        model.load { _ in plan }
        model.start(true)
        precondition(model.error && model.process == nil && !model.busy && !model.pending)
        let event = Model.nativeEvent("level=warning msg=\"dial VPN-\(plan.tunnels[0].id.uuidString) OpenVPN AUTH_FAILED secret\"")
        precondition(event == "AUTH " + plan.tunnels[0].id.uuidString)
        precondition(Model.nativeEvent("READY") == nil && Model.nativeEvent("WAIT") == nil)
        print("PASS · unsigned routing guard and native event redaction")
    }
}
