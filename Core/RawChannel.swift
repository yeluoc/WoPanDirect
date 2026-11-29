import Foundation
import Network
import Security

/// 免流通道：不经过系统代理，自己建 TLS 连接。
///
/// 规则来自 `svpn.json` 的语义：把目标改投到指定 IP，但 **TLS SNI 与 Host 仍用原始域名**，
/// 这样运营商看到的是「连到免流 IP 上的白名单域名」，而证书链也因为 SNI 正确而校验通过。
public enum RawChannel {

    public enum ChannelError: LocalizedError {
        case badURL
        case connectFailed(String)
        case tlsFailed(String)
        case httpStatus(Int)
        case emptyBody

        public var errorDescription: String? {
            switch self {
            case .badURL: return "下载地址不合法"
            case .connectFailed(let d): return "连接失败：\(d)"
            case .tlsFailed(let d): return "TLS 握手失败：\(d)"
            case .httpStatus(let c): return "服务器返回 HTTP \(c)"
            case .emptyBody: return "响应体为空"
            }
        }
    }

    /// - Parameters:
    ///   - url: 原始下载直链（域名形式）
    ///   - rewriteIP: 改投的 IP，来自 `svpn.json` 的 `core.https.ip`
    ///   - extraHeaders: 额外注入的请求头（例如 `X-T5-Auth`）
    public static func download(url: URL,
                                rewriteIP: String?,
                                extraHeaders: [String: String] = [:],
                                to destination: URL,
                                progress: @escaping (Int64) -> Void) async throws -> Int64 {
        guard let host = url.host else { throw ChannelError.badURL }
        let path = url.path.isEmpty ? "/" : url.path
        let query = url.query.map { "?\($0)" } ?? ""
        let port: UInt16 = UInt16(url.port ?? 443)

        var request = "GET \(path)\(query) HTTP/1.1\r\n"
        request += "Host: \(host)\r\n"
        request += "User-Agent: \(WoEnv.userAgent)\r\n"
        request += "Accept: */*\r\n"
        request += "Connection: close\r\n"
        for (key, value) in extraHeaders { request += "\(key): \(value)\r\n" }
        request += "\r\n"

        let endpointHost = rewriteIP?.isEmpty == false ? rewriteIP! : host
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, host)
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .tlsv12)

        let parameters = NWParameters(tls: tlsOptions)
        let connection = NWConnection(host: NWEndpoint.Host(endpointHost),
                                      port: NWEndpoint.Port(rawValue: port) ?? 443,
                                      using: parameters)

        let queue = DispatchQueue(label: "com.zaka.wopan.raw")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            connection.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    cont.resume()
                case .failed(let error):
                    resumed = true
                    cont.resume(throwing: ChannelError.connectFailed(error.localizedDescription))
                case .cancelled:
                    resumed = true
                    cont.resume(throwing: ChannelError.connectFailed("连接被取消"))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(request.utf8), completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: ChannelError.connectFailed(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: destination) else {
            connection.cancel()
            throw ChannelError.connectFailed("无法写入本地文件")
        }
        defer { try? handle.close() }

        var buffer = Data()
        var headerParsed = false
        var expected: Int64 = -1
        var written: Int64 = 0

        while true {
            let (chunk, isComplete) = try await receive(connection)
            if let chunk, !chunk.isEmpty {
                buffer.append(chunk)
                if !headerParsed, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let headData = buffer[..<range.lowerBound]
                    let head = String(decoding: headData, as: UTF8.self)
                    guard let statusLine = head.split(separator: "\r\n").first else {
                        throw ChannelError.emptyBody
                    }
                    let parts = statusLine.split(separator: " ")
                    let code = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
                    guard (200...299).contains(code) else {
                        connection.cancel()
                        throw ChannelError.httpStatus(code)
                    }
                    for line in head.split(separator: "\r\n").dropFirst() {
                        let lower = line.lowercased()
                        if lower.hasPrefix("content-length:") {
                            expected = Int64(line.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? -1
                        }
                    }
                    buffer = Data(buffer[range.upperBound...])
                    headerParsed = true
                }
                if headerParsed, !buffer.isEmpty {
                    try handle.write(contentsOf: buffer)
                    written += Int64(buffer.count)
                    progress(written)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if isComplete { break }
        }
        connection.cancel()
        if expected > 0 && written < expected {
            throw ChannelError.connectFailed("连接提前结束：收到 \(written)/\(expected) 字节")
        }
        return written
    }

    private static func receive(_ connection: NWConnection) async throws -> (Data?, Bool) {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data?, Bool), Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: ChannelError.connectFailed(error.localizedDescription))
                } else {
                    cont.resume(returning: (data, isComplete))
                }
            }
        }
    }
}