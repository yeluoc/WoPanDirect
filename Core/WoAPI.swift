import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WoFile: Identifiable {
    public let id: String          // 文件或目录 ID（下载用 fid 优先）
    public let fid: String         // GetDownloadUrl 需要的 fid
    public let name: String
    public let isFolder: Bool
    public let sizeText: String

    public init(id: String, fid: String, name: String, isFolder: Bool, sizeText: String) {
        self.id = id
        self.fid = fid
        self.name = name
        self.isFolder = isFolder
        self.sizeText = sizeText
    }
}

public struct WoListing {
    public let files: [WoFile]
    /// 哪一组接口 + 参数探测成功，便于日志里确认协议
    public let combo: String
}

public final class WoAPI {

    public enum APIError: LocalizedError {
        case badPayload(String)
        case noDownloadURL
        public var errorDescription: String? {
            switch self {
            case .badPayload(let d): return "返回结构无法解析：\(d)"
            case .noDownloadURL: return "没有拿到下载直链"
            }
        }
    }

    private let dispatcher: WoDispatcher
    private var latchedCombo: (key: String, params: [String: String])?

    public init(auth: WoDispatcher.Auth) {
        self.dispatcher = WoDispatcher(auth: auth)
    }

    public var clientId: String { dispatcher.auth.clientId }

    // MARK: - 目录列表（接口参数做运行时探测，第一组成功即锁存）

    public func list(directoryId: String, pageNum: Int = 0) throws -> WoListing {
        let combos: [(String, [String: String])] = [
            ("QueryAllFiles",  ["clientId": clientId, "directoryId": directoryId, "pageNum": "\(pageNum)", "pageSize": "30"]),
            ("QueryAllFiles",  ["clientId": clientId, "directoryId": directoryId.isEmpty ? "0" : directoryId, "pageNum": "\(pageNum)", "pageSize": "30"]),
            ("QueryDirectorys", ["clientId": clientId, "directoryId": directoryId, "pageNum": "\(pageNum)", "pageSize": "30"]),
            ("QueryDirectorys", ["clientId": clientId, "id": directoryId, "pageNum": "\(pageNum)", "pageSize": "30"]),
            ("QueryAllFiles",  ["clientId": clientId, "parentId": directoryId, "pageNum": "\(pageNum)", "pageSize": "30"]),
        ]

        var candidates = combos
        if let latched = latchedCombo {
            candidates.insert((latched.key, latched.params), at: 0)
        }

        var lastError: Error?
        for (key, params) in candidates {
            let typed: [String: Any] = params.mapValues { value -> Any in
                if let n = Int(value) { return n }
                return value
            }
            do {
                let value = try dispatcher.call(key, typed)
                let files = Self.extractFiles(from: value)
                if !files.isEmpty || Self.looksLikeFileContainer(value) {
                    latchedCombo = (key, params)
                    return WoListing(files: files, combo: "\(key) \(params)")
                }
                lastError = APIError.badPayload("\(key) 返回里没有文件字段")
            } catch {
                lastError = error
                if case WoPanError.rspFailure(let code, _) = error, code == "1001" {
                    throw error   // 未登录，不用再试别的组合
                }
            }
        }
        throw lastError ?? APIError.badPayload("所有候选接口都没成功")
    }

    public func downloadURL(fid: String) throws -> URL? {
        let value = try dispatcher.call("GetDownloadUrl", [
            "clientId": clientId,
            "fidList": [fid],
            "spaceType": "-1",
            "isWatermarkedImage": 0
        ])
        return Self.extractDownloadURL(from: value)
    }

    // MARK: - 解析

    static func looksLikeFileContainer(_ value: Any) -> Bool {
        if let dict = value as? [String: Any] {
            for key in ["files", "fileList", "list", "dataList"] {
                if dict[key] is [Any] { return true }
            }
        }
        return value is [Any]
    }

    static func extractFiles(from value: Any) -> [WoFile] {
        var array: [Any] = []
        if let list = value as? [Any] {
            array = list
        } else if let dict = value as? [String: Any] {
            for key in ["files", "fileList", "list", "dataList"] {
                if let list = dict[key] as? [Any] { array = list; break }
            }
        }
        return array.compactMap { item in
            guard let dict = item as? [String: Any] else { return nil }
            let name = (dict["fileName"] as? String) ?? (dict["name"] as? String) ?? ""
            guard !name.isEmpty else { return nil }
            let id = (dict["id"] as? String) ?? (dict["fileId"] as? String) ?? ""
            let fid = (dict["fid"] as? String) ?? id
            let type = "\(dict["type"] ?? dict["fileType"] ?? "")"
            let size = (dict["fileSize"] as? String) ?? (dict["size"] as? String) ?? ""
            return WoFile(id: id, fid: fid, name: name, isFolder: type == "0", sizeText: size)
        }
    }

    static func extractDownloadURL(from value: Any) -> URL? {
        var text: String?
        if let list = value as? [Any], let first = list.first as? [String: Any] {
            text = (first["downloadUrl"] as? String) ?? (first["url"] as? String)
        } else if let dict = value as? [String: Any] {
            text = (dict["downloadUrl"] as? String) ?? (dict["url"] as? String)
            if text == nil, let list = dict["list"] as? [Any], let first = list.first as? [String: Any] {
                text = (first["downloadUrl"] as? String) ?? (first["url"] as? String)
            }
        }
        guard var string = text, !string.isEmpty else { return nil }
        string = string.removingPercentEncoding ?? string
        string = string.replacingOccurrences(of: "+", with: "%2B")
        return URL(string: string)
    }
}