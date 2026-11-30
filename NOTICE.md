# 署名与第三方声明 / NOTICE

## 上游

- **Microduck-kissqy / Microduck Console Studio V315**（固件 R3 / control.127）
  <https://github.com/kissqy/Microduck-kissqy>
  - 中控原创部分：个人非商业使用许可 1.0（`licenses/upstream/`）。
  - 固件 Rust 工作区、`duck-ipc-proto`：Apache-2.0（`licenses/third-party/Apache-2.0.txt`）。
    本 App 只按其公开的 JSON-RPC 方法名与参数形状通信，没有包含其源码。

## 修改说明（Notice of changes）

相对上游网页中控，本 App：

1. 用 Swift / SwiftUI 重写全部界面，不含 WKWebView，不打包上游 HTML/JS/CSS。
2. 去掉 PC 端 `console.py` 这层：手机直接 SSH 到 Zero，用 `python3` 小桥接
   访问 `/run/robotd.sock`、`/run/tofd/tof.sock`（上游 PC 端用 `ssh -L` 转发同一组套接字）。
3. 新增：按主机记录的 SSH 主机指纹信任（首次核对），密码 / 本机 Ed25519 私钥存 iOS 钥匙串；
   常驻 STOP 按钮；危险操作二次确认；触屏手柄默认速度比上游低（0.15 m/s / 1.0 rad/s）。
4. 未移植的功能见 README「没有移植的功能」。

## 第三方组件

| 组件 | 版本 | 许可 |
|---|---|---|
| [stasel/WebRTC](https://github.com/stasel/WebRTC)（Google WebRTC 预编译） | 158.0.0 | BSD-3-Clause 风格 + 专利授权，见 `licenses/third-party/WebRTC-LICENSE.txt` |
| [apple/swift-nio-ssh](https://github.com/apple/swift-nio-ssh) | 0.15.x | Apache-2.0 |
| [apple/swift-nio](https://github.com/apple/swift-nio) | 2.x | Apache-2.0 |
| [apple/swift-crypto](https://github.com/apple/swift-crypto) | 3.x–5.x | Apache-2.0 |
| swift-atomics / swift-collections / swift-system / swift-asn1（间接依赖） | — | Apache-2.0 |
