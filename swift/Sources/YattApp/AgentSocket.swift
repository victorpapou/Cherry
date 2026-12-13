import Foundation

/// The way in for the agent: a socket file in the data folder that only this
/// user can open. `Yatt --mcp` is the other end.
final class AgentSocket: @unchecked Sendable {
    static let key = "yatt.mcp"
    static let changed = Notification.Name("yatt.mcp.changed")
    static var path: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Yatt/mcp.sock").path
    }

    private let file: Int32
    private let path: String

    /// Answers each line with `handle`, on the main thread. Nil if the socket
    /// cannot be opened.
    init?(path: String = AgentSocket.path, handle: @escaping @MainActor @Sendable (Data) -> Data?) {
        signal(SIGPIPE, SIG_IGN)
        unlink(path)
        let file = socket(AF_UNIX, SOCK_STREAM, 0)
        guard file >= 0, Self.with(path, { bind(file, $0, $1) }) == 0 else {
            close(file)
            return nil
        }
        chmod(path, 0o600)
        guard listen(file, 8) == 0 else {
            close(file)
            return nil
        }
        self.file = file
        self.path = path
        Thread.detachNewThread {
            while true {
                let peer = accept(file, nil, nil)
                guard peer >= 0 else { return }
                var user = uid_t(0), group = gid_t(0)
                guard getpeereid(peer, &user, &group) == 0, user == getuid() else {
                    close(peer)
                    continue
                }
                Thread.detachNewThread {
                    defer { close(peer) }
                    while let line = Self.readLine(peer) {
                        let answer = DispatchQueue.main.sync { MainActor.assumeIsolated { handle(line) } }
                        // A notification gets an empty line, so the bridge is not left waiting.
                        guard Self.writeLine(answer ?? Data(), to: peer) else { return }
                    }
                }
            }
        }
    }

    func stop() {
        shutdown(file, SHUT_RDWR)
        close(file)
        unlink(path)
    }

    /// One exchange with the app; nil when nobody listens.
    static func ask(_ line: Data, path: String = AgentSocket.path) -> Data? {
        let file = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(file) }
        guard file >= 0, with(path, { connect(file, $0, $1) }) == 0, writeLine(line, to: file) else { return nil }
        return readLine(file)
    }

    /// `Yatt --mcp`: lines from the agent to the app and back. With the app
    /// closed it still answers, and says so to every call.
    static func bridge() {
        signal(SIGPIPE, SIG_IGN)
        while let text = Swift.readLine(strippingNewline: true) {
            let line = Data(text.utf8)
            let answer = ask(line) ?? AgentProtocol.reply(to: line) { _, _ in
                throw AgentProtocol.Failure(AgentProtocol.closed)
            }
            if let answer, !answer.isEmpty {
                FileHandle.standardOutput.write(answer + Data([10]))
            }
        }
    }

    private static func with(_ path: String, _ use: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use($0, size) }
        }
    }

    private static func readLine(_ file: Int32) -> Data? {
        var line = Data(), byte: UInt8 = 0
        while read(file, &byte, 1) == 1 {
            if byte == 10 { return line }
            line.append(byte)
            if line.count > 4_000_000 { return nil }
        }
        return nil
    }

    private static func writeLine(_ data: Data, to file: Int32) -> Bool {
        var rest = data + Data([10])
        while !rest.isEmpty {
            let sent = rest.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
            guard sent > 0 else { return false }
            rest.removeFirst(sent)
        }
        return true
    }
}
