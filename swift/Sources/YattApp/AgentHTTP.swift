import Foundation

/// The same server over HTTP on a local port, for agents that want an
/// address rather than a command. Loopback only; a page in a browser is
/// turned away by its Origin.
final class AgentHTTP: @unchecked Sendable {
    static let port: UInt16 = 8737
    static var address: String { "http://127.0.0.1:\(port)/mcp" }

    private let file: Int32

    /// Nil when the port is taken.
    init?(port: UInt16 = AgentHTTP.port, handle: @escaping @MainActor @Sendable (Data) -> Data?) {
        signal(SIGPIPE, SIG_IGN)
        let file = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(file, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(file, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard file >= 0, bound == 0, listen(file, 8) == 0 else {
            close(file)
            return nil
        }
        self.file = file
        Thread.detachNewThread {
            while true {
                let peer = accept(file, nil, nil)
                guard peer >= 0 else { return }
                Thread.detachNewThread {
                    Self.serve(peer, handle)
                    close(peer)
                }
            }
        }
    }

    func stop() {
        shutdown(file, SHUT_RDWR)
        close(file)
    }

    private static func serve(_ peer: Int32, _ handle: @escaping @MainActor @Sendable (Data) -> Data?) {
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var got = Data()
        var piece = [UInt8](repeating: 0, count: 16_384)
        func more() -> Bool {
            let count = read(peer, &piece, piece.count)
            guard count > 0, got.count < 4_000_000 else { return false }
            got.append(contentsOf: piece[0..<count])
            return true
        }
        let gap = Data("\r\n\r\n".utf8)
        while got.range(of: gap) == nil { guard more() else { return } }
        let split = got.range(of: gap)!
        let head = String(decoding: got[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        var fields: [String: String] = [:]
        for line in head.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { fields[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        let host = fields["host"]?.split(separator: ":").first.map(String.init)
        guard fields["origin"] == nil, host == "127.0.0.1" || host == "localhost" else {
            return answer(peer, "403 Forbidden")
        }
        guard head.first?.hasPrefix("POST /mcp") == true else { return answer(peer, "405 Method Not Allowed") }
        let length = Int(fields["content-length"] ?? "") ?? 0
        guard length > 0, length < 4_000_000 else { return answer(peer, "411 Length Required") }
        var body = Data(got[split.upperBound...])
        got = Data()
        while body.count + got.count < length { guard more() else { return } }
        body.append(got)
        let request = body
        let reply = DispatchQueue.main.sync { MainActor.assumeIsolated { handle(request) } }
        guard let reply else { return answer(peer, "202 Accepted") }
        answer(peer, "200 OK", reply)
    }

    private static func answer(_ peer: Int32, _ status: String, _ body: Data = Data()) {
        var rest = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        rest.append(body)
        while !rest.isEmpty {
            let sent = rest.withUnsafeBytes { write(peer, $0.baseAddress, $0.count) }
            guard sent > 0 else { return }
            rest.removeFirst(sent)
        }
    }
}
