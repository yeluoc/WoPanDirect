import Foundation
import SwiftUI

@MainActor
final class SessionStore: ObservableObject {

    @Published var token: String?
    @Published var clientId: String
    @Published var files: [WoFile] = []
    @Published var busy = false
    @Published var log: String = ""
    @Published var freeChannel: Bool {
        didSet { UserDefaults.standard.set(freeChannel, forKey: Self.freeChannelKey) }
    }

    static let freeChannelKey = "useFreeChannel"
    private static let tokenKey = "wopanToken"
    private static let clientIdKey = "wopanClientId"

    init() {
        token = UserDefaults.standard.string(forKey: Self.tokenKey)
        clientId = UserDefaults.standard.string(forKey: Self.clientIdKey) ?? "1001000021"
        freeChannel = UserDefaults.standard.bool(forKey: Self.freeChannelKey)
    }

    var isLoggedIn: Bool { token?.isEmpty == false }

    func saveLogin(token: String, clientId: String?) {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        self.token = clean
        UserDefaults.standard.set(clean, forKey: Self.tokenKey)
        if let clientId, !clientId.isEmpty {
            self.clientId = clientId
            UserDefaults.standard.set(clientId, forKey: Self.clientIdKey)
        }
        note("已保存登录态：token 长度 \(clean.count)，clientId \(self.clientId)")
    }

    func logout() {
        token = nil
        files = []
        UserDefaults.standard.removeObject(forKey: Self.tokenKey)
        note("已清除登录态")
    }

    private func api() throws -> WoAPI {
        guard let token, !token.isEmpty else { throw WoAPI.APIError.badPayload("还没有登录") }
        return WoAPI(auth: .token(token, clientId: clientId))
    }

    func note(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        log = "[\(stamp)] \(line)\n" + log
    }

    // MARK: - 列表

    func refresh(directoryId: String = "") async {
        busy = true
        defer { busy = false }
        do {
            let api = try api()
            let dir = directoryId
            let listing = try await Task.detached { try api.list(directoryId: dir) }.value
            files = listing.files
            note("列表成功，命中 \(listing.combo)，共 \(listing.files.count) 项")
        } catch {
            note("列表失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 下载

    func download(_ file: WoFile) async {
        busy = true
        defer { busy = false }
        do {
            let api = try api()
            let fid = file.fid
            note("取直链：\(file.name) fid=\(fid)")
            guard let url = try await Task.detached { try api.downloadURL(fid: fid) }.value else {
                note("没有拿到直链")
                return
            }
            note("直链：\(url.absoluteString.prefix(120))…")

            let safeName = file.name.replacingOccurrences(of: "/", with: "_")
            let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(safeName)

            if freeChannel {
                let rewrite: String? = FreeFlowRule.rewriteIP
                let headers = ["X-T5-Auth": "683556433"]
                note("走免流通道：改投 \(rewrite)（SNI 保持 \(url.host ?? "-")）")
                let bytes = try await RawChannel.download(url: url, rewriteIP: rewrite,
                                                          extraHeaders: headers, to: destination) { _ in }
                note("下载完成，\(bytes) 字节 → \(safeName)")
            } else {
                note("走直连下载（不免流）")
                let (temp, _) = try await URLSession.shared.download(from: url)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temp, to: destination)
                let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
                let size = (attrs?[.size] as? Int) ?? 0
                note("下载完成，\(size) 字节 → \(safeName)")
            }
        } catch {
            note("下载失败：\(error.localizedDescription)")
        }
    }
}