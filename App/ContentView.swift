import SwiftUI

@main
struct WoPanApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {

    @StateObject private var store = SessionStore()
    @State private var showLogin = false

    var body: some View {
        NavigationStack {
            List {
                Section("登录状态") {
                    HStack {
                        Text(store.isLoggedIn ? "已登录" : "未登录")
                            .foregroundStyle(store.isLoggedIn ? .green : .secondary)
                        Spacer()
                        if store.busy { ProgressView() }
                    }
                    Button(store.isLoggedIn ? "重新登录" : "登录联通云盘") {
                        showLogin = true
                    }
                    if store.isLoggedIn {
                        Button("清除登录态", role: .destructive) { store.logout() }
                    }
                }

                Section("免流通道") {
                    Toggle("下载走免流通道", isOn: $store.freeChannel)
                    Text("开启后下载请求改投 \(FreeFlowRule.rewriteIP)，TLS SNI 与 Host 仍用原始域名，并注入 X-T5-Auth。关闭则走普通直连，绝对不免流。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("文件") {
                    Button("刷新列表") {
                        Task { await store.refresh() }
                    }
                    if store.files.isEmpty {
                        Text(isPlaceholderEmpty() ? "还没有拉取列表" : "该目录为空")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.files) { file in
                            Button {
                                Task { await store.download(file) }
                            } label: {
                                HStack {
                                    Image(systemName: file.isFolder ? "folder" : "doc")
                                    Text(file.name).lineLimit(1)
                                    Spacer()
                                    Text(file.sizeText).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("日志") {
                    ScrollView {
                        Text(store.log.isEmpty ? "暂无日志" : store.log)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 240)
                }
            }
            .navigationTitle("云盘直连")
            .sheet(isPresented: $showLogin) {
                NavigationStack {
                    LoginView(
                        onToken: { token, clientId in
                            store.saveLogin(token: token, clientId: clientId)
                            showLogin = false
                            Task { await store.refresh() }
                        },
                        onCancel: { showLogin = false }
                    )
                    .navigationTitle("登录联通云盘")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showLogin = false }
                        }
                    }
                }
            }
        }
    }

    private func isPlaceholderEmpty() -> Bool { store.log.isEmpty }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View { ContentView() }
}