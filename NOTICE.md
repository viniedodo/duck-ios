# 署名与第三方声明 / NOTICE

## 上游

- **Microduck-kissqy / Microduck Console Studio V315**（固件 R3 / control.127）
  <https://github.com/kissqy/Microduck-kissqy>
  - 中控原创部分：个人非商业使用许可 1.0（`licenses/upstream/`）。
  - 固件 Rust 工作区、`duck-ipc-proto`：Apache-2.0（`licenses/third-party/Apache-2.0.txt`）。
    本 App 只按其公开的 JSON-RPC 方法名与参数形状通信，没有包含其源码。
  - **原样包含的上游文件**（个人非商业使用许可 1.0，未修改）：
    - `microduck-hd1910/firmware/console/gamepad_repair.py`（V315 发布包中的 `gamepad_repair.py`，sha256 `1624a5870086d2c859e75402b19921c3056f3418cea288fe76ca30488290792d`）
    - `manage_stdin.py` 中的 `WRAPPER_SOURCE` 字符串（sha256 `091480ede2fc4b6b4c893aff981be9a7b3107a73cfcc4ab5f9ed1f7e6a0afcf0`）
    - 嵌入位置：`Packages/DuckCore/Sources/DuckCore/Upstream/UpstreamScripts.swift`（由 `tools/embed_upstream.py` 生成）。
  - **App 图标**：裁剪并缩放自上游仓库 `docs/assets/build-robot.jpg`（作者实机照片，提交 9fc9bac8，
    sha256 `6054c452e5ce9286b1d11e1c8bc480ccec95c8dcd5fbf30b4f3d0496d2dd9b8e`）。上游根目录 `LICENSE` 将 `docs/`
    中作者原创、有权单独许可的资料归入个人非商业条款；该许可文本没有逐张列出照片，本 App 按同一条款
    （个人、非商业、署名、注明修改）使用。修改：裁剪为正方形、缩放到 1024×1024、去除透明通道。

## 修改说明（Notice of changes）

相对上游网页中控，本 App：

1. 用 Swift / SwiftUI 重写全部界面，不含 WKWebView，不打包上游 HTML/JS/CSS。
2. 去掉 PC 端 `console.py` 这层：手机直接 SSH 到 Zero，用 `python3` 小桥接
   访问 `/run/robotd.sock`、`/run/tofd/tof.sock`（上游 PC 端用 `ssh -L` 转发同一组套接字）。
3. 新增：按主机记录的 SSH 主机指纹信任（首次核对），密码 / 本机 Ed25519 私钥存 iOS 钥匙串；
   常驻 STOP 按钮；危险操作二次确认；触屏手柄默认速度比上游低（0.15 m/s / 1.0 rad/s）。
4. 手柄连接修复：原样运行上游 `gamepad_repair.py`，只替换了"由谁通过 SSH 提交"这一层（Swift 代替 console.py）。
5. 新增 App 图标（见上）。
6. 未移植的功能见 README「没有移植的功能」。

## 第三方组件

| 组件 | 版本 | 许可 |
|---|---|---|
| [stasel/WebRTC](https://github.com/stasel/WebRTC)（Google WebRTC 预编译） | 158.0.0 | BSD-3-Clause 风格 + 专利授权，见 `licenses/third-party/WebRTC-LICENSE.txt` |
| [apple/swift-nio-ssh](https://github.com/apple/swift-nio-ssh) | 0.15.x | Apache-2.0 |
| [apple/swift-nio](https://github.com/apple/swift-nio) | 2.x | Apache-2.0 |
| [apple/swift-crypto](https://github.com/apple/swift-crypto) | 3.x–5.x | Apache-2.0 |
| swift-atomics / swift-collections / swift-system / swift-asn1（间接依赖） | — | Apache-2.0 |

## 本版（0.3.0）额外原样嵌入的 V315 文件

以下文件由 `tools/embed_upstream.py` 从 Microduck Console Studio V315 逐字节嵌入，未作修改，继续适用上游个人非商业使用许可 1.0（维护组件与热点脚本随中控分发，几何网格未纳入本 App）：

- `wifi_manager.py`、`hotspot_control.py`、`resources/wifi-r5/microduck-public-image.sh`
- `mode_switch_observer.py`、`startup_diagnostic.py`、`chorale_setup.py`
- `manage_stdin.WRAPPER_SOURCE`、`STREAM_WRAPPER_SOURCE`、`maintenance_positions.POSITION_CALL_SOURCE`
- `maintenance_components.REMOTE_SOURCE` 以及随包维护组件四文件（`maintenance_worker.py`、`board_audio.py`、`ai_hat_audio.py`、`ai_audio_meter.py`）
