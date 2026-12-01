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
| 手柄连接修复（GameSir Nova 2 Lite） | 控制 → 右上角「手柄连接修复」 | 在 SSH 会话里以 `sudo -S -p '' -- python3 -u -c WRAPPER python3 -u -c gamepad_repair.py '{"address":…,"operation":"repair\|pair"}'` 运行**原样的上游脚本**；密码只走 stdin 认证帧；stderr 进度行、stdout JSON 回执 | `V315/gamepad_repair.py`、`V315/service_control.py`（`repair_gamepad`、`_manage`）、`V315/manage_stdin.py`、`V315/sudo_credential.py`、`V315/static/gamepad-repair.js` |
| 执行器 · 舵机诊断（15 关节） | 舵机 | `robot.busStatus`（运动模式读 `native.joints[]`，调试模式读 `last_sample.servos[]`） | `V315/service_data.py`、`V315/telemetry.py` |
| 导出舵机 CSV | 舵机 → 分享 | 本地由 busStatus 生成 | `V315/console.py`（`/api/servos.csv`） |
| IMU · 身体姿态 | 传感器 | `robot.state.gravity` → 横滚/俯仰，陀螺 | `V315/static/pose.js`、`V315/agent.py` |
| ToF · 深度视野（8×8） | 传感器 | `tof.stream` → `tof.frame`；状态 5/9 且 >0 才有效 | `V315/agent.py`、`V315/ai_tof.py`、`native/duck-ipc-proto/src/lib.rs` |
| 头部摄像头 | 摄像头 | mediad 信令 `ws://地址:8443`：welcome→list→startSession→peer(sdp/ice)→endSession；只收不发、`iceServers: []` | `V315/static/camera.js`、`native/mediad/src/main.rs` |
| 摄像头旋转 0/90/180/270 | 摄像头 | 本地旋转 | `V315/static/app.js`（`camera-rotation`） |
| 快照 | 摄像头 → 快照 | `GET http://地址:8080/frame`（PNG） | `native/mediad/src/web.rs` |
| 轨迹与系统 | 总览 → 运动状态 / Zero 系统 | `robot.state.odom`、远端读 `/proc`、`/run/*/identity.json` | `V315/agent.py`、`V315/telemetry.py` |
| 系统日志 / 事件日志 | 总览 → 系统日志 | App 自己的连接与 RPC 事件日志，可分享导出 | `V315/system_log.py`（上游也是中控本地的会话事件日志） |
| Wi-Fi 状态 / 扫描 / 连接 / 忘记 | 维护 → Wi-Fi 与热点（先显示当前状态） | 原样 `wifi_manager.py` 经 sudo 包装器，`python3 -u -c`，JSON 只走 stdin；密码不进 argv 或日志 | `V315/wifi_client.py`、`V315/wifi_manager.py`、`V315/static/wifi-panel.js` |
| 开启热点 | 维护 → Wi-Fi 与热点（需确认） | 原样 `hotspot_control.py` + 随包 `microduck-public-image.sh`（gzip mtime=0 再 base64，与中控相同） | `V315/service_control.py` `enable_hotspot`、`V315/hotspot_control.py`、`V315/static/firmware.js` |
| 舵机编号、扫描、保存 / 互换、中位校准、核验 | 维护 → 舵机编号（需确认；会停止 robotd） | 预检 / 准备组件用原样 `REMOTE_SOURCE`；编号调用已安装的 `maintenance_worker.py`（或本版组件目录），JSON 走 stdin；不发明额外 EEPROM 写入 | `V315/workspace_control.py`、`V315/maintenance_control.py`、`V315/maintenance_components.py`、`V315/maintenance_positions.py` |
| 板卡测试（IMU / 麦克风 / 鸭叫） | 维护 → 板卡测试 | 同上，worker 动作 `imu-start` / `mic-start` / `duck-play` 等 | `V315/static/four-pages.js`、worker 已装在 Zero |
| 切换标定 / 运动模式 | 维护 → 模式与参数、关节标定（需确认，会重启 robotd） | 原样 `mode_switch_observer.py` | `V315/service_control.py` `switch_mode`、`V315/workspace_control.py` |
| 关节标定（移动、整组居中、保存关节、IMU 方向） | 维护 → 关节标定（需确认） | `robot.busCommand`（move / center / capture / verify-imu），字段与 `validate()` 一致 | `V315/service_control.py` `validate`、`ServiceTransport.call` |
| 固件升级 | 维护 → 固件升级（需确认；额外警告可能无法开机） | 只接受内层 `Microduck-Robotd-FT6-R17.tar.gz` SHA-256 与 V315 清单一致的 ZIP；`mktemp`+原样上传脚本+`tar` 不提权，`service.sh reset-models` 与清理提权。不随包 30 MiB 固件，不自动试刷 | `V315/firmware_packages.py`、`V315/staging_upload.py`、`V315/service_control.py` `upgrade` |
| 动作缩放、运行中头部/嘴巴幅度 | 维护 → 模式与参数（需确认；缩放开机会卸力并重启固件） | `service.sh action-scale` / `pad-settings` | `V315/service_control.py`、`V315/static/advanced-parameters.js` |
| 合唱首次启用 / 开始 / 停止 | 维护 → 模式与参数（启用需卸力确认，会重启 robotd） | 原样 `chorale_setup.py`；开始/停止为 `robot.chorale {active}` | `V315/chorale_setup.py`、`V315/static/chorale.js` |
| 重启固件（reconnect） | 维护 → 模式与参数（需确认） | `service.sh reconnect` | `V315/service_control.py` |
| 录制与回放 | 维护 → 录制与诊断 | 本机记录状态流，格式 `microduck-console-recording/v1`（最多 1200 帧）；回放只读，不向鸭子发动作。板上不另存这份记录 | `V315/telemetry.py` `Store.recording`、`V315/console.py` `/api/recording` |
| 诊断导出 | 维护 → 录制与诊断（分享表） | `microduck-console-diagnostic/v1`，去掉密码/令牌；可选运行原样 `startup_diagnostic.py`（只读，不打开串口） | `V315/static/diagnostic-export.js`、`V315/startup_diagnostic.py` |

### 手柄连接修复是怎么做的

与电脑中控完全相同：App 不自己拼 `bluetoothctl` 步骤，而是把 V315 的 `gamepad_repair.py` **逐字节原样**
（sha256 `1624a587…792d`，单元测试校验）通过 SSH 交给 Zero，用 sudo 以 root 执行一次。脚本做的事：

1. 取锁 `/run/microduck-pad-repair.lock`（另一项修复在跑就返回「busy」）；全程 120 秒上限。
2. 核对 `gamesir-xboxd.service`、`padd.service`、`bluetooth.service` 已安装；`bluetoothctl devices` / `info` 确认目标是 `GameSir-Nova 2 Lite`（多只时要求填 MAC，不是这只手柄就拒绝，不删配对）。
3. **连接／修复**（默认）：已连接且输入链就绪 → 直接返回，什么都不动；未配对 → 提示勾选「首次／重新配对」；否则必要时启动 bluetooth，`power on`，`connect <MAC> <HID UUID>`。
4. **首次／重新配对**（勾选后，且 App 再弹确认）：记下输入服务状态 → `systemctl stop gamesir-xboxd padd` → 若 robotd 在跑，发 `robot.relax` 并轮询 `robot.busStatus` 直到确认扭矩已断（**鸭子会瘫倒，不会自动 HOME**）→ 临时停 `btd`（手机连接服务）→ `bluetoothctl`：`power on`、`remove <MAC>`、`power off/on`（复位适配器）、`agent off`、`agent NoInputNoOutput`、`pairable on`、`scan on`（最多 15 秒）、`scan off`、`pair`、`trust`、`connect <MAC> HID`。遇到 PIN/密码确认会中止。
5. 按层确认：蓝牙已连接 → 实体 GameSir 输入出现 → 虚拟 Xbox 已创建 → padd 已打开虚拟 Xbox；只启动缺失的服务、只重启缺虚拟 Xbox 的桥接或没打开它的 padd，**从不重启 robotd，不改开机自启设置**。
6. 结束时（无论成败）关闭 bluetoothctl 会话，恢复它暂停过的输入服务与 btd，并回报分层状态。

sudo：没有已知密码时先试 `sudo -n`（免密 sudo）；需要密码时 App 才弹输入框。密码只写进 SSH 标准输入的认证帧
（上游 `manage_stdin.framed_input`），不出现在命令行、进度或日志里（日志里还会把它替换成「[已隐藏]」）。
与电脑中控一样默认只在本次运行期间记在内存；勾选「记住到本机钥匙串」才保存（仅本机、解锁后可读）。密码错误时自动清除。

取消：上游这个操作「执行一次，不自动重试」，没有中途取消。App 的「停止等待」只停止等待结果，**不会中断**板上事务——
中途掐断可能让输入服务停在暂停状态；脚本自己有 120 秒上限并在结束时恢复服务。App 端等待上限 255 秒（上游 240 + 15）。

## 3. 没有做成原生界面的功能，以及原因

| 网页功能 | 原因 | 本版如何测试 |
|---|---|---|
| 鸭子 3D 视图（three.js + 约 11 MB `duck-visual.bin`） | 网格许可是 Creative Commons BY-SA-NC（版本未标明），与本 App 的非商用条款相容，但格式是自定义烘焙网格，不是 glTF / USDZ。原生 SceneKit 加载器无法在 Linux 编译或目视验证，本版不打包，以免只增大 ipa | 未实现，故无界面测试 |
| 豆包语音 / 视觉智能体（`ai_doubao.py` 等） | 网页中控把**电脑**当麦克风和扬声器，并依赖 `_ai_vendor` 一整套 Python 运行时。手机本来可以当音频端，但完整实时会话需要 AVAudioEngine，无法在本仓库的 Linux 环境里如实测试；本版不把 API 密钥写进源码或日志。请继续用电脑中控，或鸭子上已安装的独立语音服务 | 未实现实时会话 |
| 音色库管理（`voice_preferences.py`） | 属于豆包音色列表，随上面的 AI 运行时一起未移植 | — |
| 原始遥测镜像（`raw_telemetry.py`，`r17.raw.v1`） | 高频调试通道，舵机页已提供 `robot.busStatus` 诊断；再做一个原生镜像对日常使用没有必要 | — |
| 总线读序调试（`read-order`） | 标定阶段的底层时序工具，不是日常操作 | — |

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

## 8. App 图标

图标裁剪自上游仓库作者的实机照片 `docs/assets/build-robot.jpg`
（kissqy/Microduck-kissqy，提交 9fc9bac，sha256 `6054c452…9b8e`），1024×1024、无透明通道，
用 `tools/make_icon.py` 可重新生成。照片属于上游 `docs/` 中作者原创资料，按个人非商业条款使用，见 `NOTICE.md`。

## 9. 目录结构

```
project.yml                     XcodeGen 工程描述（CI 里生成 .xcodeproj）
App/                            SwiftUI App（视图、钥匙串、设置、WebRTC 摄像头）
Packages/DuckCore/              纯 Swift 核心：SSH、JSON-RPC、模型、手柄映射、会话
  Sources/DuckProbe/            命令行探针（只用于测试替身）
tools/fake_robotd.py            模拟 robotd / tofd，用于本地端到端测试
tools/embed_upstream.py         把上游 gamepad_repair.py 原样嵌入 Swift
tools/make_icon.py              重新生成 App 图标
scripts/package_ipa.sh          打包并静态检查未签名 ipa
.github/workflows/build-ipa.yml GitHub Actions
licenses/                       上游许可与第三方许可全文
```

## 10. 许可与署名

- 上游：**Microduck-kissqy**（<https://github.com/kissqy/Microduck-kissqy>），Console Studio V315。
  中控原创部分采用**个人非商业使用许可 1.0**；固件 Rust 工作区与 `duck-ipc-proto` 为 Apache-2.0。
- 本 App 的 Swift 代码为重新编写；原样包含的上游代码（均未修改，由 `tools/embed_upstream.py` 生成，见 `Packages/DuckCore/Sources/DuckCore/Upstream/`）包括：`gamepad_repair.py`、`wifi_manager.py`、`hotspot_control.py`、`mode_switch_observer.py`、`startup_diagnostic.py`、`chorale_setup.py`、`manage_stdin` 的两个包装器、`POSITION_CALL_SOURCE`、`maintenance_components.REMOTE_SOURCE`、热点脚本的 gzip+base64，以及本版维护组件四个文件的字节。界面结构、文案、关节命名与手柄参数也参照了上游中控，
  因此**整体按上游相同的个人非商业条款发布**（见 `LICENSE`）：仅限自然人个人非商业学习、使用、修改与免费分享；
  组织或商业用途须事先取得上游权利人书面许可。分享时请保留 `LICENSE`、`NOTICE.md`、`licenses/` 与修改说明。
- 第三方：stasel/WebRTC（BSD 风格 + 专利授权）、apple/swift-nio、swift-nio-ssh、swift-crypto 等（Apache-2.0），详见 `NOTICE.md`。
- 本项目不是上游官方移植，与 Microduck / kissqy 无隶属或背书关系。

## 11. 更新记录

- **0.3.1**（build 5）：修复 Xcode 归档编译错误——`AppModel+Features.swift` 访问了 `AppModel.swift` 中私有的 `sudoPassword`；改为调用新的 `discardSudoPassword()`，密码仍为私有、只走 stdin。顺手消除两处 `var` 应为 `let` 的警告。
- **0.3.0**（build 4）
  - 把 V315 网页中控里还能做成原生界面的功能补进「维护」页：Wi-Fi / 热点、舵机编号与中位校准、板卡测试、标定模式与关节标定、固件升级、动作缩放与手柄幅度、合唱、录制回放、诊断导出。
  - 危险操作都要确认，文案与中控一致，并多一行中文风险说明。固件升级另有「刷写失败可能无法开机」的醒目警告。sudo 密码仍只走 stdin 认证帧，默认不进钥匙串。
  - 固件包不随 App 分发；只接受内层 tar.gz SHA-256 与 V315 清单一致的 ZIP。维护组件（约 32 KB）按清单校验后随包，进入编号时若板上缺失则按中控流程准备，不覆盖异常目录。
  - 真机上的 sudo 路径与上游相同（同一包装器、同一脚本、同一确认字段）；本仓库只在 Linux 盒子上对假服务和单元测试做了验证，没有在真鸭子上执行编号、刷写或改 Wi-Fi。
  - 未做成界面：3D 视图（自定义网格无法在此环境验证）、豆包实时语音（无法在 Linux 上测试 AVAudioEngine）、原始遥测镜像与读序调试。
  - 单元测试 35 → 59 个（帧格式、argv 不含密钥、确认门闩、ZIP / Wi-Fi / 维护校验、诊断脱敏、上传接收端脚本往返）。
- **0.2.1**（build 3）
  - 修复 GitHub Actions 上 `swift test` 失败：上游 sudo 包装器 `WRAPPER_SOURCE` 用的 `os.memfd_create` 只有 Linux 的 Python 才有，macOS runner 上会报「管理输入帧无效或无法执行，命令未重发」并退出 125。只影响测试主机；Zero 是 Linux，真机流程不变。
  - 测试改为：任何平台都用等价的临时文件替身真正执行上游 wrapper 的全部帧校验（含 3 个坏帧反例）；与 Zero 完全相同的原生调用只在有 memfd_create 的 Linux 上运行，macOS 上跳过并写明原因。
  - 修正测试替身里 `NSLock` 在 async 函数中的用法（改为 `withLock`），消除 Swift 6 警告。
  - 单元测试 33 → 35 个。
- **0.2.0**
  - 新增「手柄连接修复」（移植 V315 `gamepad_repair.py`，原样在 Zero 上运行；sudo 密码只走 stdin，默认不保存）。
  - 新增 App 图标（上游作者实机照片裁剪）。
  - GitHub Actions 升级到 Node 24 版本：`actions/checkout@v7`、`actions/upload-artifact@v7`、`actions/download-artifact@v8`，消除 Node.js 20 弃用警告；ipa 检查增加图标校验。
  - 单元测试 23 → 33 个。
- **0.1.0** 首个原生版本。
