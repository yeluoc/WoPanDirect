import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum WoPanError: LocalizedError {
    case badResponse(String)
    case rspFailure(code: String, desc: String)
    case decryptFailed

    public var errorDescription: String? {
        switch self {
        case .badResponse(let detail): return "响应异常：\(detail)"
        case .rspFailure(let code, let desc): return "接口返回 \(code)：\(desc)"
        case .decryptFailed: return "响应解密失败"
        }
    }
}

/// 联通云盘 `dispatcher` 协议层（已用真实接口验证，见 tests/）。
///
/// 请求：`POST https://panservice.mail.wo.cn/wohome/dispatcher`
/// body.header = { key, resTime, reqSeq, channel, version, sign }
///   sign = md5(key + resTime + reqSeq + channel + version)
/// body.body   = { param, secret: true, secretType, clientId }
///   param = AES-128-CBC(PKCS7, json) / base64
/// 响应：RSP.DATA 用同一个 key 解密后才是真正的 JSON。
///
/// 两种加密身份：
/// - 匿名：secretType = ClientSecret，key = `clientSecretKey`（固定串）；
/// - 登录：secretType = TokenSecret，key = token 前 16 位，且请求头带 accesstoken。
public final class WoDispatcher {

    public struct Auth {
        public enum Kind { case anonymous, token }
        public let kind: Kind
        public let clientId: String
        public let token: String?

        public init(kind: Kind, clientId: String, token: String? = nil) {
            self.kind = kind
            self.clientId = clientId
            self.token = token
        }

        public static func anonymous(clientId: String = WoEnv.shareClientId) -> Auth {
            Auth(kind: .anonymous, clientId: clientId)
        }

        public static func token(_ token: String, clientId: String) -> Auth {
            Auth(kind: .token, clientId: clientId, token: token)
        }

        var secretType: String { kind == .anonymous ? "ClientSecret" : "TokenSecret" }
        var secretKey: String {
            switch kind {
            case .anonymous: return WoEnv.clientSecretKey
            case .token: return String((token ?? "").prefix(16))
            }
        }
    }

    public let auth: Auth
    private let session: URLSession

    public init(auth: Auth, session: URLSession = .shared) {
        self.auth = auth
        self.session = session
    }

    /// 调用一个接口，返回解密后的 JSON（数组或对象）。
    public func call(_ key: String, _ param: [String: Any]) throws -> Any {
        let request = try makeRequest(key, param)

        let semaphore = DispatchSemaphore(value: 0)
        var resultData: Data?
        var resultError: Error?
        session.dataTask(with: request) { data, _, error in
            resultData = data
            resultError = error
            semaphore.signal()
        }.resume()
        semaphore.wait()

        if let resultError { throw resultError }
        guard let data = resultData else { throw WoPanError.badResponse("响应为空") }
        return try decodeResponse(data)
    }

    /// 只构造请求（不发送）。便于在受限环境用外部工具回放，也便于单元测试。
    public func makeRequest(_ key: String, _ param: [String: Any]) throws -> URLRequest {
        let resTime = Int(Date().timeIntervalSince1970 * 1000)
        let reqSeq = Int.random(in: 10000...99999)
        let channel = WoEnv.channel
        let sign = MD5.hex("\(key)\(resTime)\(reqSeq)\(channel)\(WoEnv.version)")

        let json = try JSONSerialization.data(withJSONObject: param, options: [])
        guard let paramText = String(data: json, encoding: .utf8) else {
            throw WoPanError.badResponse("param 编码失败")
        }
        let encrypted = AESCBC.encryptBase64(paramText, key: auth.secretKey, iv: WoEnv.iv)

        let envelope: [String: Any] = [
            "header": ["key": key, "resTime": resTime, "reqSeq": reqSeq, "channel": channel,
                       "version": WoEnv.version, "sign": sign],
            "body": ["param": encrypted, "secret": true, "secretType": auth.secretType, "clientId": auth.clientId]
        ]

        var request = URLRequest(url: WoEnv.dispatcherURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue(WoEnv.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(WoEnv.appVersion, forHTTPHeaderField: "x-yp-app-version")
        request.setValue(auth.token ?? "", forHTTPHeaderField: "accesstoken")
        request.setValue("https://pan.wo.cn/", forHTTPHeaderField: "Referer")
        request.httpBody = try JSONSerialization.data(withJSONObject: envelope, options: [])
        return request
    }

    /// 解外层信封、校验 RSP_CODE、解密 RSP.DATA。
    public func decodeResponse(_ data: Data) throws -> Any {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WoPanError.badResponse("无法解析外层 JSON")
        }
        guard let rsp = raw["RSP"] as? [String: Any] else {
            throw WoPanError.badResponse(String(describing: raw))
        }
        let code = String(describing: rsp["RSP_CODE"] ?? "")
        guard code == "0000" else {
            throw WoPanError.rspFailure(code: code, desc: String(describing: rsp["RSP_DESC"] ?? ""))
        }
        guard let dataField = rsp["DATA"] else { return [String: Any]() }
        if let text = dataField as? String, !text.isEmpty {
            guard let plain = AESCBC.decryptBase64ToString(text, key: auth.secretKey, iv: WoEnv.iv) else {
                throw WoPanError.decryptFailed
            }
            return try JSONSerialization.jsonObject(with: Data(plain.utf8), options: [.fragmentsAllowed])
        }
        return dataField
    }

    // MARK: - 业务封装

    public struct ShareInfo {
        public let nickName: String
        public let invalidTime: String
        public let raw: [String: Any]
    }

    public struct ShareNode {
        public let id: String
        public let name: String
        public let type: String      // "0" 目录 / "1" 文件
        public let shareId: String
        public let shareCode: String
    }

    public func shareInfo(shareId: String) throws -> ShareInfo {
        let value = try call("QueryShareInfo", ["shareId": shareId])
        let dict = value as? [String: Any] ?? [:]
        return ShareInfo(nickName: dict["nickName"] as? String ?? "",
                         invalidTime: dict["invalidTime"] as? String ?? "",
                         raw: dict)
    }

    public func shareRoot(shareId: String, shareCode: String) throws -> [ShareNode] {
        let value = try call("ShareFileDetail", ["shareId": shareId, "clientId": auth.clientId, "shareCode": shareCode])
        let list = value as? [[String: Any]] ?? []
        return list.map {
            ShareNode(id: $0["id"] as? String ?? "",
                      name: $0["fileName"] as? String ?? "",
                      type: $0["type"] as? String ?? "",
                      shareId: $0["shareId"] as? String ?? "",
                      shareCode: $0["shareCode"] as? String ?? "")
        }
    }
}

public enum WoEnv {
    public static let dispatcherURL = URL(string: "https://panservice.mail.wo.cn/wohome/dispatcher")!
    public static let shareClientId = "1001000035"
    public static let webClientId = "1001000021"
    /// 网页端 ClientSecret 加密 key（已实测可解出 QueryShareInfo 请求与响应）。
    public static let clientSecretKey = "XFmi9GS2hzk98jGX"
    public static let iv = "wNSOYIB1k1DjY5lA"
    public static let channel = "wohome"
    public static let version = ""
    public static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
    public static let appVersion = "5g-h5"
}