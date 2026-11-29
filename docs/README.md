# WoPanDirect（免网络扩展版）

把「安卓无root一键免流云盘直连」重写成 iOS 单 App：**不含 NetworkExtension**，因此免费 Apple ID
签出来的包也能真正运行（网络扩展那份工程受 `packet-tunnel-provider` 能力限制，免费证书签了隧道也起不来）。

## 工作方式

```
WKWebView 登录 pan.wo.cn ──► 从 localStorage 取 token / clientId
        │
        ▼
WoDispatcher（AES-128-CBC + md5 sign）──► /wohome/dispatcher 拉文件列表、取下载直链
        │
        ▼
RawChannel（NWConnection + 自定义 SNI）──► 免流通道：连 220.181.7.1:443，SNI/Host 仍用原始域名
```

只对 App 自己的下载流量生效——这是与网络扩展版最大的区别，也是免签可装可用的代价。

## 目录

- `Core/AESCBC.swift`、`Core/MD5.swift`、`Core/WoDispatcher.swift` —— 协议层，已用真实接口跑过 11/11 回归
- `Core/WoAPI.swift` —— 列表与直链接口，接口参数做**运行时探测**（登录态参数结构未定形，按候选组合逐组试，命中即锁存）
- `Core/RawChannel.swift` —— 免流通道，手写 HTTP over TLS，SNI 可指定
- `Core/FreeFlowRule.swift` —— 与 `svpn.json` 对齐的常量
- `App/` —— SwiftUI 界面：登录、文件列表、免流开关、日志

## 构建

```bash
brew install xcodegen
xcodegen generate --spec project.yml
xcodebuild archive -project WoPanDirect.xcodeproj -scheme WoPanDirect \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/WoPanDirect.xcarchive CODE_SIGNING_ALLOWED=NO
```

CI（`.github/workflows/build-ipa.yml`）会自动装 xcodegen、生成工程、归档并封成 `WoPanDirect-unsigned.ipa`。

## 已知未定形

- 登录态接口的参数结构未知（`QueryAllFiles` / `GetDownloadUrl`），`WoAPI` 用候选组合探测，日志里会打印命中的组合；
- 免流是否还有效只能在联通卡上实测，`X-T5-Auth` 等是 APK 里的硬编码值。
