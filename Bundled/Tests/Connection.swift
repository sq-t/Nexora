import Foundation

@main struct Connection {
  static func main() throws {
    let args = CommandLine.arguments
    guard getuid() != 0 else { exit(1) }
    if args[1] == "-d" {
      precondition(fcntl(3,F_GETFD) >= 0)
      let config = FileHandle.standardInput.readDataToEndOfFile()
      precondition(String(decoding:config,as:UTF8.self) == "private-data")
      try String(getpid()).write(toFile:args[2]+"/pid",atomically:true,encoding:.utf8)
      print("[TUN] Tun adapter listening at: MOCK")
      fflush(stdout)
      while true { sleep(1) }
    }
    let fd = socket(AF_UNIX,SOCK_STREAM,0)
    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of:&address.sun_path) { $0.copyBytes(from:args[1].utf8) }
    let size = socklen_t(address.sun_len)
    let result = withUnsafePointer(to:&address) {
      $0.withMemoryRebound(to:sockaddr.self,capacity:1) { connect(fd,$0,size) }
    }
    precondition(result == 0)
    let channel = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    precondition(channel.readData(ofLength:1) == Data([65]))
    let task = Process(), output = Pipe(), input = Pipe()
    task.executableURL = URL(fileURLWithPath:args[2])
    task.arguments = [args[0],args[3]]
    task.standardInput = input
    task.standardOutput = output
    task.standardError = channel
    try task.run()
    let policy = Data("split\nR192.0.2.4/32".utf8)
    var n = UInt32(policy.count).bigEndian
    let payload = withUnsafeBytes(of:&n) { Data($0) } + policy + Data("private-data".utf8)
    try input.fileHandleForWriting.write(contentsOf:payload)
    try input.fileHandleForWriting.close()
    guard String(decoding:output.fileHandleForReading.availableData,as:UTF8.self) == "READY\n" else {
      task.waitUntilExit()
      print("supervisor error",task.terminationStatus)
      exit(2)
    }
    for suffix in ["one.example","two.example"] {
      let next = Data(("split\nR198.18.0.0/16\nD" + suffix).utf8)
      var length = UInt32(next.count).bigEndian
      try channel.write(contentsOf:withUnsafeBytes(of:&length) { Data($0) } + next)
      precondition(channel.readData(ofLength:1) == Data([82]))
    }
    print("READY")
    fflush(stdout)
    _ = readLine()
    try channel.close()
    if task.isRunning { task.terminate() }
    task.waitUntilExit()
  }
}
