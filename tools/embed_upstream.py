#!/usr/bin/env python3
"""把上游 V315 的固定脚本与随包维护组件原样嵌入 Swift（不改一个字节）。

用法：python3 tools/embed_upstream.py <Microduck-Console-Studio-V315 目录>
"""
import base64
import gzip
import hashlib
import importlib.util
import json
import pathlib
import sys

src = pathlib.Path(sys.argv[1])
out = pathlib.Path(__file__).resolve().parent.parent / 'Packages/DuckCore/Sources/DuckCore/Upstream/UpstreamScripts.swift'
D = '####'

def load_module(name, path):
    sys.path.insert(0, str(path.parent))
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

ms = load_module('manage_stdin', src / 'manage_stdin.py')
mp = load_module('maintenance_positions', src / 'maintenance_positions.py')
mc = load_module('maintenance_components', src / 'maintenance_components.py')

scripts = {
    'gamepadRepair': (src / 'gamepad_repair.py').read_text(encoding='utf-8'),
    'wifiManager': (src / 'wifi_manager.py').read_text(encoding='utf-8'),
    'hotspotControl': (src / 'hotspot_control.py').read_text(encoding='utf-8'),
    'modeSwitchObserver': (src / 'mode_switch_observer.py').read_text(encoding='utf-8'),
    'startupDiagnostic': (src / 'startup_diagnostic.py').read_text(encoding='utf-8'),
    'choraleSetup': (src / 'chorale_setup.py').read_text(encoding='utf-8'),
    'manageWrapper': ms.WRAPPER_SOURCE,
    'streamWrapper': ms.STREAM_WRAPPER_SOURCE,
    'positionCall': mp.POSITION_CALL_SOURCE,
    'benchRemote': mc.REMOTE_SOURCE,
}

hotspot_raw = (src / 'resources/wifi-r5/microduck-public-image.sh').read_bytes()
hotspot_b64 = base64.b64encode(gzip.compress(hotspot_raw, mtime=0)).decode('ascii')

manifest = json.loads((src / 'BUILD_MANIFEST.json').read_text())
bundle = mc.component_bundle()

for name, text in scripts.items():
    assert '"""' + D not in text and '\\' + D not in text, name
    assert '\r' not in text, name

def lit(text):
    return D + '"""\n' + text + '\n"""' + D

h = lambda t: hashlib.sha256(t.encode() if isinstance(t, str) else t).hexdigest()

comments = '\n'.join(
    f'// {name} sha256 {h(text)}'
    for name, text in scripts.items()
) + f'''
// hotspot microduck-public-image.sh sha256 {h(hotspot_raw)} ({len(hotspot_raw)} bytes, gzip mtime=0 then base64)
// maintenance_package_sha256 {manifest['maintenance_package_sha256']}
// maintenance_component_id {bundle['component_id']}
// service_package_sha256 {manifest['service_package_sha256']}
'''

file_entries = []
for name, row in bundle['files'].items():
    file_entries.append(
        f'        .init(name: "{name}", size: {row["size"]}, sha256: "{row["sha256"]}", base64: {D}"""\n{row["data"]}\n"""{D})'
    )
files_lit = ',\n'.join(file_entries)

# Firmware official identity (release_identity + BUILD_MANIFEST).
# The 30 MiB service tarball is NOT embedded; the App only knows its SHA-256.
models_note = ', '.join(manifest['models'].keys())

swift = f'''// 自动生成：tools/embed_upstream.py。请勿手改。
// 来源：Microduck Console Studio V315（https://github.com/kissqy/Microduck-kissqy），
// 个人非商业使用许可 1.0，原样再分发，未作修改。见 LICENSE / NOTICE.md。
{comments}

public enum UpstreamScripts {{
    /// V315 `gamepad_repair.py` 全文（手柄连接修复事务，在 Zero 上以 root 运行）。
    public static let gamepadRepair: String = {lit(scripts['gamepadRepair'])}

    /// V315 `wifi_manager.py` 全文（经 sudo 包装器以 `-c` 发到 Zero，凭据只在 stdin）。
    public static let wifiManager: String = {lit(scripts['wifiManager'])}

    /// V315 `hotspot_control.py` 全文。
    public static let hotspotControl: String = {lit(scripts['hotspotControl'])}

    /// V315 `mode_switch_observer.py` 全文（切换标定 / 运动模式）。
    public static let modeSwitchObserver: String = {lit(scripts['modeSwitchObserver'])}

    /// V315 `startup_diagnostic.py` 全文（只读启动 / UART / 网络诊断）。
    public static let startupDiagnostic: String = {lit(scripts['startupDiagnostic'])}

    /// V315 `chorale_setup.py` 全文（首次启用合唱；会重启 robotd）。
    public static let choraleSetup: String = {lit(scripts['choraleSetup'])}

    /// V315 `manage_stdin.WRAPPER_SOURCE`：把 sudo 认证与业务 stdin 分开的固定包装器。
    public static let manageWrapper: String = {lit(scripts['manageWrapper'])}

    /// V315 `manage_stdin.STREAM_WRAPPER_SOURCE`：维护流会话的空启动帧包装器。
    public static let streamWrapper: String = {lit(scripts['streamWrapper'])}

    /// V315 `maintenance_positions.POSITION_CALL_SOURCE`：编号调用的位置屏障包装。
    public static let positionCall: String = {lit(scripts['positionCall'])}

    /// V315 `maintenance_components.REMOTE_SOURCE`：在 Zero 上 inspect / stop / prepare 维护组件。
    public static let benchRemote: String = {lit(scripts['benchRemote'])}

    public static let gamepadRepairSHA256 = "{h(scripts['gamepadRepair'])}"
    public static let wifiManagerSHA256 = "{h(scripts['wifiManager'])}"
    public static let hotspotControlSHA256 = "{h(scripts['hotspotControl'])}"
    public static let modeSwitchObserverSHA256 = "{h(scripts['modeSwitchObserver'])}"
    public static let startupDiagnosticSHA256 = "{h(scripts['startupDiagnostic'])}"
    public static let choraleSetupSHA256 = "{h(scripts['choraleSetup'])}"
    public static let manageWrapperSHA256 = "{h(scripts['manageWrapper'])}"
    public static let streamWrapperSHA256 = "{h(scripts['streamWrapper'])}"
    public static let positionCallSHA256 = "{h(scripts['positionCall'])}"
    public static let benchRemoteSHA256 = "{h(scripts['benchRemote'])}"

    /// `manage_stdin.MAGIC`
    public static let manageMagic = "\\u{{0}}MICRODUCK-MANAGE-STDIN-V1\\u{{0}}"

    /// 上游 `enable_hotspot`：`gzip.compress(original, mtime=0)` 再 base64 的 R5 热点脚本。
    public static let hotspotScriptSHA256 = "{h(hotspot_raw)}"
    public static let hotspotScriptBytes = {len(hotspot_raw)}
    public static let hotspotScriptGzipBase64: String = {D}"""
{hotspot_b64}
"""{D}
}}

/// V315 随包身份（`release_identity.py` + `BUILD_MANIFEST.json`）。不含 30 MiB 固件包本身。
public enum UpstreamRelease {{
    public static let consoleVersion = "{manifest['console_version']}"
    public static let serviceBuild = "{manifest['service_build']}"
    public static let officialVersion = "0.15.1"
    public static let officialBaseline = "{manifest['official_baseline']}"
    public static let archiveName = "Microduck-Robotd-FT6-R17.tar.gz"
    public static let servicePackageSHA256 = "{manifest['service_package_sha256']}"
    public static let maintenancePackageSHA256 = "{manifest['maintenance_package_sha256']}"
    public static let maintenanceComponentID = "{bundle['component_id']}"
    public static let maintenanceArchiveName = "Microduck-Maintenance-V315.tar.gz"
    /// `telemetry.IDS`：官方 15 个关节 ID。
    public static let jointIDs: [Int] = [20, 21, 22, 23, 24, 30, 31, 32, 33, 34, 10, 11, 12, 13, 14]
    /// 随包模型槽位名（仅作展示；校验固件包时对照内层 tar.gz 的 SHA-256）。
    public static let modelSlots = "{models_note}"
}}

/// V315 `maintenance_components.component_bundle()` 的四个固定文件（已按清单校验）。
public enum MaintenanceBundle {{
    public struct File: Sendable {{
        public let name: String
        public let size: Int
        public let sha256: String
        public let base64: String
    }}
    public static let componentID = UpstreamRelease.maintenanceComponentID
    public static let files: [File] = [
{files_lit}
    ]
}}
'''
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(swift, encoding='utf-8')
print(out, 'bytes', out.stat().st_size)
for name, text in scripts.items():
    print(name, h(text))
print('hotspot', h(hotspot_raw), len(hotspot_raw), 'b64', len(hotspot_b64))
print('component', bundle['component_id'])
