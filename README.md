# 鸭子中控 iOS 版（DuckConsole）

把 **Microduck-kissqy 网页中控**（Console Studio **V315**，固件 R3 / control.127）
用 **SwiftUI 原生重写**的 iPhone / iPad App，**不是 WKWebView 套壳**：没有网页，
也不需要电脑上跑 `console.py`。手机直接 SSH 到鸭子的 Radxa Zero 3，
然后跟上游中控一样，和板子上的 `robotd` / `tofd` / `mediad` 通信。

- iOS 16+，iPhone / iPad。
- GitHub Actions 在 macOS 上编出**未签名 .ipa**，用 AltStore / Sideloadly 自签安装。
- 依赖只有 3 个：swift-nio-ssh（SSH）、swift-crypto（Ed25519）、stasel/WebRTC（摄像头视频）。

> ⚠️ 这不是上游官方移植，**还没有在真鸭子上跑过**，见文末「风险」。

---

## 1. 为什么不能直接调用网页中控的 HTTP 接口

读上游源码得到的结构：

```
浏览器 ──HTTP/WS──> console.py（只监听 127.0.0.1:8090，POST 要求 Origin + X-Control-Token）
                        │
                        └─ ssh radxa@Zero（ssh_connect.py，askpass 输密码）
                              ├─ ssh -L 127.0.0.1:端口:/run/robotd.sock（socket_transport.py）
                              ├─ 远端 python 助手（input_channel.py / remote_input.py）
                              └─ 浏览器直连 ws://Zero:8443（mediad WebRTC 信令，camera.js）
```

`console.py` 绑在电脑的回环地址上，手机够不到；它真正的"后端"是通过 SSH 访问
Zero 上的 Unix 套接字。所以本 App **在手机上重做这一层**：

```
App ──SSH(swift-nio-ssh)──> Zero
      ├─ exec python3 桥接 ⇄ /run/robotd.sock   （控制链路，发 STOP 用的专用链路，姿态流，健康/舵机轮询）
      ├─ exec python3 桥接 ⇄ /run/tofd/tof.sock  （ToF，只在传感器页打开）
      └─ exec python3 系统信息循环                （主机名/CPU/内存/实体手柄检测，每 2 秒一行 JSON）
App ──ws://Zero:8443──> mediad 信令 + WebRTC 只收视频（与 camera.js 完全相同的消息）
App ──http://Zero:8080/frame──> 快照（备用）
```

协议是换行分隔的 JSON-RPC 2.0；持续量（行走、头部、身体姿态、嘴巴）按上游用**通知**
发，离散动作用**请求**并等回执，失败只报告、**绝不自动重发**。

## 2. 功能对照表（网页 → 原生页面 → 接口 → 源码证据）

证据路径：`V315/` 指 `Microduck-Console-Studio-V315.zip` 解压目录；
`native/` 指 `Microduck-Native-Build-Source-V313`（固件源码，Apache-2.0）。

| 网页中控功能 | App 页面 | 接口 | 证据 |
|---|---|---|---|
| 连接 Zero（地址/用户/密码） | 总览 → 连接设置 | SSH，默认用户 `radxa` | `V315/ssh_connect.py`、`V315/connection.py` |
| 主机密钥 | 连接设置 / 首次核对弹窗 | SHA256 指纹逐主机固定，变更即拒绝 | 上游用 `StrictHostKeyChecking=accept-new`（`V315/ssh_connect.py`）；App 改为首次人工核对 |
| 链路与安全状态 | 总览 | `robot.health` | `V315/telemetry.py`、`V315/agent.py` |
| 实际数据能力 / 订阅 | 总览 → 数据通道 | `robot.subscribe {hz}` → `robot.state` 通知 | `V315/agent.py`、`native/duck-ipc-proto/src/lib.rs` |
| 模型 / 技能清单 | 总览、控制 | `robot.policies`、`robot.skills`、`pad.bindings` | `V315/service_rpc.py`、`V315/ai_runtime.py`、`V315/remote_input.py` |
| 模拟手柄 · 行走 | 控制（双摇杆，模式=行走） | `robot.move {vx,vy,vyaw}`（通知） | `V315/remote_input.py`：`vx=ly·速度, vy=−lx·速度, vyaw=−rx·转向`，死区 0.1 |
| 模拟手柄 · 头部 | 控制（模式=头部） | `robot.head {neck_pitch,head_pitch,head_yaw,head_roll}` | `V315/remote_input.py`（幅度 0.5/1/2.5） |
| 模拟手柄 · 身体姿态 | 控制（模式=身体姿态） | `robot.pose {z,roll,pitch,active}` | `V315/remote_input.py`（z ×0.010/0.025，俯仰/侧倾 ×0.2618） |
| 嘴巴 | 控制（滑块，松手闭合） | `robot.mouth {open}` | `V315/remote_input.py`、`native/duck-ipc-proto/src/lib.rs` |
| Start · 回 HOME | 控制（需确认） | 已 HOME：`robot.enable {on:false,toggle:true}`；未 HOME：`robot.init` | `V315/remote_input.py` 第 239–241 行附近 |
| 卸力 | 控制（需确认） | `robot.relax` | `V315/remote_input.py`、`V315/service_control.py` |
| 坐下并关机（Select 长按） | 控制（需确认） | `robot.shutdown` | `V315/power_control.py`、`V315/remote_input.py` |
| 上力回 HOME / 关闭策略 | 控制（需确认） | `robot.init`、`robot.enable {on:false}` | `V315/service_rpc.py`、`V315/service_control.py` |
| 身体动作（技能按钮） | 控制 → 技能 | `robot.do {skill}`（被拒时显示原因） | `V315/remote_input.py`、`V315/ai_action_gate.py` |
| 表情 / 叫声（LT 长叫、RT 短叫等） | 控制 → 声音 | `robot.sound {tag}`（greet/inquire/chirp/coo/peck/wheee/alarm） | `V315/remote_audio.py`、`native/duck-ipc-proto/src/lib.rs` |
| 停止 | **所有页面顶部常驻 STOP** | 连续意图清零（move=0、pose inactive、mouth=0），再 `robot.stop` 请求 | `native/duck-ipc-proto/src/lib.rs`（"速度归零，不是卸力"） |
| 实体手柄在线时禁用网页输入 | 控制页横幅 + 禁用摇杆/技能 | 远端读 `/sys/class/input`，排除上游虚拟手柄 "Microduck R17 Web Xbox" | `V315/remote_input.py`、`V315/input_channel.py` |
| 执行器 · 舵机诊断（15 关节） | 舵机 | `robot.busStatus`（运动模式读 `native.joints[]`，调试模式读 `last_sample.servos[]`） | `V315/service_data.py`、`V315/telemetry.py` |
| 导出舵机 CSV | 舵机 → 分享 | 本地由 busStatus 生成 | `V315/console.py`（`/api/servos.csv`） |
| IMU · 身体姿态 | 传感器 | `robot.state.gravity` → 横滚/俯仰，陀螺 | `V315/static/pose.js`、`V315/agent.py` |
| ToF · 深度视野（8×8） | 传感器 | `tof.stream` → `tof.frame`；状态 5/9 且 >0 才有效 | `V315/agent.py`、`V315/ai_tof.py`、`native/duck-ipc-proto/src/lib.rs` |
| 头部摄像头 | 摄像头 | mediad 信令 `ws://地址:8443`：welcome→list→startSession→peer(sdp/ice)→endSession；只收不发、`iceServers: []` | `V315/static/camera.js`、`native/mediad/src/main.rs` |
| 摄像头旋转 0/90/180/270 | 摄像头 | 本地旋转 | `V315/static/app.js`（`camera-rotation`） |
| 快照 | 摄像头 → 快照 | `GET http://地址:8080/frame`（PNG） | `native/mediad/src/web.rs` |
| 轨迹与系统 | 总览 → 运动状态 / Zero 系统 | `robot.state.odom`、远端读 `/proc`、`/run/*/identity.json` | `V315/agent.py`、`V315/telemetry.py` |
| 系统日志 / 事件日志 | 总览 → 系统日志 | App 自己的连接与 RPC 事件日志，可分享导出 | `V315/system_log.py`（上游也是中控本地的会话事件日志） |

## 3. 没有移植的功能，以及原因

| 网页功能 | 原因 |
|---|---|
| 舵机校准、编号、测试模式（four-pages / calibration） | 需要 `sudo`，并向 Zero 上传 1669 行的 `maintenance_worker.py` 停掉 robotd 直接写舵机 EEPROM；在手机上做风险太高，请继续用电脑中控 |
| 固件 / 服务升级（firmware.js、firmware_packages.py、staging_upload.py） | 需要上传安装包并在 Zero 上安装，失败可能让鸭子无法启动 |
| Wi-Fi / 热点设置（wifi_manager.py、hotspot_control.py） | 需要 Zero 的 sudo 密码；改错会让手机和电脑都连不上鸭子 |
| AI 智能体 · 语音与视觉（豆包，ai_*.py） | 依赖电脑的麦克风/扬声器、豆包 API 密钥和大量 Python 依赖（`_ai_vendor`） |
| 手柄修复（gamepad_repair.py） | 在 Zero 上驱动 `bluetoothctl` 删除/重新配对手柄，并会先卸力，交互流程长 |
| 调试记录与回放、导出诊断包 | 依赖 console.py 本地录制与打包；App 只提供日志与舵机 CSV 导出 |
| 鸭子 3D 视图（three.js + 约 11 MB 网格） | 体积大、需要 SceneKit 重做；对控制无影响 |
| 合唱（chorale） | 依赖蓝牙同步与 btd 设置流程 |
| 音色管理 / 音量设置（voice_preferences.py、board_audio.py） | 属于 AI 语音模块与板载音频配置，随 AI 功能一起未移植 |
| 高级参数（advanced-parameters.js） | 通过服务任务改写已安装行走模型的动作缩放，属于修改运行参数 |

## 4. 推送到 GitHub 并拿到 .ipa

1. 在 GitHub 网页上新建一个空仓库（例如 `duck-ios`，可设为私有）。
2. 在电脑上解压 `duck-ios.zip`，然后：
   ```bash
   cd duck-ios
   git init -b main
   git add .
   git commit -m "DuckConsole iOS 原生版"
   git remote add origin https://github.com/<你的用户名>/duck-ios.git
   git push -u origin main
   ```
3. 打开仓库 → **Actions** → `Build unsigned IPA`，等待约 10–20 分钟变绿。
4. 点进这次运行，页面底部 **Artifacts** 下载 `DuckConsole-unsigned-ipa`（zip 里是 `DuckConsole-unsigned.ipa`，保留 14 天）。
5. 想要固定下载地址：打一个 tag 推上去，工作流会自动建 Release 并附上 ipa：
   ```bash
   git tag v0.1.0 && git push origin v0.1.0
   ```

工作流做的事（`.github/workflows/build-ipa.yml`）：选择 runner 上最新的正式版 Xcode
（swift-nio-ssh 需要 Xcode 16.3+）→ `brew install xcodegen` → 在 macOS 上跑 DuckCore 单元测试
→ `xcodegen generate` → 解析 SPM 依赖 → `xcodebuild archive`（`CODE_SIGNING_ALLOWED=NO`）
→ `scripts/package_ipa.sh` 打包 `Payload/` 并检查：bundle id、arm64 真机切片、
没有签名/描述文件、内嵌 `WebRTC.framework`、**没有链接 WebKit**、Info.plist 有本地网络权限。

## 5. 侧载安装

**Sideloadly（Windows / macOS）**：装好 iTunes/iCloud（Windows）→ 数据线连 iPhone →
把 ipa 拖进 Sideloadly → 输入 Apple ID → Start。
**AltStore**：电脑装 AltServer，手机装 AltStore → 在 AltStore「My Apps」点 `+` 选 ipa。

- iOS 16 起要在「设置 → 隐私与安全性 → 开发者模式」打开开发者模式。
- 首次打开要在「设置 → 通用 → VPN 与设备管理」信任你的 Apple ID。
- **免费 Apple ID 签的 App 7 天后过期**，需要重新签（AltStore 可在同一 Wi-Fi 下自动续签）；免费账号最多同时 3 个侧载 App。付费开发者账号为 1 年。
- 首次连接鸭子时 iOS 会弹「本地网络」权限，必须允许，否则连不上。

## 6. 第一次使用

1. 鸭子和手机连同一个 Wi-Fi（或手机连鸭子热点，地址填 `10.42.0.1`）。
2. 总览 → 连接设置：地址默认 `192.168.1.189`（也可填 `radxa-zero3.local`），用户 `radxa`。
3. 登录方式二选一：
   - **密码**：存进 iOS 钥匙串（仅本机、解锁后可用），不会上传。
   - **本机密钥**：App 生成 Ed25519 私钥（只在钥匙串），把显示的公钥追加到 Zero 的 `~/.ssh/authorized_keys`。
4. 第一次连接会弹出主机指纹，请在 Zero 上执行 `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` 核对一致再点信任。之后指纹变了 App 会**拒绝连接**。
5. 控制页先按「Start」（会弹确认），鸭子回 HOME 后再拨摇杆。

## 7. 风险与已知限制（请务必读）

- **还没有在真鸭子上测试过，也没有在本地 Xcode 编译过**。开发环境是 Linux：
  DuckCore（SSH、JSON-RPC、映射、解析）在 Linux 上编译并通过 23 个单元测试，
  并用真实 OpenSSH + 模拟 robotd/tofd 做了端到端测试（密码与 Ed25519 登录、指纹校验、
  姿态流、舵机、ToF、行走意图、STOP 序列、拒绝回执）；SwiftUI 界面和 WebRTC 部分
  只能在 GitHub Actions 的 macOS 上第一次编译，**首次构建可能需要修小错误**。
- **STOP 不是物理急停**：`robot.stop` 在 robotd 里是"速度归零"，不卸力。真正紧急时请拔电或用实体手柄。网络断开时 STOP 也发不出去。
- robotd 套接字本身没有认证；App 的安全边界是 SSH 登录 + 主机指纹。任何能 SSH 登录 Zero 的人都能控制鸭子。
- mediad 视频信令是明文 `ws://`、无认证（上游同样如此），同一局域网内其他设备也能看画面。
- Zero 上需要有 `python3`（官方镜像自带；桥接脚本只用标准库）。
- swift-nio-ssh 不支持 keyboard-interactive 登录；如果 Zero 关了密码登录，请用本机密钥。
- 切到后台时 App 会松开摇杆并发 STOP；iOS 会很快挂起后台网络。
- 实体手柄在线时，App 和上游一样禁用触屏运动输入（声音、STOP、只读监控照常）。
- 摄像头快照每次都会冷启动采集，可能慢或失败，优先用 WebRTC 视频。
- 触屏手柄默认速度比上游低（0.15 m/s、1.0 rad/s），上限与上游相同（0.3 m/s、1.5 rad/s）。

## 8. 目录结构

```
project.yml                     XcodeGen 工程描述（CI 里生成 .xcodeproj）
App/                            SwiftUI App（视图、钥匙串、设置、WebRTC 摄像头）
Packages/DuckCore/              纯 Swift 核心：SSH、JSON-RPC、模型、手柄映射、会话
  Sources/DuckProbe/            命令行探针（只用于测试替身）
tools/fake_robotd.py            模拟 robotd / tofd，用于本地端到端测试
scripts/package_ipa.sh          打包并静态检查未签名 ipa
.github/workflows/build-ipa.yml GitHub Actions
licenses/                       上游许可与第三方许可全文
```

## 9. 许可与署名

- 上游：**Microduck-kissqy**（<https://github.com/kissqy/Microduck-kissqy>），Console Studio V315。
  中控原创部分采用**个人非商业使用许可 1.0**；固件 Rust 工作区与 `duck-ipc-proto` 为 Apache-2.0。
- 本 App 的 Swift 代码为重新编写，未复制上游 Python/JS/CSS；但界面结构、文案、关节命名与手柄参数参照了上游中控，
  因此**整体按上游相同的个人非商业条款发布**（见 `LICENSE`）：仅限自然人个人非商业学习、使用、修改与免费分享；
  组织或商业用途须事先取得上游权利人书面许可。分享时请保留 `LICENSE`、`NOTICE.md`、`licenses/` 与修改说明。
- 第三方：stasel/WebRTC（BSD 风格 + 专利授权）、apple/swift-nio、swift-nio-ssh、swift-crypto 等（Apache-2.0），详见 `NOTICE.md`。
- 本项目不是上游官方移植，与 Microduck / kissqy 无隶属或背书关系。
