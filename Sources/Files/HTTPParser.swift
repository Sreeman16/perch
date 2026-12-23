import SwiftUI

/// Reads one HTTP request from a stream of bytes. Bodies come through in pieces, so large files never sit in memory.
struct HTTPParser {
    struct Head: Equatable {
        var method: String, path: String, query: [String: String], length: Int64?, chunked: Bool, close: Bool, expect: Bool
    }
    enum Event: Equatable { case head(Head), body(Data), end, bad }
    private var buffer = Data(), left: Int64 = 0, chunk = -1, state = 0  // 0 head, 1 fixed body, 2 chunked
    mutating func feed(_ d: Data) -> [Event] {
        buffer.append(d)
        var out: [Event] = []
        while true {
            switch state {
            case 0:
                guard let r = buffer.range(of: Data("\r\n\r\n".utf8)) else { return buffer.count > 64_000 ? out + [.bad] : out }
                guard let h = Self.head(String(decoding: buffer[..<r.lowerBound], as: UTF8.self)) else { return out + [.bad] }
                buffer = Data(buffer[r.upperBound...])
                out.append(.head(h))
                if h.chunked {
                    state = 2
                    chunk = -1
                } else if let n = h.length, n > 0 {
                    left = n
                    state = 1
                } else {
                    out.append(.end)
                }
            case 1:
                guard !buffer.isEmpty else { return out }
                let n = Int(min(left, Int64(buffer.count)))
                out.append(.body(Data(buffer.prefix(n))))
                buffer = Data(buffer.dropFirst(n))
                left -= Int64(n)
                if left == 0 {
                    state = 0
                    out.append(.end)
                }
            default:
                if chunk == -1 {
                    guard let r = buffer.range(of: Data("\r\n".utf8)) else { return buffer.count > 1024 ? out + [.bad] : out }
                    guard
                        let n = Int(
                            String(decoding: buffer[..<r.lowerBound], as: UTF8.self).split(separator: ";").first?.trimmingCharacters(
                                in: .whitespaces) ?? "", radix: 16), n >= 0, n < 1 << 40
                    else { return out + [.bad] }
                    buffer = Data(buffer[r.upperBound...])
                    chunk = n
                    if n == 0 { chunk = -2 }
                }
                if chunk == -2 {
                    guard buffer.count >= 2 else { return out }
                    buffer = Data(buffer.dropFirst(2))
                    state = 0
                    out.append(.end)
                    continue
                }
                if chunk > 0 {
                    guard !buffer.isEmpty else { return out }
                    let n = min(chunk, buffer.count)
                    out.append(.body(Data(buffer.prefix(n))))
                    buffer = Data(buffer.dropFirst(n))
                    chunk -= n
                }
                if chunk == 0 {
                    guard buffer.count >= 2 else { return out }
                    buffer = Data(buffer.dropFirst(2))
                    chunk = -1
                }
            }
        }
    }
    static func head(_ s: String) -> Head? {
        let l = s.components(separatedBy: "\r\n")
        let f = l[0].split(separator: " ")
        guard f.count == 3, f[2].hasPrefix("HTTP/1."), let u = URLComponents(string: String(f[1])) else { return nil }
        var h: [String: String] = [:]
        for x in l.dropFirst() {
            guard let c = x.firstIndex(of: ":") else { return nil }
            h[x[..<c].lowercased()] = x[x.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let n = h["content-length"].map { Int64($0) }
        if let n, n == nil || n! < 0 { return nil }
        return Head(
            method: String(f[0]), path: u.path,
            query: Dictionary((u.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a }), length: n ?? nil,
            chunked: h["transfer-encoding"]?.lowercased() == "chunked", close: h["connection"]?.lowercased() == "close",
            expect: h["expect"]?.lowercased() == "100-continue")
    }
}
