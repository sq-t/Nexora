import Foundation

func question(_ name:String, type:UInt8 = 1) -> Data {
    var data = Data([0xab,0xcd,1,0,0,1,0,0,0,0,0,0])
    for label in name.split(separator:".") {
        data.append(UInt8(label.utf8.count))
        data += label.utf8
    }
    return data + Data([0,0,type,0,1])
}

@main struct Integration {
    static func main() async throws {
        signal(SIGPIPE,SIG_IGN)
        setbuf(stdout,nil)
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = root.appendingPathComponent("build/native/mihomo")
        child.arguments = ["-d",args[1],"nexora-native"]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.standardError
        let config:[String:Any] = ["allow-lan":false, "mode":"rule", "rules":["DOMAIN-SUFFIX,corp.invalid,Office","IP-CIDR,127.0.0.1/32,DIRECT,no-resolve","MATCH,REJECT"],
            "proxies":[["name":"Office","type":"http","server":"127.0.0.1","port":Int(args[4])!]],"log-level":"error",
            "dns":["enable":true, "enhanced-mode":"fake-ip","fake-ip-range":"198.18.0.1/16","ipv6":false,"nameserver":["127.0.0.1"]]]
        let routes = Data("split\nR198.18.0.0/16\nDcorp.invalid\nR10.0.0.0/8\nRfc00::/7".utf8)
        let key = Session.key()
        let bytes = try Session.input(routes.framed + JSONSerialization.data(withJSONObject:config,options:.withoutEscapingSlashes), key:key)
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        try input.fileHandleForWriting.write(contentsOf:bytes)
        var buffer = ""
        while !buffer.contains("NXREADY ") || buffer.last != "\n" {
            let b = output.fileHandleForReading.availableData
            if b.isEmpty { child.waitUntilExit(); print("child exit",child.terminationStatus,buffer); throw NativeError.disconnected }
            buffer += String(decoding:b,as:UTF8.self)
        }
        let line = String(buffer.split(separator:"\n").first {$0.hasPrefix("NXREADY ")}!)
        print("core ready")
        let session = try Session(options:Session(line:line,token:key,corePID:child.processIdentifier).options)
        var invalid = session.options
        invalid["nxPin"] = Session.key() as NSData
        for wrong in [try Session(line:line,token:Session.key(),corePID:child.processIdentifier),try Session(options:invalid)] {
            do { _ = try await Stream.connect(wrong,.control); fatalError("invalid peer accepted") } catch {}
        }
        let control = try await Stream.connect(session,.control)
        print("authenticated")
        let policy = try await Policy(control.frame(limit:1<<20))
        let q = question("intranet.corp.invalid")
        let matches = try policy.handles(q)
        let misses = try policy.handles(question("othercorp.invalid"))
        precondition(matches && !misses && policy.networks.count == 3)
        for bad in ["split\nR0.0.0.0/0", "split\nR::/1", "domains\nR10.0.0.0/8", "split\nDcorp.invalid", "split\nR10.0.0.1/32\nXinvalid"] {
            do { _ = try Policy(Data(bad.utf8)); fatalError("bad route accepted") } catch {}
        }
        print("PASS · session certificate and token validation, bounded route handover and scoped DNS")
        let dns = try await Stream.connect(session,.dns)
        try await dns.send(q.framed)
        let response = try await dns.frame(limit:65535)
        precondition(response.suffix(4).starts(with:[198,18]) && response.prefix(2) == q.prefix(2))
        print("PASS · native DNS through the real core, no external address lookup")
        let msg = Data("Nexora".utf8)
        let fake = response.suffix(4).map { String($0) }.joined(separator:".")
        let routed = try await Stream.connect(session,.tcp)
        try await routed.send(Address(fake,443).encode().framed + msg)
        let received = try await routed.exact(msg.count)
        precondition(received == msg)
        print("PASS · fake IP maps back to the correct domain and designated local CONNECT proxy")
        let all = try Policy(Data("domains\nR198.18.0.0/16\nDcorp.lan".utf8))
        for (name,expected) in [("intranet.corp.lan",true),("public.invalid",true),("printer.lan",false),("localhost",false)] {
            let answer = try all.handles(question(name))
            precondition(answer == expected)
        }
        for name in ["::1","192.0.2.1","host.invalid"] {
            let original = Address(name,443)
            let (restored,data) = try Address.decode(original.encode()+msg)
            precondition(restored == original && msg == data)
        }
        print("PASS · local DNS exclusions, VPN priority and IPv4/IPv6/hostname framing")
        let tcp = try await Stream.connect(session,.tcp)
        try await tcp.send(Address("127.0.0.1",UInt16(args[2])!).encode().framed + msg)
        let reply = try await tcp.exact(msg.count)
        precondition(reply == msg)
        let udp = try await Stream.connect(session,.udp)
        let addr = Address("127.0.0.1",UInt16(args[3])!)
        try await udp.send((addr.encode()+msg).framed)
        let (endpoint, payload) = try await Address.decode(udp.frame(limit:65554))
        precondition(endpoint == addr && payload == msg)
        print("PASS · TCP and UDP via local echo endpoints")
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
        let lost = try? await control.receive()
        precondition(lost?.isEmpty != false)
        print("PASS · closing app input revokes the core session")
    }
}
