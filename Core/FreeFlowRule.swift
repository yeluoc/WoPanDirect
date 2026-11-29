import Foundation

/// 与 APK 内 `assets/svpn.json` 对齐的免流参数，只保留客户端下载链路用得到的那几项。
///
/// 原配置：`core.https.ip = 220.181.7.1`、`core.https.port = 443`、
/// 模板 `[M] [H]@hydownload.pan.wo.cn [V]`、删除头 `Host,X-Online-Host`；
/// `core.http.first` 注入 `Host: 153.3.236.22` 与 `X-T5-Auth: 683556433`。
public enum FreeFlowRule {
    /// 免流改投 IP（连这个地址，SNI 仍用原始域名）。
    public static let rewriteIP = "220.181.7.1"
    public static let rewritePort: UInt16 = 443
    /// 白名单域名：运营商认的那条域名。
    public static let whitelistHost = "hydownload.pan.wo.cn"
    /// 明文通道注入的额外请求头。
    public static let injectedHeaders = ["X-T5-Auth": "683556433", "Host": "153.3.236.22"]
    /// DNS，仅用于展示与排查。
    public static let dnsServer = "119.29.29.29"
}