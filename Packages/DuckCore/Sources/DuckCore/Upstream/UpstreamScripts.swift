// 自动生成：tools/embed_upstream.py。请勿手改。
// 来源：Microduck Console Studio V315（https://github.com/kissqy/Microduck-kissqy），
// 个人非商业使用许可 1.0，原样再分发，未作修改。见 LICENSE / NOTICE.md。
// gamepadRepair sha256 1624a5870086d2c859e75402b19921c3056f3418cea288fe76ca30488290792d
// wifiManager sha256 af774413eb8f9855f7667b507dd92deb4f4424628e94dcc9c386e9d8c97e6537
// hotspotControl sha256 3677eeecf0606c31eae8e5b7d81741dfdb41a034b8b480c5c43c82a3b4771bae
// modeSwitchObserver sha256 0182985aa6aa46b5a09e1e23cc5d1d2e11821053a5acf508d0cd0f248302881b
// startupDiagnostic sha256 c4649b495aec8411d5c2a51cd874aba74e56010a551f824327a97d14f1bae2ec
// choraleSetup sha256 86030ddd4b8a6eb0f7f57600cdc7d5b5b14cbd0e4ac75adba769413cc47b71cc
// manageWrapper sha256 091480ede2fc4b6b4c893aff981be9a7b3107a73cfcc4ab5f9ed1f7e6a0afcf0
// streamWrapper sha256 192f2799e583825bd76cf2d8555c4de9da1900203fc0e571ae716b46d8389b34
// positionCall sha256 b67db81ff093c5713bd04076daa071245fa69a07787c19dae37073d6a8ca7023
// benchRemote sha256 bb92e420fd53b3d302eab887130b8141285edc5c71a9137a9b8a8ec06efb9d4f
// hotspot microduck-public-image.sh sha256 71fef0e3c179e6a39f04029dbbe937515a8c446918763e1d6fc33910bf0bc0c7 (122888 bytes, gzip mtime=0 then base64)
// maintenance_package_sha256 4ebf425e5343bddf4db478553bcef2439aca2e34702f139a13d2bc92e9367698
// maintenance_component_id da3e93589ff81402e617fbd49936f7a0ede6c06cb5d481370eee182fb7b71c2c
// service_package_sha256 42cd56d5bfcabcceb581729437bb16289e8b3efdd9f16552b14a3adc2f7455fb


public enum UpstreamScripts {
    /// V315 `gamepad_repair.py` 全文（手柄连接修复事务，在 Zero 上以 root 运行）。
    public static let gamepadRepair: String = ####"""
"""One explicit GameSir recovery transaction; stdlib only, run on the Zero over SSH."""
import ctypes
import fcntl
import json
import os
from pathlib import Path
import re
import select
import socket
import subprocess
import struct
import sys
import time

NAME = 'GameSir-Nova 2 Lite'
VIRTUAL = 'Xbox 360 Controller (GameSir Nova 2 Lite)'
HID = '00001124-0000-1000-8000-00805f9b34fb'
MAC = r'(?:[0-9A-F]{2}:){5}[0-9A-F]{2}'
INPUTS = ('gamesir-xboxd.service', 'padd.service')
ANSI = re.compile(r'\x1b\[[0-?]*[ -/]*[@-~]')
DEADLINE = None


class RepairError(Exception):
    def __init__(self, message, phase='failed'):
        super().__init__(message)
        self.phase = phase


def emit(phase, message, status='success', **extra):
    print(json.dumps({'pad_repair_progress': {'phase': phase, 'status': status, 'message': message, **extra}},
                     ensure_ascii=False), file=sys.stderr, flush=True)


def run(*args, timeout=10, check=True):
    timeout = time_budget(timeout)
    result = subprocess.run(args, capture_output=True, text=True, errors='replace',
                            timeout=timeout, env={**os.environ, 'LC_ALL': 'C'})
    output = ANSI.sub('', result.stdout + '\n' + result.stderr).strip()
    if check and result.returncode:
        raise RepairError(f'{args[0]} 未成功：{output[-700:]}')
    return output


def time_budget(timeout):
    if DEADLINE is None:
        return timeout
    left = DEADLINE - time.monotonic()
    if left <= 0:
        raise RepairError('本次修复已达到 120 秒时间上限。服务会恢复，请核对手柄配对状态后重试。', 'timeout')
    return min(timeout, left)


def property_value(text, name):
    match = re.search(r'^\s*' + re.escape(name) + r':\s*(.*?)\s*$', text, re.M)
    return match.group(1) if match else None


def devices(text):
    return {
        address: NAME for address in re.findall(r'^Device (' + MAC + r') ' + re.escape(NAME) + r'\s*$', text, re.M)}


def loaded(unit):
    return run('systemctl', 'show', unit, '-p', 'LoadState', '--value', check=False) == 'loaded'


def active(unit):
    return run('systemctl', 'is-active', unit, check=False) == 'active'


def rpc(method):
    with socket.socket(socket.AF_UNIX) as peer:
        peer.settimeout(time_budget(3))
        peer.connect('/run/robotd.sock')
        peer.sendall((json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': method, 'params': {}}) + '\n').encode())
        with peer.makefile('rb') as reader:
            line = reader.readline(262145)
    response = json.loads(line)
    if response.get('id') != 1 or response.get('error') or 'result' not in response:
        raise RepairError('机器人未确认停止：' + str(response.get('error', '回执无效')))
    result = response['result']
    if isinstance(result, dict) and result.get('accepted') is False:
        raise RepairError('机器人拒绝停止：' + str(result.get('reason', '未确认')))
    return result


def stop_motion():
    if not active('robotd.service'):
        return
    emit('relaxing', '先停止运动并卸力；完成后不会自动 HOME。', 'waiting')
    rpc('robot.relax')
    end = time.monotonic() + time_budget(8)
    while time.monotonic() < end:
        report = rpc('robot.busStatus')
        if not isinstance(report, dict):
            raise RepairError('机器人停止状态回执无效')
        if not report.get('torque_off_pending') and (
                report.get('mode') == 'commissioning' and report.get('torque_state') == 'off'
                or report.get('mode') == 'motion' and report.get('native', {}).get('torque_state_confirmed') is False):
            return
        # A failed, never-started control loop cannot report fresh torque. No UART is opened here.
        if report.get('phase') == 'configuration_error' and report.get('cycle', 0) == 0:
            return
        time.sleep(.2)
    raise RepairError('未确认机器人卸力。请扶稳机身，先点“停止并松开”，再修复手柄。', 'relax_unconfirmed')


class BluetoothSession:
    """Keep agent and discovery owned by the same client until pair/connect finishes."""
    def __init__(self):
        self.proc = subprocess.Popen(['bluetoothctl'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, bufsize=0,
                                     env={**os.environ, 'LC_ALL': 'C', 'TERM': 'dumb'})
        self.read(.3)

    def read(self, timeout):
        if self.proc.poll() is not None:
            raise RepairError('bluetoothctl 已退出；本次操作已停止')
        if not select.select([self.proc.stdout], [], [], timeout)[0]:
            return ''
        data = os.read(self.proc.stdout.fileno(), 16384).decode('utf-8', errors='replace')
        text = ANSI.sub('', data).replace('\r', '\n')
        return text

    def command(self, command, success, timeout=8):
        timeout = time_budget(timeout)
        drain_until = time.monotonic() + .2
        while time.monotonic() < drain_until and self.read(0):
            pass
        self.proc.stdin.write((command + '\n').encode())
        self.proc.stdin.flush()
        text = ''
        end = time.monotonic() + time_budget(timeout)
        while time.monotonic() < end:
            text = (text + self.read(min(.5, max(0, end - time.monotonic()))))[-32768:]
            if any(marker in text for marker in success):
                return text
            if command.startswith('pair ') and 'Accept pairing (yes/no)' in text:
                # This agent is only registered for our client's explicit Pair call, never made global/default.
                self.proc.stdin.write(b'yes\n')
                self.proc.stdin.flush()
                text = ''
            if 'Enter PIN code' in text or 'Enter passkey' in text or 'Confirm passkey' in text:
                raise RepairError('手柄请求了 PIN/密码确认。请核对 A+HOME 模式后重新修复。')
            if re.search(r'Failed|not available|No default controller|Invalid command|AuthenticationCanceled', text):
                raise RepairError(f'{command}：{text.strip()[-900:]}')
        raise RepairError(f'{command} 等待回执超时：{text.strip()[-500:]}')

    def close(self):
        try:
            self.proc.stdin.write(b'quit\n')
            self.proc.stdin.flush()
            self.proc.wait(timeout=3)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()
            self.proc.wait(timeout=3)
        finally:
            self.proc.stdin.close()
            self.proc.stdout.close()


def info(address):
    return run('bluetoothctl', 'info', address, check=False)


def connected(address):
    text = info(address)
    return property_value(text, 'Connected') == 'yes' and property_value(text, 'Paired') == 'yes'


def connect_hid(session, address):
    # Pair() can leave the temporary ACL link connected without opening HID.
    # Connected: yes alone must never skip this explicit profile connection.
    emit('bluetooth', '使用已完成的配对连接 HID 输入通道一次。', 'waiting')
    try:
        session.command('connect ' + address + ' ' + HID,
                        ['Connection successful', 'org.bluez.Error.AlreadyConnected'], timeout=20)
    except (RepairError, subprocess.TimeoutExpired) as exc:
        raise RepairError('HID 输入连接失败：' + str(exc) + '；目标配对已保留，未重启 robotd。',
                          'connect_failed') from exc


def reset_adapter(session):
    emit('adapter', '重新配对：切换蓝牙适配器电源一次。', 'waiting')
    try:
        try:
            session.command('power off', ['Changing power off succeeded', 'Powered: no', 'PowerState: off'])
        except RepairError:
            # BlueZ may report Failed after the controller has actually powered off.
            if property_value(run('bluetoothctl', 'show'), 'Powered') != 'no':
                raise
        session.command('power on', ['Changing power on succeeded'])
        state = run('bluetoothctl', 'show')
        if property_value(state, 'Powered') != 'yes' or property_value(state, 'PowerState') in ('off', 'on-disabling'):
            raise RepairError('蓝牙电源回读状态异常：' + state[-600:])
    except RepairError as exc:
        # A failed power-off request may still complete asynchronously; leave the adapter on if possible.
        try:
            session.command('power on', ['Changing power on succeeded'])
        except RepairError:
            pass
        raise RepairError('蓝牙适配器电源未恢复：' + str(exc) + '；本次操作已停止，未自动重启 Zero。', 'adapter_failed') from exc
    emit('adapter', '蓝牙适配器电源已恢复并确认开启。')


def pair_device(session, address):
    session.command('agent off', ['Agent unregistered', 'No agent is registered'])
    session.command('agent NoInputNoOutput', ['Agent registered', 'Agent is already registered'])
    session.command('pairable on', ['Changing pairable on succeeded'])
    emit('scanning', '等待处于配对模式的 Nova 2 Lite；最多扫描 15 秒。', 'waiting')
    try:
        session.command('scan on', ['Discovery started'])
    except RepairError as exc:
        phase = 'scan_busy' if 'InProgress' in str(exc) else 'scan_failed'
        raise RepairError('蓝牙扫描未启动：' + str(exc) + '；请结束其他蓝牙扫描后重试，未自动重启系统。', phase) from exc
    end = time.monotonic() + time_budget(15)
    fresh = set()
    text = ''
    while time.monotonic() < end:
        text = (text + session.read(max(0, end - time.monotonic())))[-32768:]
        fresh.update(re.findall(r'(?:\[NEW\] )?Device (' + MAC + r') ' + re.escape(NAME) + r'\s*(?:\n|$)', text))
        fresh.update(re.findall(r'\[CHG\] Device (' + MAC + r') Name: ' + re.escape(NAME) + r'\s*(?:\n|$)', text))
        if address in fresh or not address and fresh:
            break
    # Devices may be emitted across read chunks; after a reset/removal the cache also contains newly found names.
    found = fresh or set(devices(run('bluetoothctl', 'devices')))
    if address:
        if address not in found:
            raise RepairError('未发现所选手柄。确认 A+HOME 模式，并按住 HOME+截图键进入配对后重试。', 'not_found')
    elif len(found) == 1:
        address = next(iter(found))
    elif len(found) > 1:
        raise RepairError('发现多只 Nova 2 Lite，请在修复面板填写目标 MAC：' + '、'.join(sorted(found)), 'choose_device')
    else:
        raise RepairError('未发现 GameSir-Nova 2 Lite。手柄需进入 A+HOME 模式；慢闪时按住 HOME+截图键 2–3 秒。', 'not_found')
    emit('scanning', '已发现目标手柄 ' + address + '。')
    session.command('scan off', ['Discovery stopped'])
    emit('pairing', '正在配对 ' + address + '。', 'waiting')
    session.command('pair ' + address, ['Pairing successful'], timeout=30)
    session.command('trust ' + address, ['trust succeeded'])
    emit('pairing', '目标手柄已配对并设为可信。')
    return address


def bridge_state():
    text = Path('/proc/bus/input/devices').read_text(errors='replace')
    nodes = []
    for block in text.split('\n\n'):
        if 'Name="' + VIRTUAL + '"' in block:
            nodes.extend('/dev/input/' + name for name in re.findall(r'\bevent\d+\b', block))
    bridge_active, padd_active = active(INPUTS[0]), active(INPUTS[1])
    padd_open = False
    padd_waiting, bridge_waiting = False, False
    if bridge_active and not nodes:
        pid = run('systemctl', 'show', INPUTS[0], '-p', 'MainPID', '--value', check=False).strip()
        if pid.isdecimal() and int(pid) > 0:
            try:
                bridge_waiting = b'startup_gate.py' in (Path('/proc') / pid / 'cmdline').read_bytes()
            except FileNotFoundError:
                pass
    if padd_active and nodes:
        pid = run('systemctl', 'show', INPUTS[1], '-p', 'MainPID', '--value', check=False).strip()
        if pid.isdecimal() and int(pid) > 0:
            try:
                padd_waiting = b'startup_gate.py' in (Path('/proc') / pid / 'cmdline').read_bytes()
                for fd in (Path('/proc') / pid / 'fd').iterdir():
                    try:
                        padd_open |= os.readlink(fd) in nodes
                    except FileNotFoundError:
                        pass
            except (FileNotFoundError, ProcessLookupError):
                pass  # A service can change process while this one-off read runs.
    return {'physical': ('Name="' + NAME + '"') in text,
            'virtual': bool(nodes), 'bridge_active': bridge_active, 'padd_active': padd_active,
            'padd_open': padd_open, 'padd_waiting': padd_waiting, 'bridge_waiting': bridge_waiting}


class InputWatch:
    """Temporary input-node watcher used only by an explicit repair request."""
    def __init__(self, root=Path('/dev')):
        self.root = Path(root)

    def __enter__(self):
        self.libc = ctypes.CDLL(None, use_errno=True)
        self.fd = self.libc.inotify_init1(os.O_CLOEXEC | os.O_NONBLOCK)
        if self.fd < 0:
            raise OSError(ctypes.get_errno(), '无法等待输入设备热插拔')
        self.child = -1
        try:
            if self.libc.inotify_add_watch(self.fd, os.fsencode(self.root), 0x100 | 0x80) < 0:
                raise OSError(ctypes.get_errno(), '无法订阅输入目录创建')
            self.add_child()
        except BaseException:
            os.close(self.fd); raise
        return self

    def add_child(self):
        if self.child < 0:
            # OPEN observes padd opening the new Xbox node, without probing it ourselves.
            self.child = self.libc.inotify_add_watch(self.fd, os.fsencode(self.root/'input'), 0x100 | 0x80 | 0x4 | 0x20 | 0x200 | 0x400)

    def wait(self, timeout):
        end = time.monotonic() + time_budget(timeout)
        while time.monotonic() < end:
            if not select.select([self.fd], [], [], max(0, end - time.monotonic()))[0]:
                return False
            events = os.read(self.fd, 65536)
            at, relevant = 0, False
            while at < len(events):
                wd, mask, _, size = struct.unpack_from('iIII', events, at)
                name = events[at+16:at+16+size].split(b'\0', 1)[0]
                if mask & 0x8000 and wd == self.child:
                    self.child = -1
                if name == b'input':
                    self.add_child(); relevant = True
                relevant |= wd == self.child and name.startswith(b'event') or bool(mask & 0x4000)
                at += 16 + size
            if relevant:
                return True
        return False

    def __exit__(self, *_):
        os.close(self.fd)


def input_ready(state):
    return all(state.get(k) is True for k in ('physical', 'virtual', 'bridge_active', 'padd_active', 'padd_open'))


def finish_input():
    with InputWatch() as watch:
        state = bridge_state()
        # Start only missing services; never rewrite enable/disable settings.
        for unit, key in zip(INPUTS, ('bridge_active', 'padd_active')):
            if not state[key]:
                run('systemctl', 'start', unit, timeout=20)
            elif unit == INPUTS[0] and state['physical'] and not state['virtual'] and not state['bridge_waiting']:
                run('systemctl', 'restart', unit, timeout=20)
                emit('bridge_service', '只重启缺少虚拟 Xbox 的 GameSir 桥接服务；未操作其他服务。')
            elif unit == INPUTS[1] and state['virtual'] and not state['padd_open'] and not state['padd_waiting']:
                run('systemctl', 'restart', unit, timeout=20)
                emit('padd_service', '只重启尚未打开虚拟 Xbox 的 padd；未操作 robotd。')
        end = time.monotonic() + time_budget(8)
        while True:
            state = bridge_state()
            if input_ready(state) or time.monotonic() >= end:
                return state
            emit('input', '等待实体输入、虚拟 Xbox 与 padd 接入事件。', 'waiting', evidence=state)
            if not watch.wait(max(0, end - time.monotonic())):
                return bridge_state()


def evidence(receipt, address):
    receipt.update(bridge_state(), address=address, bluetooth_connected=bool(address and connected(address)))
    return receipt


def report_input(receipt, failure=None):
    failed_layer = {'connect_failed': 'bluetooth', 'physical_unready': 'physical',
                    'bridge_unready': 'bridge', 'padd_unready': 'padd'}.get(getattr(failure, 'phase', None))
    for phase, key, good, bad in (
        ('bluetooth', 'bluetooth_connected', '目标手柄蓝牙已连接。', '目标手柄蓝牙未连接。'),
        ('physical', 'physical', '实体 GameSir 输入已出现。', '尚未出现实体 GameSir 输入。'),
        ('bridge', 'virtual', '虚拟 Xbox 已创建。', '尚未创建虚拟 Xbox。'),
        ('padd', 'padd_open', 'padd 已打开虚拟 Xbox 输入设备。', 'padd 尚未打开虚拟 Xbox；服务运行不代表已接入。')):
        if phase == failed_layer:
            bad = str(failure)
        ready = bool(receipt.get(key)) and phase != failed_layer
        emit(phase, good if ready else bad, 'success' if ready else 'failed', evidence=receipt)


def input_failure(state, bluetooth_connected):
    if not bluetooth_connected:
        return RepairError('等待输入接入时，目标手柄蓝牙已断开；目标配对已保留。'
                           '请保持手柄开机和 A+HOME 模式，再点“连接／修复”；未重启 robotd。', 'connect_failed')
    if not state['physical']:
        return RepairError('蓝牙已连接，但尚未出现实体 GameSir 输入设备；HID 接入未完成。'
                           '目标配对已保留，未重启 robotd。', 'physical_unready')
    if not state['virtual'] or not state['bridge_active']:
        if state.get('bridge_waiting'):
            return RepairError('实体手柄已接入；GameSir 桥接仍在等待主服务启动完成事件，'
                               '未重新配对或重启 robotd。', 'bridge_unready')
        return RepairError('实体手柄已接入，但 GameSir 桥接未创建虚拟 Xbox；'
                           '请查看桥接服务结果，未重启 robotd。', 'bridge_unready')
    if state.get('padd_waiting'):
        return RepairError('虚拟 Xbox 已创建；padd 仍在等待原有启动条件，未重启 robotd。', 'padd_unready')
    return RepairError('虚拟 Xbox 已创建，但 padd 尚未打开它；请查看 padd 服务结果，未重启 robotd。',
                       'padd_unready')


def repair(address='', operation='repair'):
    global DEADLINE
    DEADLINE = time.monotonic() + 120
    try:
        return _repair(address, operation)
    finally:
        DEADLINE = None


def _repair(address, operation):
    global DEADLINE
    if address and not re.fullmatch(MAC, address):
        raise RepairError('手柄 MAC 格式无效')
    if operation not in ('repair', 'pair'):
        raise RepairError('手柄操作无效')
    with open('/run/microduck-pad-repair.lock', 'w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RepairError('另一项手柄修复正在执行，请等待完成。', 'busy') from None
        emit('checking', '核对目标手柄与输入服务。', 'waiting')
        missing = [unit for unit in (*INPUTS, 'bluetooth.service') if not loaded(unit)]
        if missing:
            raise RepairError('未安装服务：' + '、'.join(missing) + '；请安装当前中控随包固件。', 'missing_service')
        known = devices(run('bluetoothctl', 'devices'))
        if not address and len(known) > 1:
            raise RepairError('有多只已记录手柄，请填写目标 MAC：' + '、'.join(sorted(known)), 'choose_device')
        address = address or next(iter(known), '')
        if address:
            text = info(address)
            name = property_value(text, 'Name')
            if name != NAME and (name is not None or property_value(text, 'Paired') == 'yes'):
                raise RepairError('所选设备不是 A+HOME 模式的 GameSir-Nova 2 Lite，未删除其配对。', 'wrong_device')
        emit('checking', '已确认目标手柄与已安装输入服务；' + (address or '尚无已记录手柄') + '。')
        session = None
        paused, phone_paused = False, False
        input_was_active = {}
        failure_reported = False
        receipt = {'status': 'error', 'operation': operation, 'address': address, 'message': '', 'warnings': []}
        try:
            evidence(receipt, address)
            if operation == 'repair' and receipt['bluetooth_connected'] and input_ready(receipt):
                receipt.update(status='completed', phase='ready', message='手柄连接正常；未停止服务、卸力或改动配对。')
                report_input(receipt)
                return receipt
            if operation == 'repair' and (not address or property_value(info(address), 'Paired') != 'yes'):
                receipt.update(status='completed', phase='pair_required', message='手柄尚未配对；请勾选“首次／重新配对”后执行配对。')
                emit('pair_required', receipt['message'], 'waiting', evidence=receipt)
                return receipt
            if operation == 'pair':
                # Only the explicitly selected pairing operation interrupts live inputs.
                input_was_active = {unit: active(unit) for unit in INPUTS}
                paused = True
                run('systemctl', 'stop', *INPUTS, timeout=20)
                robot_active = active('robotd.service')
                stop_motion()
                emit('pause_input', '配对期间实体输入已暂停；' + ('卸力流程已完成' if robot_active else 'robotd 未运行，未发送卸力指令') + '；未重启 robotd。')
                if loaded('btd.service') and active('btd.service'):
                    phone_paused = True
                    run('systemctl', 'stop', 'btd.service', timeout=15)
                    emit('phone_pause', '临时暂停原本运行的手机连接服务 btd；开机设置保持原样。')
                if not active('bluetooth.service'):
                    run('systemctl', 'start', 'bluetooth.service', timeout=15)
                session = BluetoothSession()
                session.command('power on', ['Changing power on succeeded'])
                if address and property_value(info(address), 'Name') == NAME:
                    session.command('remove ' + address, ['Device has been removed'])
                    emit('forget', '已按所选配对操作，仅删除 ' + address + ' 的旧记录／配对，包括未完成的配对记录。')
                reset_adapter(session)
                address = pair_device(session, address)
                receipt['address'] = address
                connect_hid(session, address)
            elif not receipt['bluetooth_connected'] or not receipt['physical']:
                if not active('bluetooth.service'):
                    run('systemctl', 'start', 'bluetooth.service', timeout=15)
                session = BluetoothSession()
                session.command('power on', ['Changing power on succeeded'])
                connect_hid(session, address)
            state = finish_input()
            receipt.update(address=address, **state, bluetooth_connected=connected(address))
            failure = input_failure(state, receipt['bluetooth_connected']) if not input_ready(state) or not receipt['bluetooth_connected'] else None
            report_input(receipt, failure)
            if failure:
                failure_reported = True
                raise failure
            receipt.update(status='completed', phase='ready', message='手柄连接已确认；蓝牙、实体输入、虚拟 Xbox 和 padd 均就绪。连接不自动 HOME 或启用策略。')
        except (RepairError, OSError, ValueError, subprocess.TimeoutExpired) as exc:
            receipt.update(status='error', phase=getattr(exc, 'phase', 'failed'), message=str(exc))
            if not failure_reported:
                emit(receipt['phase'], receipt['message'], 'failed')
        finally:
            # Cleanup has its own per-command bounds, even when the main transaction exhausted its budget.
            DEADLINE = None
            if session is not None:
                try:
                    session.close()
                except Exception as exc:
                    receipt['warnings'].append('蓝牙会话关闭失败：' + str(exc))
            if paused:
                for unit, was_active in input_was_active.items():
                    try:
                        if was_active and not active(unit):
                            run('systemctl', 'start', unit, timeout=15)
                    except Exception as exc:
                        receipt['warnings'].append(unit + ' 恢复失败：' + str(exc))
            if phone_paused:
                try:
                    run('systemctl', 'start', 'btd.service', timeout=15)
                    if not active('btd.service'):
                        raise RepairError('未确认 active')
                    receipt['phone_service_restored'] = True
                    emit('phone_restore', '手机连接服务 btd 已恢复操作前的运行状态；未修改开机设置。')
                except Exception as exc:
                    receipt['warnings'].append('手机连接服务 btd 恢复失败：' + str(exc))
                    emit('phone_restore', receipt['warnings'][-1], 'failed')
            if receipt['warnings']:
                receipt['message'] += '；' + '；'.join(receipt['warnings'])
            if session is not None or paused or receipt['status'] == 'error':
                try:
                    evidence(receipt, address)
                    if receipt.get('phase') == 'ready' and (not receipt['bluetooth_connected'] or not input_ready(receipt)):
                        receipt.update(status='error', phase='connection_changed', message='操作结束后的手柄连接发生变化，请查看分层状态。')
                        emit('connection_changed', receipt['message'], 'failed', evidence=receipt)
                except Exception as exc:
                    receipt['warnings'].append('最终状态读取失败：' + str(exc))
                    receipt['message'] += '；' + receipt['warnings'][-1]
        return receipt


if __name__ == '__main__':
    try:
        request = json.loads(sys.argv[1])
        result = repair(request['address'], request['operation'])
    except Exception as exc:
        result = {'status': 'error', 'phase': getattr(exc, 'phase', 'failed'), 'message': str(exc)}
        emit(result['phase'], result['message'], 'failed')
    print(json.dumps(result, ensure_ascii=False), flush=True)

"""####

    /// V315 `wifi_manager.py` 全文（经 sudo 包装器以 `-c` 发到 Zero，凭据只在 stdin）。
    public static let wifiManager: String = ####"""
"""On-demand NetworkManager maintenance over the console's existing SSH channel.

This source stays in the PC package. It neither installs firmware nor replaces
the existing boot/hotspot services. Requests arrive on stdin; secrets never
appear in process arguments or result objects.
"""
import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys
import time


RUNTIME = Path('/run/microduck-console-wifi')
PROFILE_DIR = Path('/etc/NetworkManager/system-connections')
UUID_RE = re.compile(r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\Z')
JOB_RE = re.compile(r'[0-9a-f]{24}\Z')


class WifiError(Exception):
    pass


def split_fields(line):
    """Decode nmcli --terse --escape yes, including escaped : and backslash."""
    fields, current = [], []
    i = 0
    while i < len(line):
        char = line[i]
        if char == '\\' and i + 1 < len(line) and line[i + 1] in ':\\':
            current.append(line[i + 1]); i += 2; continue
        if char == ':':
            fields.append(''.join(current)); current = []
        else:
            current.append(char)
        i += 1
    fields.append(''.join(current))
    return fields


def decode_value(value):
    # Values produced by --get-values have no colon delimiter.
    return ''.join(split_fields(value)) if '\\' in value else value


def valid_ssid(value):
    return (isinstance(value, str) and 1 <= len(value.encode('utf-8')) <= 32
            and not any(ord(c) < 32 or ord(c) == 127 for c in value))


def run(*args, timeout=15):
    try:
        result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                text=True, timeout=timeout,
                                env={**os.environ, 'LC_ALL': 'C', 'LANG': 'C'})
    except FileNotFoundError:
        raise WifiError('Zero 缺少网络管理工具，请检查 NetworkManager 是否已安装') from None
    except subprocess.TimeoutExpired:
        raise WifiError('Wi-Fi 操作超时，请检查 Zero 网络状态后刷新') from None
    if result.returncode:
        # NetworkManager stderr can contain arbitrary SSIDs and secret-agent
        # diagnostics. Keep it out of receipts and the PC system log.
        raise WifiError('Wi-Fi 操作未完成，请检查网络、密码和无线网卡状态后重试')
    return result.stdout


def private_dir(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise WifiError('Wi-Fi 临时任务目录权限异常，请重启 Zero 后重试')


def private_write(path, value):
    data = value.encode() if isinstance(value, str) else json.dumps(value, ensure_ascii=False).encode()
    temporary = path.with_name('.' + path.name + '-' + secrets.token_hex(6))
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(data); stream.flush(); os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


@contextlib.contextmanager
def operation_lock(runtime=RUNTIME):
    private_dir(runtime)
    fd = os.open(runtime / 'operation.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'r+') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise WifiError('已有 Wi-Fi 操作正在执行，请稍后刷新') from None
        yield


class Manager:
    def __init__(self, runner=run, runtime=RUNTIME, profile_dir=PROFILE_DIR):
        self.run, self.runtime, self.profile_dir = runner, Path(runtime), Path(profile_dir)

    def interface(self):
        rows = self.run('nmcli', '-t', '-e', 'yes', '-f', 'DEVICE,TYPE,STATE', 'device', 'status')
        wifi = [split_fields(line) for line in rows.splitlines()]
        wifi = [r for r in wifi if len(r) == 3 and r[1] == 'wifi' and re.fullmatch(r'[A-Za-z0-9_.-]{1,32}', r[0])]
        if not wifi:
            raise WifiError('Zero 未找到可用 Wi-Fi 网卡，请检查无线网卡和 NetworkManager')
        return next((r[0] for r in wifi if r[2] == 'connected'), wifi[0][0])

    def active_uuid(self, interface):
        rows = self.run('nmcli', '-t', '-e', 'yes', '-f', 'UUID,TYPE,DEVICE', 'connection', 'show', '--active')
        for line in rows.splitlines():
            row = split_fields(line)
            if len(row) == 3 and row[1] in ('wifi', '802-11-wireless') and row[2] == interface and UUID_RE.fullmatch(row[0]):
                return row[0].lower()
        return ''

    def profiles(self):
        persistent = persistent_uuids(self.profile_dir)
        rows = self.run('nmcli', '-t', '-e', 'yes', '-f', 'UUID,TYPE', 'connection', 'show')
        profiles = []
        for line in rows.splitlines():
            row = split_fields(line)
            if len(row) != 2 or row[1] not in ('wifi', '802-11-wireless') or not UUID_RE.fullmatch(row[0]):
                continue
            identity = row[0].lower()
            if identity not in persistent:
                continue
            values = self.run('nmcli', '-t', '-e', 'yes', '-g',
                              '802-11-wireless.ssid,802-11-wireless.mode,802-11-wireless-security.key-mgmt',
                              'connection', 'show', 'uuid', identity).splitlines()
            if len(values) != 3:
                raise WifiError('已保存 Wi-Fi 的回读格式异常，请刷新列表后重试')
            ssid, mode, security = map(decode_value, values)
            if mode not in ('', '--', 'infrastructure') or not valid_ssid(ssid):
                continue
            profiles.append({'uuid': identity, 'ssid': ssid, 'security': security if security != '--' else ''})
        return profiles

    def access_points(self, interface, scan=False):
        rows = self.run('nmcli', '-t', '-e', 'yes', '-f', 'SSID,SIGNAL,SECURITY',
                        'device', 'wifi', 'list', '--rescan', 'yes' if scan else 'no',
                        'ifname', interface, timeout=35 if scan else 15)
        best = {}
        for line in rows.splitlines():
            row = split_fields(line)
            if len(row) != 3 or not valid_ssid(row[0]):
                continue
            try:
                signal = max(0, min(100, int(row[1])))
            except ValueError:
                continue
            ap = {'ssid': row[0], 'signal': signal, 'security': '' if row[2] == '--' else row[2]}
            if row[0] not in best or signal > best[row[0]]['signal']:
                best[row[0]] = ap
        return best

    def status(self, scan=False):
        interface = self.interface()
        active = self.active_uuid(interface)
        addresses = parse_ipv4_addresses(self.run('nmcli', '-g', 'IP4.ADDRESS', 'device', 'show', interface))
        profiles = self.profiles()
        aps = self.access_points(interface, scan)
        networks = []
        known = set()
        for profile in profiles:
            ssid = profile['ssid']; known.add(ssid)
            remaining = {p['ssid'] for p in profiles if p['uuid'] != profile['uuid']}
            ap = aps.get(ssid, {})
            networks.append({**profile, 'signal': ap.get('signal'),
                             'security': ap.get('security', profile['security']),
                             'saved': True, 'connected': profile['uuid'] == active,
                             'can_forget': bool(remaining), 'in_range': ssid in aps})
        for ssid, ap in aps.items():
            if ssid not in known:
                networks.append({**ap, 'uuid': '', 'saved': False, 'connected': False,
                                 'can_forget': False, 'in_range': True})
        networks.sort(key=lambda n: (not n['connected'], not n['saved'], -(n['signal'] or 0), n['ssid'], n['uuid']))
        return {'accepted': True, 'interface': interface, 'active_uuid': active,
                'ipv4_addresses': addresses,
                'connected_ssid': next((p['ssid'] for p in profiles if p['uuid'] == active), ''),
                'saved_network_count': len(known), 'networks': networks}

    def busy(self):
        pending = self.runtime / 'pending.json'
        if not pending.exists():
            return False
        try:
            item = json.loads(pending.read_text())
            state = self.job(item.get('job_id', ''))
            return state['phase'] in ('scheduled', 'running')
        except (ValueError, KeyError, OSError, WifiError):
            raise WifiError('已有 Wi-Fi 任务状态异常，请重启 Zero 后重试') from None

    def forget(self, identity):
        if not isinstance(identity, str) or not UUID_RE.fullmatch(identity):
            raise WifiError('请选择已保存的 Wi-Fi 后再取消保存')
        identity = identity.lower()
        with operation_lock(self.runtime):
            if self.busy():
                raise WifiError('已有 Wi-Fi 连接任务，请等待完成后再取消保存')
            # Re-read while holding a process-wide lock. A stale UI or two
            # simultaneous requests can never bypass the final-network guard.
            profiles = self.profiles()
            if not any(p['uuid'] == identity for p in profiles):
                raise WifiError('该 Wi-Fi 已不存在或不是可取消保存的普通网络，请刷新列表')
            if not {p['ssid'] for p in profiles if p['uuid'] != identity}:
                raise WifiError('至少需要保留一个已保存的 Wi-Fi，不能取消保存最后一个')
            interface = self.interface()
            if self.active_uuid(interface) == identity:
                profile = next(p for p in profiles if p['uuid'] == identity)
                return self.schedule({'operation': 'forget', 'uuid': identity,
                                      'ssid': profile['ssid'], 'interface': interface,
                                      'profile_dir': str(self.profile_dir)})
            self.run('nmcli', '--wait', '15', 'connection', 'delete', 'uuid', identity, timeout=20)
            return {'accepted': True, 'message': '已取消保存所选 Wi-Fi',
                    'saved_network_count': len({p['ssid'] for p in self.profiles()})}

    def connect(self, payload):
        ssid, identity, password = payload.get('ssid'), payload.get('uuid', ''), payload.get('password', '')
        if not valid_ssid(ssid) or not isinstance(identity, str) or identity and not UUID_RE.fullmatch(identity):
            raise WifiError('Wi-Fi 名称或保存记录无效，请刷新列表后选择')
        if not isinstance(password, str) or len(password.encode('utf-8')) > 256 or any(c in password for c in '\r\n\0'):
            raise WifiError('Wi-Fi 密码格式无效')
        with operation_lock(self.runtime):
            if self.busy():
                raise WifiError('已有 Wi-Fi 连接任务，请等待完成后再连接')
            state = self.status()
            identity = identity.lower()
            selected = next((n for n in state['networks'] if n['ssid'] == ssid and n['uuid'] == identity), None)
            if selected is None:
                raise WifiError('所选 Wi-Fi 已变化或不在扫描列表中，请重新扫描')
            key_mgmt = ''
            if not identity:
                security = selected['security'].upper()
                if any(word in security for word in ('802.1X', 'EAP', 'WEP', 'OWE')):
                    raise WifiError('此 Wi-Fi 需要企业认证或特殊加密，请先在 Zero 配置后再连接')
                if security:
                    if not any(word in security for word in ('WPA', 'SAE', 'PSK')):
                        raise WifiError('暂不支持此 Wi-Fi 的加密方式')
                    raw_length = len(password.encode('utf-8'))
                    if not (8 <= raw_length <= 63 or re.fullmatch(r'[0-9A-Fa-f]{64}', password)):
                        raise WifiError('请输入 8–63 字节的 Wi-Fi 密码，或 64 位十六进制密钥')
                    key_mgmt = 'sae' if 'SAE' in security or 'WPA3' in security and not any(s in security for s in ('WPA1', 'WPA2')) else 'wpa-psk'
                elif password:
                    raise WifiError('此 Wi-Fi 为开放网络，无需输入密码')
            elif password:
                raise WifiError('已保存的 Wi-Fi 使用原有密码，请留空后连接')
            return self.schedule({'operation': 'connect', 'ssid': ssid, 'uuid': identity, 'password': password,
                                  'key_mgmt': key_mgmt, 'interface': state['interface'],
                                  'previous_uuid': state['active_uuid'], 'profile_dir': str(self.profile_dir)})

    def schedule(self, request):
        # Caller owns operation_lock. The unit survives the SSH transport and
        # returns a receipt before either network mutation is attempted.
        job_id = secrets.token_hex(12)
        task_dir = self.runtime / job_id
        private_dir(task_dir)
        private_write(task_dir / 'request.json', request)
        private_write(task_dir / 'worker.py', WORKER_SOURCE + '\nworker_main(sys.argv[1])\n')
        # ExecStopPost only removes the temporary request/code. Boot-only
        # hotspot decisions are never restarted by ordinary network operations.
        recovery = ('#!/bin/sh\nrm -f -- "' + str(task_dir / 'request.json') + '" "' + str(task_dir / 'worker.py') + '"\n')
        private_write(task_dir / 'recover.sh', recovery)
        operation = request['operation']
        initial = {'accepted': True, 'job_id': job_id, 'phase': 'scheduled',
                   'message': ('取消保存任务已提交；当前连接可能断开，请留意 Zero 的新 IP' if operation == 'forget'
                               else '连接任务已提交，正在等待切换 Wi-Fi；切换后 IP 可能变化'),
                   'created_at': time.time()}
        private_write(task_dir / 'status.json', initial)
        try:
            self.run('systemd-run', '--quiet', '--collect', '--unit=microduck-console-wifi-' + job_id,
                     '--on-active=2s', '--property=Type=oneshot', '--property=TimeoutStartSec=180',
                     '--property=TimeoutStopSec=30',
                     '--property=ExecStopPost=/bin/sh ' + str(task_dir / 'recover.sh'),
                     'python3', str(task_dir / 'worker.py'), str(task_dir), timeout=15)
        except Exception:
            for path in task_dir.iterdir():
                path.unlink()
            task_dir.rmdir()
            raise
        private_write(self.runtime / 'pending.json', {'job_id': job_id})
        return {**initial, 'scheduled': True}

    def job(self, job_id):
        if not isinstance(job_id, str) or not JOB_RE.fullmatch(job_id):
            raise WifiError('Wi-Fi 任务标识无效，请刷新列表')
        try:
            state = json.loads((self.runtime / job_id / 'status.json').read_text())
        except (OSError, ValueError):
            raise WifiError('未找到此 Wi-Fi 任务，Zero 可能已重启，请刷新列表') from None
        if state.get('phase') in ('scheduled', 'running') and time.time() - state.get('created_at', 0) > 220:
            state.update(phase='failed', message='Wi-Fi 任务未在规定时间内完成，请检查实际网络状态后刷新')
        return {k: state[k] for k in ('accepted', 'job_id', 'phase', 'message', 'ipv4_addresses') if k in state}


# This short detached worker is copied only into /run for the submitted task.
# It contains no credentials in its source or arguments. Its request disappears
# even if activation fails; the surviving status has no password.
WORKER_SOURCE = r'''
import configparser,fcntl,ipaddress,json,os,stat,subprocess,sys,time,uuid
from pathlib import Path

def parse_ipv4_addresses(text):
    addresses=[]
    for line in text.splitlines():
        try: address=ipaddress.IPv4Interface(line.strip()).ip
        except (ValueError,TypeError): continue
        value=str(address)
        if value not in addresses: addresses.append(value)
    return addresses

def nm(*args, timeout=55):
    p=subprocess.run(['nmcli',*args],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,
                     timeout=timeout,env={**os.environ,'LC_ALL':'C','LANG':'C'})
    if p.returncode: raise RuntimeError('network operation failed')

def write_private(path,text):
    tmp=path.with_name('.'+path.name+'-'+uuid.uuid4().hex)
    fd=os.open(tmp,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
    try:
        with os.fdopen(fd,'w') as f: f.write(text);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path)
    finally: tmp.unlink(missing_ok=True)

def key_escape(text):
    return text.replace('\\','\\\\').replace(' ','\\s').replace('\t','\\t')

def persistent_uuids(primary):
    found=set()
    paths=[Path(primary)]
    if str(primary)=='/etc/NetworkManager/system-connections':
        paths.append(Path('/usr/lib/NetworkManager/system-connections'))
    for directory in paths:
        if not directory.exists(): continue
        for path in directory.iterdir():
            if path.is_symlink() or not path.is_file(): continue
            c=configparser.RawConfigParser(interpolation=None,strict=False)
            try:
                if path.stat().st_size>256*1024: continue
                c.read_string(path.read_text())
                connection=c['connection']
                wireless=c['wifi'] if 'wifi' in c else c['802-11-wireless']
                if connection.get('type') not in ('wifi','802-11-wireless'): continue
                if wireless.get('mode','infrastructure')!='infrastructure' or not wireless.get('ssid'): continue
                found.add(str(uuid.UUID(connection['uuid'])))
            except (OSError,ValueError,KeyError,configparser.Error): continue
    return found

def forget_saved(identity,primary):
    persistent=persistent_uuids(primary)
    p=subprocess.run(['nmcli','-t','-e','yes','-f','UUID,TYPE','connection','show'],
                     capture_output=True,text=True,timeout=15,env={**os.environ,'LC_ALL':'C'})
    if p.returncode: raise RuntimeError('saved profiles unavailable')
    profiles=[]
    for line in p.stdout.splitlines():
        fields=line.split(':')
        if len(fields)!=2 or fields[1] not in ('wifi','802-11-wireless') or fields[0] not in persistent: continue
        q=subprocess.run(['nmcli','-g','802-11-wireless.mode','connection','show','uuid',fields[0]],
                         capture_output=True,text=True,timeout=10,env={**os.environ,'LC_ALL':'C'})
        if q.returncode: raise RuntimeError('saved profile unavailable')
        if q.stdout.strip() in ('','--','infrastructure'): profiles.append(fields[0])
    if identity not in profiles: raise ValueError('所选 Wi-Fi 已不存在，请刷新列表')
    if len([p for p in profiles if p!=identity])<1:
        raise ValueError('至少需要保留一个已保存的 Wi-Fi，不能取消保存最后一个')
    nm('--wait','15','connection','delete','uuid',identity,timeout=20)

def worker_main(directory):
    task=Path(directory);request=task/'request.json';created='';profile=None;cfg={}
    status=json.loads((task/'status.json').read_text())
    def report(phase,message):
        status.update(phase=phase,message=message)
        write_private(task/'status.json',json.dumps(status,ensure_ascii=False))
    fd=os.open(task.parent/'operation.lock',os.O_RDWR|os.O_NOFOLLOW)
    with os.fdopen(fd,'r+') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        try:
            cfg=json.loads(request.read_text())
            if cfg.get('operation')=='forget':
                report('running','正在取消保存当前 Wi-Fi；连接可能断开')
                forget_saved(cfg['uuid'],cfg['profile_dir'])
                report('forgotten','已取消保存所选 Wi-Fi，其他已保存网络仍保留；请根据实际 IP 重连中控')
                return
            report('running','正在连接所选 Wi-Fi，切换后 IP 可能变化')
            identity=cfg['uuid']
            if not identity:
                identity=str(uuid.uuid4());created=identity
                profile=Path(cfg['profile_dir'])/('microduck-console-'+identity+'.nmconnection')
                text=('[connection]\nid=Microduck Console '+identity+'\nuuid='+identity+
                      '\ntype=wifi\nautoconnect=true\n\n[wifi]\nmode=infrastructure\nssid='+
                      ';'.join(str(b) for b in cfg['ssid'].encode('utf-8'))+';\n')
                if cfg['key_mgmt']:
                    text+='\n[wifi-security]\nkey-mgmt='+cfg['key_mgmt']+'\npsk='+key_escape(cfg['password'])+'\n'
                text+='\n[ipv4]\nmethod=auto\n\n[ipv6]\nmethod=auto\n'
                write_private(profile,text)
                nm('connection','load',str(profile),timeout=15)
            nm('--wait','45','connection','up','uuid',identity,'ifname',cfg['interface'],timeout=55)
            # A successful activation alone is not enough: confirm this UUID is
            # active on the selected wireless interface and has an IPv4 address.
            p=subprocess.run(['nmcli','-t','-e','yes','-f','UUID,DEVICE','connection','show','--active'],
                             capture_output=True,text=True,timeout=10,env={**os.environ,'LC_ALL':'C'})
            rows=p.stdout.splitlines()
            if p.returncode or identity+':'+cfg['interface'] not in rows: raise RuntimeError('wrong active profile')
            p=subprocess.run(['nmcli','-g','IP4.ADDRESS','device','show',cfg['interface']],
                             capture_output=True,text=True,timeout=10,env={**os.environ,'LC_ALL':'C'})
            addresses=parse_ipv4_addresses(p.stdout)
            if p.returncode or not addresses: raise RuntimeError('no IPv4 address')
            status['ipv4_addresses']=addresses
            report('connected','已连接所选 Wi-Fi；如果中控断开，请填写 Zero 的新 IP 后重连')
        except Exception as error:
            if created:
                try: nm('--wait','10','connection','delete','uuid',created,timeout=15)
                except Exception: pass
                if profile: profile.unlink(missing_ok=True)
            restored=False
            if cfg.get('previous_uuid'):
                try:
                    nm('--wait','20','connection','up','uuid',cfg['previous_uuid'],'ifname',cfg['interface'],timeout=25)
                    restored=True
                except Exception: pass
            if cfg.get('operation')=='forget':
                report('failed',str(error) if isinstance(error,ValueError) else '取消保存未完成，请刷新检查实际保存列表')
            else:
                report('failed','Wi-Fi 连接失败，请检查密码和信号；'+('已恢复原网络连接' if restored else '原有 Wi-Fi 保存信息已保留，请刷新检查实际连接'))
        finally:
            request.unlink(missing_ok=True)
            (task/'worker.py').unlink(missing_ok=True)
'''

# Use the identical persistent-profile parser in the foreground and detached
# worker. Reading these files never sends their password values to the PC.
_worker_helpers = {}
exec(WORKER_SOURCE, _worker_helpers)
persistent_uuids = _worker_helpers['persistent_uuids']
parse_ipv4_addresses = _worker_helpers['parse_ipv4_addresses']


def execute(payload, manager=None):
    if not isinstance(payload, dict):
        raise WifiError('Wi-Fi 请求格式无效')
    fields = {'status': {'action'}, 'scan': {'action'}, 'connect': {'action', 'ssid', 'uuid', 'password'},
              'forget': {'action', 'uuid'}, 'job': {'action', 'job_id'}}
    action = payload.get('action')
    if action not in fields or set(payload) - fields[action]:
        raise WifiError('Wi-Fi 操作或参数不受支持')
    manager = manager or Manager()
    if action in ('status', 'scan'):
        return manager.status(scan=action == 'scan')
    if action == 'connect':
        return manager.connect(payload)
    if action == 'forget':
        return manager.forget(payload.get('uuid'))
    return manager.job(payload.get('job_id'))


def main():
    try:
        if os.geteuid() != 0:
            raise WifiError('Wi-Fi 操作需要 Zero sudo 权限，请填写 SSH / sudo 密码后重试')
        raw = sys.stdin.read(12289)
        if len(raw.encode('utf-8')) > 12288:
            raise WifiError('Wi-Fi 请求过长')
        # sudo -S may leave its input line unread when a credential was cached.
        # The PC always sends the single-line JSON request last.
        lines = [line for line in raw.splitlines() if line.strip()]
        if not lines:
            raise WifiError('未收到 Wi-Fi 操作请求')
        result = execute(json.loads(lines[-1]))
    except WifiError as exc:
        result = {'accepted': False, 'error': str(exc), 'message': str(exc)}
    except (OSError, ValueError, UnicodeError):
        result = {'accepted': False, 'error': 'Wi-Fi 配置读写失败，请检查 Zero 文件系统和网络状态',
                  'message': 'Wi-Fi 配置读写失败，请检查 Zero 文件系统和网络状态'}
    print(json.dumps(result, ensure_ascii=False), flush=True)


if __name__ == '__main__':
    main()

"""####

    /// V315 `hotspot_control.py` 全文。
    public static let hotspotControl: String = ####"""
"""Schedule an explicit Wi-Fi reset using this release's installed portal.

Runs as root on Zero through the existing management SSH channel. No robot IPC.
The queue receipt is deliberately not an assertion that an AP has started.
"""
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import subprocess
import sys
import zlib

R5_SHA256 = '71fef0e3c179e6a39f04029dbbe937515a8c446918763e1d6fc33910bf0bc0c7'
R7_MODULE_SHA256 = '3b23f4224af343b88e92410ca6bd4bcbc10165bfadf626cd5e445379b67db191'
SSID = 'Microduck-kissqy'
PASSWORD = '12345678'
PORTAL_URL = 'http://10.42.0.1:8088'
FUNCTIONS = ('log', 'die', 'legacy_wifi_files', 'wifi_uuids_to_remove',
             'write_hotspot_profile', 'remove_wifi_profiles')


def run(*args, timeout=12):
    result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    missing_unit = (args[:2] == ('systemctl', 'show')
                    and '--property=ActiveState' in args
                    and result.stdout.strip() == 'inactive')
    if result.returncode and not missing_unit:
        # Never copy arbitrary NetworkManager output, profile names or secrets.
        raise RuntimeError('热点操作预检或调度失败；尚未确认执行，请查看 Zero 系统日志')
    return result.stdout


def decode_original(encoded):
    if not isinstance(encoded, str) or len(encoded) > 120000:
        raise ValueError('R5 原脚本传输长度无效')
    packed = base64.b64decode(encoded, validate=True)
    decoder = zlib.decompressobj(16 + zlib.MAX_WBITS)
    source = decoder.decompress(packed, 128 * 1024 + 1)
    if len(source) > 128 * 1024 or not decoder.eof or decoder.unused_data:
        raise ValueError('R5 原脚本压缩格式无效')
    if hashlib.sha256(source).hexdigest() != R5_SHA256:
        raise ValueError('R5 原脚本校验失败；未清除 Wi-Fi')
    return source


def r5_portal(original):
    return original.split(b'#__PORTAL_BEGIN__\n', 1)[1].split(b'#__PORTAL_END__', 1)[0]


def r5_functions(original, root=Path('/')):
    """Only these original function bodies are loaded; no installer dispatch."""
    source = original.decode('utf-8')
    path = lambda name: str(root / name.lstrip('/'))
    values = {'AP_NAME': SSID, 'AP_PASSWORD': PASSWORD, 'AP_IP': '10.42.0.1',
              'PORT': '8088', 'WIFI_DIR': path('/etc/NetworkManager/system-connections'),
              'HOTSPOT_FILE': path('/etc/NetworkManager/system-connections/Microduck-Setup.nmconnection')}
    header = 'set -Eeuo pipefail\numask 077\n' + ''.join(
        key + '=' + shlex.quote(value) + '\n' for key, value in values.items())
    bodies = []
    for name in FUNCTIONS:
        start = source.index(name + '(){')
        body_start = start + len(name) + 3
        next_function = re.search(r'^\w+\(\)\{', source[body_start:], re.M)
        end = body_start + next_function.start() if next_function else len(source)
        bodies.append(source[start:end].rstrip() + '\n')
    return header + '\n'.join(bodies)


def atomic_write(path, data, mode=0o600):
    temporary = path.with_name('.' + path.name + '-' + secrets.token_hex(6))
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    try:
        with os.fdopen(fd, 'wb') as output:
            output.write(data); output.flush(); os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def worker_script(library, interface, root=Path('/')):
    quote = shlex.quote
    state = root / 'var/lib/microduck-wifi-setup'
    # This path is an explicit, confirmed reset request, not automatic recovery.
    # Clear saved profiles before starting the explicitly requested AP.
    return ('#!/bin/bash\nset -Eeuo pipefail\numask 077\n'
            'source ' + quote(str(library)) + '\nIFACE=' + quote(interface) + '\n'
            'systemctl is-active --quiet NetworkManager.service\n'
            'test "$(nmcli -g WIFI-PROPERTIES.AP device show "$IFACE")" = yes\n'
            'test -z "$(legacy_wifi_files)"\n'
            'write_hotspot_profile\n'
            'systemctl stop microduck-setup.service\n'
            'rm -f -- ' + ' '.join(quote(str(state / name)) for name in
                ('skip-until-sealed', 'provisioned', 'ap-verified')) + '\n'
            'remove_wifi_profiles\n'
            'if test -n "$(wifi_uuids_to_remove)"; then\n'
            '  echo "仍有 Wi-Fi 配置未删除，未继续手动开启热点。" >&2\n'
            '  exit 1\nfi\n'
            'systemctl reset-failed microduck-setup.service\n'
            'systemctl enable microduck-setup.service >/dev/null\n'
            'systemctl start microduck-setup.service\n'
            'systemctl is-active --quiet microduck-setup.service\n')


def schedule(original, runner=run, root=Path('/'), which=shutil.which, uid=os.geteuid):
    if uid() != 0:
        raise RuntimeError('开启热点需要 Zero sudo 权限；未清除 Wi-Fi')
    if hashlib.sha256(original).hexdigest() != R5_SHA256:
        raise ValueError('R5 原脚本校验失败；未清除 Wi-Fi')
    for command in ('nmcli', 'systemctl', 'systemd-run', 'dnsmasq', 'bash',
                    'python3', 'chpasswd', 'ssh-keygen', 'getent'):
        if not which(command):
            raise RuntimeError('缺少配网依赖，请重新安装本版配套固件；未清除 Wi-Fi')
    program = root / 'usr/local/sbin/microduck-public-image'
    portal = root / 'usr/local/libexec/microduck-setup-portal.py'
    unit = root / 'etc/systemd/system/microduck-setup.service'
    for path in (program, portal, unit):
        if not path.is_file() or path.is_symlink():
            raise RuntimeError('尚未完整安装本版配网组件，请重新安装本版配套固件；未清除 Wi-Fi')
    mismatches = [path.name for path, expected_bytes in
                  ((program, original), (portal, r5_portal(original)))
                  if path.read_bytes() != expected_bytes]
    if mismatches:
        raise RuntimeError('配网组件与本版固件不一致：' + '、'.join(mismatches)
                           + '；请重新安装本版配套固件；未清除 Wi-Fi')
    module = root / 'usr/local/libexec/microduck_wifi_r7.py'
    if (module.is_symlink() or not module.is_file()
            or hashlib.sha256(module.read_bytes()).hexdigest() != R7_MODULE_SHA256):
        raise RuntimeError('热点启动模块缺失或与本版不一致，请重新安装本版配套固件；未清除 Wi-Fi')
    runner('systemctl', 'is-active', '--quiet', 'NetworkManager.service')
    runner('getent', 'passwd', 'radxa')
    devices = runner('nmcli', '-t', '-f', 'DEVICE,TYPE', 'device', 'status')
    interfaces = [line.split(':')[0] for line in devices.splitlines()
                  if line.endswith(':wifi')]
    if not interfaces or not re.fullmatch(r'[A-Za-z0-9_.-]{1,32}', interfaces[0]):
        raise RuntimeError('未找到可用 Wi-Fi 网卡；未清除 Wi-Fi')
    interface = interfaces[0]
    if runner('nmcli', '-g', 'WIFI-PROPERTIES.AP', 'device', 'show', interface).strip() != 'yes':
        raise RuntimeError('未确认无线网卡支持热点；未清除 Wi-Fi')
    starts = re.findall(r'^ExecStart=(.*)$', unit.read_text(), re.M)
    expected = '/usr/bin/python3 ' + str(portal) + ' --serve ' + interface
    if starts not in ([expected], ['/usr/bin/python3 ' + str(portal) + ' --serve auto']) or runner('systemctl', 'show', '--property=DropInPaths',
                                    '--value', 'microduck-setup.service').strip():
        raise RuntimeError('R5 配网服务启动配置不匹配；未清除 Wi-Fi')
    state = root / 'run'
    if (state / 'microduck-wifi-test-restore').exists():
        raise RuntimeError('R5 热点测试尚未结束；未清除 Wi-Fi')
    for other in ('microduck-image-seal.timer', 'microduck-ap-test.timer',
                  'microduck-ap-test.service', 'microduck-ap-restore.timer'):
        active = runner('systemctl', 'show', '--property=ActiveState', '--value', other).strip()
        if active in ('active', 'activating', 'reloading'):
            raise RuntimeError('已有 R5 测试或镜像封存任务；未清除 Wi-Fi')
    functions = r5_functions(original, root)
    if runner('/bin/bash', '-c', functions + '\nlegacy_wifi_files\n').strip():
        raise RuntimeError('发现非 NetworkManager 的旧 Wi-Fi 配置，请先人工处理；未清除 Wi-Fi')
    runtime = root / 'run/microduck-hotspot-reset'
    runtime.mkdir(mode=0o700, parents=True, exist_ok=True)
    if runtime.is_symlink() or runtime.stat().st_mode & 0o077:
        raise RuntimeError('热点任务目录权限异常；未清除 Wi-Fi')
    lock_path = runtime / 'submit.lock'
    fd = os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'r+') as lock:
        try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError('已有热点切换请求正在提交；未重复执行') from None
        pending = runtime / 'pending.json'
        if pending.exists():
            previous = json.loads(pending.read_text()).get('unit', '')
            if not re.fullmatch(r'microduck-hotspot-reset-[0-9a-f]{16}', previous):
                raise RuntimeError('热点任务状态无效，请重启后核对；未清除 Wi-Fi')
            for suffix in ('.timer', '.service'):
                active = runner('systemctl', 'show', '--property=ActiveState', '--value',
                                previous + suffix).strip()
                if active in ('active', 'activating', 'reloading'):
                    raise RuntimeError('热点切换任务已调度；未重复执行')
        name = 'microduck-hotspot-reset-' + secrets.token_hex(8)
        task = runtime / name
        task.mkdir(mode=0o700)
        library = task / 'r5-functions.sh'
        worker = task / 'reset.sh'
        atomic_write(library, functions.encode())
        atomic_write(worker, worker_script(library, interface, root).encode(), 0o700)
        # Preparation loads the AP profile but does not disconnect any network.
        runner('/bin/bash', '-c', 'source ' + shlex.quote(str(library)) +
               '\nIFACE=' + shlex.quote(interface) + '\nwrite_hotspot_profile\n')
        atomic_write(pending, json.dumps({'unit': name}).encode())
        runner('systemd-run', '--quiet', '--collect', '--unit=' + name,
               '--on-active=5s', '--timer-property=AccuracySec=1s',
               '--property=Type=oneshot', '--property=TimeoutStartSec=120',
               '/bin/bash', str(worker))
        return {'accepted': True, 'queued': True, 'delay_seconds': 5,
                'ssid': SSID, 'password': PASSWORD, 'portal_url': PORTAL_URL,
                'unit': name, 'r5_sha256': R5_SHA256, 'hotspot_revision': 'R10-boot-only',
                'message': '热点切换任务已调度，约5秒后断开网络；配网时需设置Zero登录密码。热点是否出现请用手机确认。'}


if __name__ == '__main__':
    try:
        if len(sys.argv) != 2: raise ValueError('热点请求参数无效')
        print(json.dumps(schedule(decode_original(sys.argv[1])), ensure_ascii=False))
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

"""####

    /// V315 `mode_switch_observer.py` 全文（切换标定 / 运动模式）。
    public static let modeSwitchObserver: String = ####"""
"""Finish mode management without holding recovery menus on missing hardware.

Executed through the existing authenticated sudo management channel. Only the
child service.sh process group belongs to this observer. robotd is owned by
systemd and is never stopped, restarted or signalled by this module.
"""
import ctypes
import json
import os
import re
import signal
import subprocess
import sys

SCRIPT = '/opt/robot/feetech-ft5-r5/service.sh'
DAEMON = '/opt/robot/feetech-ft5-r5/robotd'


def stop_observer(process):
    """Release our script, passive startup waiter and management lock only."""
    if process.returncode is not None:
        return
    try:
        if os.getpgid(process.pid) != process.pid:
            raise RuntimeError('模式观察进程归属无法确认，未发送停止信号')
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        process.wait(timeout=.75)
    except subprocess.TimeoutExpired:
        pass
    finally:
        # A shell may exit before its passive waiter. Release both, including
        # an inherited flock descriptor; never signal the systemd-owned daemon.
        try:os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:pass
    process.wait(timeout=1.5)
    # The one-shot wrapper adopts only its own orphaned descendants. Waiting
    # for them confirms inherited lock descriptors have actually been closed.
    while True:
        try:os.waitpid(-process.pid, 0)
        except ChildProcessError:break


def verify_mode(target, runner=subprocess.run):
    result = runner(['systemctl', 'show', 'robotd.service', '-p', 'ActiveState',
                     '-p', 'MainPID', '-p', 'ExecStart'], capture_output=True,
                    text=True, timeout=4)
    if result.returncode:
        raise RuntimeError('无法确认机器人服务当前模式：' + result.stderr.strip())
    state = dict(line.split('=', 1) for line in result.stdout.splitlines() if '=' in line)
    command = state.get('ExecStart', '')
    actual = 'commissioning' if re.search(r'(?<!\S)--commissioning(?=[;\s]|$)', command) else 'motion'
    if (state.get('ActiveState') != 'active' or not state.get('MainPID', '').isdigit()
            or int(state['MainPID']) <= 0
            or not re.search(r'(?:^|[=\s])' + re.escape(DAEMON) + r'(?=[;\s]|$)', command)
            or actual != target):
        raise RuntimeError('机器人服务当前模式尚未确认，未报告切换完成')
    return {'mode': actual, 'pid': int(state['MainPID']), 'service_running': True}


def observe_mode(target, *, command=None, emit=None, verify=verify_mode):
    if target not in ('motion', 'commissioning'):
        raise ValueError('机器人模式无效')
    if command is None:
        command = ['/bin/bash', SCRIPT, 'enable' if target == 'motion' else 'disable']
    if emit is None:
        emit = lambda line: print(line, end='', flush=True)
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.prctl(36, 1, 0, 0, 0) != 0:  # Linux PR_SET_CHILD_SUBREAPER
        raise OSError(ctypes.get_errno(), '无法建立本次模式观察进程的回收归属')
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, errors='replace', bufsize=1, start_new_session=True,
                               env={**os.environ, 'MICRODUCK_INSTALL_LOG': '1'})
    last = {}
    try:
        for line in process.stdout:
            emit(line)
            try:report = json.loads(line).get('robotd_startup')
            except (ValueError, AttributeError):continue
            if not isinstance(report, dict) or not isinstance(report.get('steps'), dict):
                continue
            steps = report['steps']
            if (not steps or any(n not in {'1', '2', '3', '4'} or not isinstance(row, dict)
                    or row.get('status') not in {'starting', 'waiting', 'success', 'failed'}
                    or not isinstance(row.get('detail', ''), str) for n, row in steps.items())):
                continue
            last = report
            hardware = steps.get('2')
            if (steps.get('1', {}).get('status') == 'success'
                    and not any(row['status'] == 'failed' for row in steps.values())
                    and isinstance(hardware, dict) and hardware.get('status') == 'waiting'
                    and isinstance(hardware.get('detail'), str)):
                # This is the installed script's passive startup observer, after
                # systemd has started the intended service. Do not wait 60 seconds
                # for unplugged hardware, or report the hardware as ready.
                stop_observer(process)
                actual = verify(target)
                return {**actual, 'startup_pending': True, 'startup': report,
                        'message': '服务模式已设置；硬件尚未准备好，可直接切换到测试或编号模式。'}
        code = process.wait()
        if code:
            failed = next((row.get('detail') for row in last.get('steps', {}).values()
                           if isinstance(row, dict) and row.get('status') == 'failed'), '')
            raise RuntimeError(f'模式设置未完成（退出码 {code}）' + ('：' + failed if failed else '；完整原因见服务日志'))
        return {**verify(target), 'startup_pending': False,
                'message': '服务模式设置已完成；就绪状态以实时反馈为准。'}
    finally:
        stop_observer(process)
        process.stdout.close()


if __name__ == '__main__':
    try:
        answer = observe_mode(sys.argv[1])
        print(json.dumps({'mode_switch_result': answer}, ensure_ascii=False), flush=True)
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
        print(str(exc), file=sys.stderr, flush=True)
        sys.exit(1)

"""####

    /// V315 `startup_diagnostic.py` 全文（只读启动 / UART / 网络诊断）。
    public static let startupDiagnostic: String = ####"""
"""One requested, read-only boot/UART/network report; never opens ttyS2."""
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess

COMMANDS = (
    ('services', ['systemctl', 'show', 'robotd.service', 'padd.service', 'gamesir-xboxd.service',
                  'NetworkManager.service', 'bluetooth.service', 'btd.service',
                  'ssh.service', 'sshd.service',
                  '-p', 'Id', '-p', 'ActiveState', '-p', 'SubState', '-p', 'MainPID',
                  '-p', 'Result', '-p', 'ExecMainStatus', '-p', 'ExecStart']),
    ('uart_owner', ['fuser', '/dev/ttyS2']),
    ('network_addresses', ['ip', '-brief', 'address']),
    ('network_routes', ['ip', 'route']),
    ('bluetooth', ['bluetoothctl', 'show']),
    ('robot_boot_log', ['journalctl', '-b', '-u', 'robotd.service', '-n', '100', '--no-pager', '-o', 'short-monotonic']),
    ('radio_network_log', ['journalctl', '-b', '-u', 'NetworkManager.service', '-u', 'bluetooth.service', '-u', 'btd.service', '-n', '100', '--no-pager', '-o', 'short-monotonic']),
    ('kernel_boot_log', ['journalctl', '-k', '-b', '-n', '150', '--no-pager', '-o', 'short-monotonic']),
    ('previous_kernel_log', ['journalctl', '-k', '-b', '-1', '-n', '100', '--no-pager', '-o', 'short-monotonic']),
    ('listening_sockets', ['ss', '-ltnp']),
    ('ssh_boot_log', ['journalctl', '-b', '-u', 'ssh.service', '-u', 'sshd.service', '-n', '80', '--no-pager', '-o', 'short-monotonic']),
)


def collect():
    sections = []
    for name, command in COMMANDS:
        try:
            result = subprocess.run(command, capture_output=True, text=True, errors='replace', timeout=5)
            text = (result.stdout + '\n' + result.stderr).strip()[-24000:]
            sections.append({'name': name, 'exit_code': result.returncode, 'text': text})
        except (OSError, subprocess.TimeoutExpired) as exc:
            sections.append({'name': name, 'error': str(exc)})
    for name, path in (('boot_id', '/proc/sys/kernel/random/boot_id'),
                       ('uart_fifo', '/sys/class/tty/ttyS2/rx_trig_bytes'),
                       ('uart_state', '/var/lib/robot/feetech-ft5/r5/uart-state.json'),
                       ('serial_driver', '/proc/tty/driver/serial')):
        try:
            sections.append({'name': name, 'text': Path(path).read_text(errors='replace')[:24000]})
        except OSError as exc:
            sections.append({'name': name, 'error': str(exc)})
    return {'message': '启动、UART 与网络诊断已收集，可下载 JSON。',
            'diagnostic': {'schema': 'microduck-startup-diagnostic/v1',
                           'created_at': datetime.now(timezone.utc).isoformat(), 'sections': sections}}


if __name__ == '__main__':
    print(json.dumps(collect(), ensure_ascii=False), flush=True)

"""####

    /// V315 `chorale_setup.py` 全文（首次启用合唱；会重启 robotd）。
    public static let choraleSetup: String = ####"""
"""One-shot opt-in for the existing native chorale; run on Zero via service SSH."""
import copy
import json
from pathlib import Path
import socket
import subprocess
import sys
import tomllib

BASE = Path('/opt/robot/feetech-ft5-r5')
CONFIG = Path('/etc/robot/feetech-ft5/robotd.toml')


def enabled_config(data):
    result = copy.deepcopy(data)
    result.setdefault('chorale', {})['accept'] = True
    result.setdefault('audio', {})['enabled'] = True
    return result


def rpc(path, method):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(5)
        client.connect(path)
        client.sendall((json.dumps({'jsonrpc': '2.0', 'id': 1,
                                   'method': method, 'params': {}}) + '\n').encode())
        with client.makefile('rb') as stream:
            reply = json.loads(stream.readline(262145))
    if reply.get('error'):
        raise RuntimeError(reply['error'].get('message', str(reply['error'])))
    if reply.get('id') != 1 or not isinstance(reply.get('result'), dict):
        raise RuntimeError('机器人服务回执无效')
    return reply['result']


def torque_off(report):
    native = report.get('native') or report
    return (not report.get('torque_off_pending') and
            (report.get('torque_state') == 'off' if report.get('mode') == 'commissioning'
             else native.get('torque_state_confirmed') is False))


def run(*args):
    result = subprocess.run(args, capture_output=True, text=True, timeout=30)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or '命令失败：' + ' '.join(args))
    return result.stdout.strip()


def prepare(path='/run/robotd.sock', config=CONFIG):
    # No relax, HOME or enable is implicit in a sound feature.
    if not torque_off(rpc(path, 'robot.busStatus')):
        raise RuntimeError('首次启用会重启 robotd；请先让鸭子坐稳并点击“停止并松开”，确认扭矩 OFF')
    for unit in ('bluetooth.service', 'btd.service'):
        if run('systemctl', 'show', unit, '--property=LoadState', '--value') != 'loaded':
            raise RuntimeError('缺少 ' + unit + '；当前基础系统未安装官方蓝牙合唱通道，请把此提示发来排查')
    data = tomllib.loads(config.read_text(encoding='utf-8'))
    bank = Path(data.get('audio', {}).get('bank', '/var/lib/robot/sounds'))
    if not (bank / '.seed').is_file() or not any(bank.rglob('*.wav')):
        raise RuntimeError('原生音库尚未准备好；请先用“升级固件”安装本包的声音组件，再启用合唱')
    run('systemctl', 'start', 'bluetooth.service')
    run('systemctl', 'enable', '--now', 'btd.service')
    for unit in ('bluetooth.service', 'btd.service'):
        if run('systemctl', 'is-active', unit) != 'active':
            raise RuntimeError(unit + ' 尚未正常运行')
    sys.path.insert(0, str(BASE))
    from configure import atomic_write, dumps
    updated = enabled_config(data)
    text = dumps(updated)
    if tomllib.loads(text) != updated:
        raise RuntimeError('合唱配置序列化失败，未写入')
    atomic_write(config, text)
    # A previous attempt may have saved the file but failed to restart; retry applies it too.
    run('systemctl', 'restart', 'robotd.service')
    return {'accepted': True, 'message': '合唱已启用，蓝牙合唱服务已运行并设为开机启动。等待数据恢复后，两只各点“开始合唱”；不会自动 HOME 或开始运动。'}


if __name__ == '__main__':
    try:
        print(json.dumps(prepare(sys.argv[1] if len(sys.argv) > 1 else '/run/robotd.sock'), ensure_ascii=False))
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)

"""####

    /// V315 `manage_stdin.WRAPPER_SOURCE`：把 sudo 认证与业务 stdin 分开的固定包装器。
    public static let manageWrapper: String = ####"""

import os
import sys

MAGIC = b"\0MICRODUCK-MANAGE-STDIN-V1\0"
MAX_INPUT_BYTES = 524288
MAX_AUTH_BYTES = 1024

def exact(stream, size):
    parts = []
    while size:
        part = stream.read(size)
        if not part:
            raise ValueError()
        parts.append(part)
        size -= len(part)
    return b"".join(parts)

def main():
    stream = sys.stdin.buffer
    first = exact(stream, 1)
    if first != b"\0":
        # The optional password line was not consumed by sudo. Read bytes only;
        # do not parse, decode, echo or forward any part of this line.
        count = 0
        while first != b"\n":
            count += 1
            if count > MAX_AUTH_BYTES:
                raise ValueError()
            first = exact(stream, 1)
        first = exact(stream, 1)
    if first != b"\0" or first + exact(stream, len(MAGIC) - 1) != MAGIC:
        raise ValueError()
    header = stream.readline(16)
    if not header.endswith(b"\n") or not header[:-1].isdigit():
        raise ValueError()
    size = int(header[:-1])
    if size > MAX_INPUT_BYTES or str(size).encode("ascii") + b"\n" != header:
        raise ValueError()
    payload = exact(stream, size)
    if stream.read(1) or len(sys.argv) < 2:
        raise ValueError()
    descriptor = os.memfd_create("microduck-manage-input", os.MFD_CLOEXEC)
    try:
        offset = 0
        while offset < len(payload):
            written = os.write(descriptor, payload[offset:])
            if written <= 0:
                raise OSError()
            offset += written
        os.lseek(descriptor, 0, os.SEEK_SET)
        os.dup2(descriptor, 0, inheritable=True)
    finally:
        if descriptor != 0:
            os.close(descriptor)
    os.execvp(sys.argv[1], sys.argv[1:])

try:
    main()
except BaseException:
    sys.stderr.write("管理输入帧无效或无法执行，命令未重发\n")
    sys.exit(125)

"""####

    /// V315 `manage_stdin.STREAM_WRAPPER_SOURCE`：维护流会话的空启动帧包装器。
    public static let streamWrapper: String = ####"""

import os,sys
def exact(n):
    data=b''
    while len(data)<n:
        part=os.read(0,n-len(data))
        if not part:raise ValueError()
        data+=part
    return data
try:
    first=exact(1)
    if first!=b'\0':
        count=0
        while first!=b'\n':
            count+=1
            if count>1024:raise ValueError()
            first=exact(1)
        first=exact(1)
    magic=b'\0MICRODUCK-MANAGE-STDIN-V1\0'
    if first!=b'\0' or first+exact(len(magic)-1)!=magic or exact(2)!=b'0\n' or len(sys.argv)<2:raise ValueError()
    os.execvp(sys.argv[1],sys.argv[1:])
except BaseException:
    sys.stderr.write('维护会话认证帧无效\n');sys.exit(2)

"""####

    /// V315 `maintenance_positions.POSITION_CALL_SOURCE`：编号调用的位置屏障包装。
    public static let positionCall: String = ####"""

import json,runpy,sys,time
from pathlib import Path
sys.path.insert(0,str(Path(sys.argv[1]).parent))
w=runpy.run_path(sys.argv[1]);request=json.loads(sys.stdin.buffer.readline(8193))
try:answer=w['execute'](request)
except Exception as e:answer={'error':str(e),'code':getattr(e,'code',503),**getattr(e,'detail',{})}
if (isinstance(answer,dict) and answer.get('error') and answer.get('code')==409
        and 'active' not in answer and isinstance(request,dict) and request.get('action')=='center-calibrate'):
    try:answer['_position_failure_state']=w['execute']({'action':'status','token':request.get('token')})
    except Exception:pass
if isinstance(answer,dict):answer['_position_barrier_ns']=time.monotonic_ns()
print(json.dumps(answer,ensure_ascii=False,allow_nan=False),flush=True)

"""####

    /// V315 `maintenance_components.REMOTE_SOURCE`：在 Zero 上 inspect / stop / prepare 维护组件。
    public static let benchRemote: String = ####"""

import base64,fcntl,hashlib,json,os,re,shutil,socket,stat,subprocess,sys,tempfile,time
from pathlib import Path
INSTALL=Path('/opt/robot/feetech-ft5-r5')
COMPONENTS=INSTALL/'maintenance-components'
LOCK=Path('/run/microduck-service-management.lock')
SOCKET='/run/microduck-maintenance.sock'
PORT='/dev/ttyS2'
FILES=('maintenance_worker.py','board_audio.py','ai_hat_audio.py','ai_audio_meter.py')
MAX_FILE=65536
MAX_WORKER=98304
MAX_TOTAL=131072
MAX_REQUEST=262144

class BenchError(RuntimeError):
    pass

def system_state():
    p=subprocess.run(['systemctl','show','robotd.service','-p','ActiveState','-p','MainPID','-p','ExecStart'],capture_output=True,text=True,timeout=4)
    if p.returncode:raise BenchError('无法确认机器人服务状态：'+(p.stderr.strip() or p.stdout.strip()))
    v=dict(row.split('=',1) for row in p.stdout.splitlines() if '=' in row)
    active=v.get('ActiveState')
    if active not in ('active','inactive','failed','activating','deactivating','reloading'):
        raise BenchError('机器人服务状态未知，未停止或准备维护组件')
    pid=v.get('MainPID','')
    if not pid.isdigit():raise BenchError('机器人进程状态未知，未停止或准备维护组件')
    running=active not in ('inactive','failed') or int(pid)!=0
    return {'robotd_running':running,'robotd_state':active,'robotd_pid':int(pid),'exec_start':v.get('ExecStart','')}

def lease_status(token=None):
    try:
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as peer:
            peer.settimeout(1)
            peer.connect(SOCKET)
            request={'action':'status'}
            if isinstance(token,str):request['token']=token
            peer.sendall((json.dumps(request)+'\n').encode())
            with peer.makefile('rb') as stream:line=stream.readline(65537)
        if not line.endswith(b'\n') or len(line)>65536:raise BenchError('维护会话回执无效')
        value=json.loads(line)
        if not isinstance(value,dict) or type(value.get('active')) is not bool:
            raise BenchError('无法确认现有维护会话')
        return {key:value.get(key) for key in ('active','owned','mode')}
    except (FileNotFoundError,ConnectionRefusedError):return {'active':False,'owned':False,'mode':'idle'}
    except (OSError,ValueError) as exc:raise BenchError('无法确认现有维护会话：'+str(exc)) from None

def uart_ownership():
    try:
        wanted=os.stat(PORT)
        if not stat.S_ISCHR(wanted.st_mode):return {'serial_state':'missing','serial_reason':'HAT 串口不存在'}
    except FileNotFoundError:return {'serial_state':'missing','serial_reason':'HAT 串口不存在'}
    except OSError:return {'serial_state':'unknown','serial_reason':'无法读取 HAT 串口状态'}
    try:
        p=subprocess.run(['fuser',PORT],capture_output=True,text=True,timeout=2)
        if p.returncode==0 and p.stdout.strip():return {'serial_state':'busy','serial_reason':'串口正被其他程序占用'}
        if p.returncode==1 and not p.stdout.strip() and not p.stderr.strip():
            return {'serial_state':'free','serial_reason':''}
    except (OSError,subprocess.TimeoutExpired):pass
    # Read fd metadata only. No UART open, termios operation or packet is sent.
    uncertain=False
    try:pids=list(Path('/proc').iterdir())
    except OSError:return {'serial_state':'unknown','serial_reason':'无法确认 HAT 串口占用情况'}
    for pid in pids:
        if not pid.name.isdigit():continue
        try:descriptors=list((pid/'fd').iterdir())
        except FileNotFoundError:continue
        except OSError:uncertain=True;continue
        for descriptor in descriptors:
            try:
                value=descriptor.stat()
                if stat.S_ISCHR(value.st_mode) and value.st_rdev==wanted.st_rdev:
                    return {'serial_state':'busy','serial_reason':'串口正被其他程序占用'}
            except FileNotFoundError:continue
            except OSError:uncertain=True
    return {'serial_state':'unknown' if uncertain else 'free','serial_reason':'无法完整确认 HAT 串口占用情况' if uncertain else ''}

def spec(request):
    hashes=request.get('hashes')
    if not isinstance(hashes,dict) or set(hashes)!=set(FILES):raise BenchError('维护组件清单无效')
    for name,row in hashes.items():
        limit=MAX_WORKER if name=='maintenance_worker.py' else MAX_FILE
        if not isinstance(row,dict) or set(row)!=set(('size','sha256')) or type(row['size']) is not int or not 0<row['size']<=limit:
            raise BenchError('维护组件长度无效')
        if not isinstance(row['sha256'],str) or not re.fullmatch('[a-f0-9]{64}',row['sha256']):raise BenchError('维护组件哈希无效')
    if sum(row['size'] for row in hashes.values())>MAX_TOTAL:raise BenchError('维护组件总长度超限')
    ident=hashlib.sha256(json.dumps(hashes,sort_keys=True,separators=(',',':')).encode()).hexdigest()
    if request.get('component_id')!=ident:raise BenchError('维护组件身份不匹配')
    return hashes,ident

def protected_directory(directory,required=False):
    if directory.is_symlink():raise BenchError('维护组件目录不能是符号链接')
    if not directory.exists():
        if required:raise BenchError('机器人安装目录不存在，无法准备独立维护组件')
        return
    value=directory.stat()
    if not stat.S_ISDIR(value.st_mode) or value.st_uid!=os.geteuid() or value.st_mode&0o022:
        raise BenchError('维护组件父目录权限不安全，未执行其中的程序')

def valid_directory(directory,hashes):
    if directory.is_symlink() or not directory.is_dir():return False
    try:
        value=directory.stat()
        if value.st_uid!=os.geteuid() or value.st_mode&0o022:return False
        for name,row in hashes.items():
            file=directory/name
            if file.is_symlink() or not file.is_file() or file.stat().st_size!=row['size']:return False
            if file.stat().st_uid!=os.geteuid() or file.stat().st_mode&0o022:return False
            if hashlib.sha256(file.read_bytes()).hexdigest()!=row['sha256']:return False
    except OSError:return False
    return True

def inspect(request):
    hashes,ident=spec(request)
    protected_directory(INSTALL,required=True)
    protected_directory(COMPONENTS)
    state=system_state()
    lease=lease_status(request.get('token'))
    target=COMPONENTS/ident
    chosen=target if valid_directory(target,hashes) else INSTALL if valid_directory(INSTALL,hashes) else None
    result={**state,**lease,'requires_component_install':chosen is None,
            'component_id':ident,'worker_path':str(chosen/'maintenance_worker.py') if chosen else None}
    if lease['active'] or state['robotd_running']:
        result.update(serial_state='busy',serial_reason='维护会话正在使用串口' if lease['active'] else '机器人总线服务正在运行')
    else:result.update(uart_ownership())
    result['serial_available']=result['serial_state']=='free'
    return result

def management_lock():
    # Only explicit stop/prepare actions create/acquire the shared lock.
    handle=open(LOCK,'a+')
    try:fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
    except BlockingIOError:
        handle.close();raise BenchError('其他服务管理或维护操作正在执行') from None
    return handle

def no_lease():
    if lease_status().get('active'):raise BenchError('已有维护会话，请先退出对应中控的测试')

def stop_service(request):
    with management_lock():
        no_lease()
        state=system_state()
        if not state['robotd_running']:return {**state,'accepted':True,'message':'机器人总线服务已经停止'}
        if request.get('stop_confirmed') is not True:raise BenchError('需要确认停止机器人总线服务')
        if not (INSTALL/'robotd').is_file() or str(INSTALL/'robotd') not in state['exec_start']:
            raise BenchError('当前机器人服务路径不匹配，未停止未知服务')
        # Best-effort relax over the existing IPC only; no UART or 15-joint gate.
        try:
            with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as peer:
                peer.settimeout(2);peer.connect('/run/robotd.sock')
                peer.sendall(b'{"jsonrpc":"2.0","id":1,"method":"robot.relax","params":{}}\n')
                with peer.makefile('rb') as stream:stream.readline(65537)
        except OSError:pass
        result=subprocess.run(['systemctl','stop','robotd.service'],capture_output=True,text=True,timeout=25)
        if result.returncode:raise BenchError('停止机器人服务失败：'+(result.stderr.strip() or result.stdout.strip()))
        actual=system_state()
        if actual['robotd_running']:raise BenchError('机器人服务尚未停止，未开始维护')
        no_lease()
        return {**actual,'accepted':True,'message':'机器人总线服务已停止；未请求恢复运动'}

def prepare(request):
    hashes,ident=spec(request)
    rows=request.get('files')
    if not isinstance(rows,dict) or set(rows)!=set(FILES):raise BenchError('只允许准备固定四个维护模块')
    contents={}
    for name,row in hashes.items():
        encoded=rows[name]
        limit=MAX_WORKER if name=='maintenance_worker.py' else MAX_FILE
        if not isinstance(encoded,str) or len(encoded)>((limit+2)//3)*4:raise BenchError('维护组件编码长度超限')
        try:data=base64.b64decode(encoded,validate=True)
        except (ValueError,TypeError):raise BenchError('维护组件编码无效') from None
        if len(data)!=row['size'] or hashlib.sha256(data).hexdigest()!=row['sha256']:
            raise BenchError('维护组件校验失败：'+name)
        compile(data,name,'exec')
        contents[name]=data
    with management_lock():
        no_lease()
        if system_state()['robotd_running']:raise BenchError('先停止机器人服务，再准备维护组件')
        protected_directory(INSTALL,required=True)
        protected_directory(COMPONENTS)
        COMPONENTS.mkdir(mode=0o755,exist_ok=True)
        target=COMPONENTS/ident
        if target.is_symlink():raise BenchError('维护组件目标不能是符号链接')
        if valid_directory(target,hashes):
            return {'accepted':True,'prepared':False,'component_id':ident,'worker_path':str(target/'maintenance_worker.py')}
        if target.exists():raise BenchError('已有维护组件校验失败，未覆盖异常目录')
        stage=Path(tempfile.mkdtemp(prefix='.prepare-',dir=COMPONENTS))
        try:
            for name,data in contents.items():
                with (stage/name).open('xb') as stream:
                    stream.write(data);stream.flush();os.fsync(stream.fileno())
                os.chmod(stage/name,0o644)
            with (stage/'component-manifest.json').open('x',encoding='utf-8') as stream:
                json.dump({'component_id':ident,'hashes':hashes},stream,sort_keys=True)
                stream.write('\n');stream.flush();os.fsync(stream.fileno())
            os.chmod(stage/'component-manifest.json',0o644)
            if not valid_directory(stage,hashes):raise BenchError('暂存维护组件读回校验失败')
            os.chmod(stage,0o755)
            directory=os.open(stage,os.O_RDONLY|os.O_DIRECTORY)
            try:os.fsync(directory)
            finally:os.close(directory)
            os.rename(stage,target)
            parent=os.open(COMPONENTS,os.O_RDONLY|os.O_DIRECTORY)
            try:os.fsync(parent)
            finally:os.close(parent)
        finally:
            if stage.exists():shutil.rmtree(stage)
        return {'accepted':True,'prepared':True,'component_id':ident,'worker_path':str(target/'maintenance_worker.py')}

def execute(request):
    if not isinstance(request,dict):raise BenchError('维护管理请求必须是对象')
    action=request.get('action')
    if action=='inspect':return inspect(request)
    if action=='stop':return stop_service(request)
    if action=='prepare':return prepare(request)
    raise BenchError('不支持的维护管理操作')

def main():
    raw=sys.stdin.buffer.readline(MAX_REQUEST+1)
    if len(raw)>MAX_REQUEST or not raw.endswith(b'\n'):raise BenchError('维护管理请求长度无效')
    result=execute(json.loads(raw))
    print(json.dumps(result,ensure_ascii=False,allow_nan=False),flush=True)

if __name__=='__main__':
    try:main()
    except Exception as exc:
        print(json.dumps({'error':str(exc)},ensure_ascii=False),flush=True)

"""####

    public static let gamepadRepairSHA256 = "1624a5870086d2c859e75402b19921c3056f3418cea288fe76ca30488290792d"
    public static let wifiManagerSHA256 = "af774413eb8f9855f7667b507dd92deb4f4424628e94dcc9c386e9d8c97e6537"
    public static let hotspotControlSHA256 = "3677eeecf0606c31eae8e5b7d81741dfdb41a034b8b480c5c43c82a3b4771bae"
    public static let modeSwitchObserverSHA256 = "0182985aa6aa46b5a09e1e23cc5d1d2e11821053a5acf508d0cd0f248302881b"
    public static let startupDiagnosticSHA256 = "c4649b495aec8411d5c2a51cd874aba74e56010a551f824327a97d14f1bae2ec"
    public static let choraleSetupSHA256 = "86030ddd4b8a6eb0f7f57600cdc7d5b5b14cbd0e4ac75adba769413cc47b71cc"
    public static let manageWrapperSHA256 = "091480ede2fc4b6b4c893aff981be9a7b3107a73cfcc4ab5f9ed1f7e6a0afcf0"
    public static let streamWrapperSHA256 = "192f2799e583825bd76cf2d8555c4de9da1900203fc0e571ae716b46d8389b34"
    public static let positionCallSHA256 = "b67db81ff093c5713bd04076daa071245fa69a07787c19dae37073d6a8ca7023"
    public static let benchRemoteSHA256 = "bb92e420fd53b3d302eab887130b8141285edc5c71a9137a9b8a8ec06efb9d4f"

    /// `manage_stdin.MAGIC`
    public static let manageMagic = "\u{0}MICRODUCK-MANAGE-STDIN-V1\u{0}"

    /// 上游 `enable_hotspot`：`gzip.compress(original, mtime=0)` 再 base64 的 R5 热点脚本。
    public static let hotspotScriptSHA256 = "71fef0e3c179e6a39f04029dbbe937515a8c446918763e1d6fc33910bf0bc0c7"
    public static let hotspotScriptBytes = 122888
    public static let hotspotScriptGzipBase64: String = ####"""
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
"""####
}

/// V315 随包身份（`release_identity.py` + `BUILD_MANIFEST.json`）。不含 30 MiB 固件包本身。
public enum UpstreamRelease {
    public static let consoleVersion = "1.0.315"
    public static let serviceBuild = "1fa843-feetech-ft6-control.127"
    public static let officialVersion = "0.15.1"
    public static let officialBaseline = "1fa84386f07884e27866411bc1ba166977bced95"
    public static let archiveName = "Microduck-Robotd-FT6-R17.tar.gz"
    public static let servicePackageSHA256 = "42cd56d5bfcabcceb581729437bb16289e8b3efdd9f16552b14a3adc2f7455fb"
    public static let maintenancePackageSHA256 = "4ebf425e5343bddf4db478553bcef2439aca2e34702f139a13d2bc92e9367698"
    public static let maintenanceComponentID = "da3e93589ff81402e617fbd49936f7a0ede6c06cb5d481370eee182fb7b71c2c"
    public static let maintenanceArchiveName = "Microduck-Maintenance-V315.tar.gz"
    /// `telemetry.IDS`：官方 15 个关节 ID。
    public static let jointIDs: [Int] = [20, 21, 22, 23, 24, 30, 31, 32, 33, 34, 10, 11, 12, 13, 14]
    /// 随包模型槽位名（仅作展示；校验固件包时对照内层 tar.gz 的 SHA-256）。
    public static let modelSlots = "walk, sitstand, ground_pick, roulade, kick_right, kick_left, play_dead"
}

/// V315 `maintenance_components.component_bundle()` 的四个固定文件（已按清单校验）。
public enum MaintenanceBundle {
    public struct File: Sendable {
        public let name: String
        public let size: Int
        public let sha256: String
        public let base64: String
    }
    public static let componentID = UpstreamRelease.maintenanceComponentID
    public static let files: [File] = [
        .init(name: "maintenance_worker.py", size: 95403, sha256: "af4cac9c493ee53e3deddf68398a47bae50fcbd1771dac10112b20f56c9d16dc", base64: ####"""
IyEvdXNyL2Jpbi9lbnYgcHl0aG9uMwoiIiJGaW5pdGUgYmVuY2ggbWFpbnRlbmFuY2Ugb24gWkVSTydzIEhBVDsgbm8gcG9saWN5IG9yIHBvc2l0aW9uIGNvbW1hbmRzLgoKVGhlIHNvY2tldCBvd25lciBob2xkcyB0aGUgc2FtZSBtYW5hZ2VtZW50IGxvY2sgYXMgc2VydmljZS5zaCBhbmQgVElPQ0VYQ0wgb24KdHR5UzIuIE5vcm1hbCByb2JvdGQgbXVzdCBiZSBzdG9wcGVkICpiZWZvcmUqIG9wZW5pbmcgdGhpcyBzZXNzaW9uLiBBIGZvcmdvdHRlbgpzZXNzaW9uIGV4cGlyZXMgd2l0aG91dCByZXN0YXJ0aW5nIHJvYm90ZC4gSlNPTiBlbnRlcnMgb24gc3RkaW47IHRva2VucyBuZXZlcgphcHBlYXIgaW4gYXJndiBvciBpbiB0aGUgcHVibGljIGJyb3dzZXIgcmVzcG9uc2UuCgpQYWNrZXQvY2hlY2tzdW0gYW5kIEZUNiBkaWFnbm9zdGljIGxheW91dCBmb2xsb3cgZHVjay1jb250cm9sL3NyYy9mZWV0ZWNoLnJzOwpneXJvL3F1YXRlcm5pb24gdW5pdHMgZm9sbG93IGR1Y2stY29udHJvbC9zcmMvaW11LnJzIGluIHRoZSBmcm96ZW4gVjI2MCBzb3VyY2UuCklEKDUpL3NlY29uZGFyeSBJRCg3KS9sb2NrKDU1KSBmb2xsb3cgdGhlIG1hdGNoZWQgSExTIHByb2ZpbGUgYW5kIG9mZmljaWFsIFNESzoKaHR0cHM6Ly93d3cuZmVldGVjaHJjLmNvbS9EYXRhL2ZlZXRlY2hyYy91cGxvYWQvZmlsZS8yMDI0MDcwMi/oiLXmnLrljY/orq7miYvlhowt56OB57yW56CB54mI5pysLnBkZgpodHRwczovL2dpdGh1Yi5jb20vZnRzZXJ2by9GVFNlcnZvX0FyZHVpbm8vYmxvYi9tYWluL3NyYy9ITFNDTC5oCmh0dHBzOi8vZnRzZXJ2by5naXRodWIuaW8vZnRzZXJ2by13aWtpL2VuL3JlZmVyZW5jZS9wYXJhbWV0ZXIvbWVtb3J5LWhscy8KVGhpcyBpcyBhbiBleHBsaWNpdCBIRDE5MTAgYmVuY2ggb3BlcmF0aW9uLCBuZXZlciBhIGdlbmVyaWMgcmVnaXN0ZXIgZWRpdG9yLgpSZWFkYmFjayBpcyBub3QgYSBzdWJzdGl0dXRlIGZvciB0aGUgdXNlcidzIHN1YnNlcXVlbnQgcG93ZXItY3ljbGUgdmVyaWZpY2F0aW9uLgoiIiIKaW1wb3J0IGNvbGxlY3Rpb25zCmltcG9ydCBhc3QKaW1wb3J0IGNvcHkKaW1wb3J0IGRhdGV0aW1lCmltcG9ydCBzdGF0CmltcG9ydCB0ZW1wZmlsZQppbXBvcnQgdG9tbGxpYgppbXBvcnQgZmNudGwKaW1wb3J0IGpzb24KaW1wb3J0IG1hdGgKaW1wb3J0IG9zCmZyb20gcGF0aGxpYiBpbXBvcnQgUGF0aAppbXBvcnQgc2VsZWN0CmltcG9ydCBzZWNyZXRzCmltcG9ydCBzaWduYWwKaW1wb3J0IHNvY2tldAppbXBvcnQgc3RydWN0CmltcG9ydCBzdWJwcm9jZXNzCmltcG9ydCBzeXMKaW1wb3J0IHRlcm1pb3MKaW1wb3J0IHRocmVhZGluZwppbXBvcnQgdGltZQoKUE9SVCA9ICIvZGV2L3R0eVMyIgpTT0NLRVRfUEFUSCA9ICIvcnVuL21pY3JvZHVjay1tYWludGVuYW5jZS5zb2NrIgpMT0NLX1BBVEggPSAiL3J1bi9taWNyb2R1Y2stc2VydmljZS1tYW5hZ2VtZW50LmxvY2siCkxFQVNFX1NFQ09ORFMgPSAyMC4wCk1BWF9TRVNTSU9OX1NFQ09ORFMgPSAxODAwLjAKU0VSVk9fSURTID0gdHVwbGUocmFuZ2UoMTAsIDE1KSkgKyB0dXBsZShyYW5nZSgyMCwgMjUpKSArIHR1cGxlKHJhbmdlKDMwLCAzNSkpCklNVV9JRCA9IDIwMApJTVVfSURFTlRJVFkgPSBieXRlcygoNiwgMCwgMCwgMCwgMHhGMikpCklEX0FERFJFU1MsIFNFQ09OREFSWV9JRF9BRERSRVNTLCBMT0NLX0FERFJFU1MsIFRPUlFVRV9BRERSRVNTID0gNSwgNywgNTUsIDQwCklNVV9ESUFHTk9TVElDX0FERFJFU1MsIElNVV9ESUFHTk9TVElDX0xFTkdUSCA9IDEyNCwgMjAKSU1VX1BPTExfU0VDT05EUyA9IC4wMgpJTVVfU1RSRUFNX1NFQ09ORFMgPSAuMDQKSU1VX1NUQUxFX1NFQ09ORFMgPSAuMTUKSU1VX1NUUkVBTV9MSUZFVElNRSA9IDExMC4wClJFUVVFU1RfUkVDRUlWRV9TRUNPTkRTID0gMi4wClJFUExZX0ZMVVNIX1NFQ09ORFMgPSAyLjAKTUFYX1JFUExZX0JZVEVTID0gNjU1MzYKU0NBTl9TVEFSVF9JRCwgU0NBTl9FTkRfSUQgPSAxLCAyNTAKQ0VOVEVSX0RJUkVDVE9SWSA9IFBhdGgoIi9ldGMvcm9ib3QvZmVldGVjaC1mdDUiKQpDRU5URVJfU0VSSUFMSVpFUiA9IFBhdGgoIi9vcHQvcm9ib3QvZmVldGVjaC1mdDUtcjUvY29uZmlndXJlLnB5IikKCgpkZWYgYmxhbmtfc2NhbihnZW5lcmF0aW9uPTApOgogICAgcmV0dXJuIHsic3RhdGUiOiJpZGxlIiwgInJ1bm5pbmciOkZhbHNlLCAiY29tcGxldGVkIjpGYWxzZSwgImNhbmNlbGxlZCI6RmFsc2UsCiAgICAgICAgICAgICJjdXJyZW50X2lkIjpOb25lLCAibGFzdF9jb21wbGV0ZWRfaWQiOk5vbmUsICJzY2FubmVkIjowLCAidG90YWwiOjI1MCwKICAgICAgICAgICAgImZvdW5kIjowLCAic2Vydm9fY291bnQiOjAsICJpbXVfY291bnQiOjAsICJzdGFydF9pZCI6MSwgImVuZF9pZCI6MjUwLAogICAgICAgICAgICAiZ2VuZXJhdGlvbiI6Z2VuZXJhdGlvbiwgImVycm9yIjoiIiwgInJlcXVpcmVzX3Jlc2NhbiI6VHJ1ZSwKICAgICAgICAgICAgImludmFsaWRhdGlvbl9yZWFzb24iOiLlsJrmnKrlrozmiJDmnKzmrKHmiavmj48iLCAiY29uZmxpY3RfaWRzIjpbXSwgInVuaXF1ZW5lc3NfcHJvdmVuIjpGYWxzZX0KCgoKY2xhc3MgTWFpbnRlbmFuY2VFcnJvcihSdW50aW1lRXJyb3IpOgogICAgZGVmIF9faW5pdF9fKHNlbGYsIG1lc3NhZ2UsIGNvZGU9NDA5LCAqKmRldGFpbCk6CiAgICAgICAgc3VwZXIoKS5fX2luaXRfXyhtZXNzYWdlKQogICAgICAgIHNlbGYuY29kZSwgc2VsZi5kZXRhaWwgPSBjb2RlLCBkZXRhaWwKCgpjbGFzcyBCdXNUaW1lb3V0KE1haW50ZW5hbmNlRXJyb3IpOgogICAgcGFzcwoKCmRlZiByb2JvdGRfc3RhdGUoKToKICAgIHJlc3VsdCA9IHN1YnByb2Nlc3MucnVuKFsic3lzdGVtY3RsIiwgInNob3ciLCAicm9ib3RkLnNlcnZpY2UiLCAiLXAiLCAiQWN0aXZlU3RhdGUiLCAiLXAiLCAiTWFpblBJRCJdLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgY2FwdHVyZV9vdXRwdXQ9VHJ1ZSwgdGV4dD1UcnVlLCB0aW1lb3V0PTMpCiAgICBpZiByZXN1bHQucmV0dXJuY29kZToKICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLml6Dms5Xnoa7orqTmnLrlmajkurrmnI3liqHlt7LlgZzmraLvvIzor7flhYjmo4Dmn6UgWkVSTyDmnI3liqHnirbmgIEiLCA1MDMpCiAgICB2YWx1ZXMgPSBkaWN0KGxpbmUuc3BsaXQoIj0iLCAxKSBmb3IgbGluZSBpbiByZXN1bHQuc3Rkb3V0LnNwbGl0bGluZXMoKSBpZiAiPSIgaW4gbGluZSkKICAgIHN0YXRlID0gdmFsdWVzLmdldCgiQWN0aXZlU3RhdGUiKQogICAgaWYgc3RhdGUgbm90IGluICgiYWN0aXZlIiwgImluYWN0aXZlIiwgImZhaWxlZCIsICJhY3RpdmF0aW5nIiwgImRlYWN0aXZhdGluZyIsICJyZWxvYWRpbmciKToKICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLmnLrlmajkurrmnI3liqHnirbmgIHmnKrnn6XvvIznu7TmiqTmk43kvZzmnKrlvIDlp4siLCA1MDMpCiAgICBydW5uaW5nID0gc3RhdGUgbm90IGluICgiaW5hY3RpdmUiLCAiZmFpbGVkIikgb3IgdmFsdWVzLmdldCgiTWFpblBJRCIsICIwIikgIT0gIjAiCiAgICByZXR1cm4geyJyb2JvdGRfcnVubmluZyI6IHJ1bm5pbmcsICJyb2JvdGRfc3RhdGUiOiBzdGF0ZX0KCgpjbGFzcyBTZXJ2aWNlUHJvYmU6CiAgICAiIiJPbmUgYm91bmRlZCByZWFkLW9ubHkgb2JzZXJ2ZXI7IG5ldmVyIG93bnMgb3IgdG91Y2hlcyB0aGUgbW90b3IgYnVzLiIiIgogICAgZGVmIF9faW5pdF9fKHNlbGYsIGNoZWNrKToKICAgICAgICBzZWxmLmNoZWNrPWNoZWNrO3NlbGYubG9jaz10aHJlYWRpbmcuTG9jaygpO3NlbGYuY2hlY2tfbG9jaz10aHJlYWRpbmcuTG9jaygpO3NlbGYuc3RvcD10aHJlYWRpbmcuRXZlbnQoKQogICAgICAgIHNlbGYudmFsdWU9c2VsZi5fcmVhZCgpO3NlbGYuYXQ9dGltZS5tb25vdG9uaWMoKSAgIyBJbml0aWFsIGF1dGhvcml0eSBzdGF5cyBzeW5jaHJvbm91cy4KICAgICAgICBzZWxmLnRocmVhZD10aHJlYWRpbmcuVGhyZWFkKHRhcmdldD1zZWxmLl9ydW4sbmFtZT0nYmVuY2gtc2VydmljZS1zdGF0ZScsZGFlbW9uPVRydWUpCiAgICAgICAgc2VsZi50aHJlYWQuc3RhcnQoKQogICAgZGVmIF9yZWFkKHNlbGYpOgogICAgICAgIHRyeToKICAgICAgICAgICAgdmFsdWU9c2VsZi5jaGVjaygpLmdldCgncm9ib3RkX3J1bm5pbmcnKQogICAgICAgICAgICByZXR1cm4gdmFsdWUgaWYgdHlwZSh2YWx1ZSkgaXMgYm9vbCBlbHNlIE5vbmUKICAgICAgICBleGNlcHQgRXhjZXB0aW9uOnJldHVybiBOb25lCiAgICBkZWYgZnJlc2goc2VsZik6CiAgICAgICAgd2l0aCBzZWxmLmNoZWNrX2xvY2s6CiAgICAgICAgICAgIHdpdGggc2VsZi5sb2NrOgogICAgICAgICAgICAgICAgaWYgc2VsZi52YWx1ZSBpcyBub3QgRmFsc2U6cmV0dXJuIHNlbGYudmFsdWUKICAgICAgICAgICAgdmFsdWU9c2VsZi5fcmVhZCgpCiAgICAgICAgICAgIHdpdGggc2VsZi5sb2NrOnNlbGYudmFsdWU9dmFsdWU7c2VsZi5hdD10aW1lLm1vbm90b25pYygpCiAgICAgICAgICAgIHJldHVybiB2YWx1ZQogICAgZGVmIF9ydW4oc2VsZik6CiAgICAgICAgd2hpbGUgc2VsZi52YWx1ZSBpcyBGYWxzZSBhbmQgbm90IHNlbGYuc3RvcC53YWl0KC41KToKICAgICAgICAgICAgc2VsZi5mcmVzaCgpCiAgICBkZWYgc3RhdGUoc2VsZik6CiAgICAgICAgd2l0aCBzZWxmLmxvY2s6cmV0dXJuIHNlbGYudmFsdWUgaWYgdGltZS5tb25vdG9uaWMoKS1zZWxmLmF0PD0uNzUgZWxzZSBOb25lCiAgICBkZWYgY2xvc2Uoc2VsZik6CiAgICAgICAgc2VsZi5zdG9wLnNldCgpCiAgICAgICAgaWYgdGhyZWFkaW5nLmN1cnJlbnRfdGhyZWFkKCkgaXMgbm90IHNlbGYudGhyZWFkOnNlbGYudGhyZWFkLmpvaW4oMy4yKQoKCmRlZiBzZXJpYWxfYXZhaWxhYmxlKHBhdGg9UE9SVCk6CiAgICAiIiJJbnNwZWN0IG93bmVyc2hpcCB3aXRob3V0IG9wZW5pbmcgb3IgY29uZmlndXJpbmcgdGhlIFVBUlQuIFVua25vd24gaXMgYnVzeS4iIiIKICAgIGlmIG5vdCBQYXRoKHBhdGgpLmV4aXN0cygpOgogICAgICAgIHJldHVybiBGYWxzZQogICAgdHJ5OgogICAgICAgIHJlc3VsdCA9IHN1YnByb2Nlc3MucnVuKFsiZnVzZXIiLCBwYXRoXSwgY2FwdHVyZV9vdXRwdXQ9VHJ1ZSwgdGV4dD1UcnVlLCB0aW1lb3V0PTIpCiAgICBleGNlcHQgKE9TRXJyb3IsIHN1YnByb2Nlc3MuVGltZW91dEV4cGlyZWQpOgogICAgICAgIHJldHVybiBGYWxzZQogICAgcmV0dXJuIHJlc3VsdC5yZXR1cm5jb2RlID09IDEgYW5kIG5vdCByZXN1bHQuc3Rkb3V0LnN0cmlwKCkgYW5kIG5vdCByZXN1bHQuc3RkZXJyLnN0cmlwKCkKCgpkZWYgcGFja2V0KGlkZW50LCBpbnN0cnVjdGlvbiwgcGFyYW1zPWIiIik6CiAgICBpZiAodHlwZShpZGVudCkgaXMgbm90IGludCBvciBub3QgKDA8PWlkZW50PDI1NCBvciBpZGVudD09MjU0IGFuZCBpbnN0cnVjdGlvbj09MHg4MiBhbmQgbGVuKHBhcmFtcyk+MiBhbmQgcGFyYW1zWzoyXT09YidceDM4XHgwMicpCiAgICAgICAgICAgIG9yIGxlbihwYXJhbXMpPjI1Myk6CiAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi57u05oqk5oyH5Luk5Y+q5YWB6K645Y2V5pKt5pyJ5pWI6K6+5aSHIElEIiwgNDAwKQogICAgYm9keSA9IGJ5dGVzKChpZGVudCwgbGVuKHBhcmFtcykgKyAyLCBpbnN0cnVjdGlvbikpICsgYnl0ZXMocGFyYW1zKQogICAgcmV0dXJuIGIiXHhmZlx4ZmYiICsgYm9keSArIGJ5dGVzKCh+c3VtKGJvZHkpICYgMjU1LCkpCgoKY2xhc3MgU2VyaWFsQnVzOgogICAgIiIiU3RhbmRhcmQtbGlicmFyeSAxTWJwcyBVQVJUOyB3cml0ZXMgYXJlIHNpbmdsZS1zaG90IGFuZCBib3VuZGVkLiIiIgogICAgZGVmIF9faW5pdF9fKHNlbGYsIHBhdGg9UE9SVCwgY2xvY2s9dGltZS5tb25vdG9uaWMpOgogICAgICAgIHNlbGYuY2xvY2ssIHNlbGYuZmQgPSBjbG9jaywgTm9uZQogICAgICAgIHNlbGYuYmFkX2NoZWNrc3VtcyA9IDAKICAgICAgICBzZWxmLmxhc3RfcHJvYmUgPSBOb25lCiAgICAgICAgZmQgPSBvcy5vcGVuKHBhdGgsIG9zLk9fUkRXUiB8IG9zLk9fTk9DVFRZIHwgb3MuT19OT05CTE9DSykKICAgICAgICB0cnk6CiAgICAgICAgICAgIGZjbnRsLmZsb2NrKGZkLCBmY250bC5MT0NLX0VYIHwgZmNudGwuTE9DS19OQikKICAgICAgICAgICAgZmNudGwuaW9jdGwoZmQsIHRlcm1pb3MuVElPQ0VYQ0wpCiAgICAgICAgICAgIGF0dHIgPSB0ZXJtaW9zLnRjZ2V0YXR0cihmZCkKICAgICAgICAgICAgYXR0clswXSA9IGF0dHJbMV0gPSBhdHRyWzNdID0gMAogICAgICAgICAgICBhdHRyWzJdID0gdGVybWlvcy5DTE9DQUwgfCB0ZXJtaW9zLkNSRUFEIHwgdGVybWlvcy5DUzgKICAgICAgICAgICAgYXR0cls0XSA9IGF0dHJbNV0gPSB0ZXJtaW9zLkIxMDAwMDAwCiAgICAgICAgICAgIGF0dHJbNl1bdGVybWlvcy5WTUlOXSA9IGF0dHJbNl1bdGVybWlvcy5WVElNRV0gPSAwCiAgICAgICAgICAgIHRlcm1pb3MudGNzZXRhdHRyKGZkLCB0ZXJtaW9zLlRDU0FOT1csIGF0dHIpCiAgICAgICAgICAgIHRlcm1pb3MudGNmbHVzaChmZCwgdGVybWlvcy5UQ0lPRkxVU0gpCiAgICAgICAgICAgIHNlbGYuZmQgPSBmZAogICAgICAgIGV4Y2VwdCBFeGNlcHRpb246CiAgICAgICAgICAgIHRyeTogZmNudGwuaW9jdGwoZmQsIHRlcm1pb3MuVElPQ05YQ0wpCiAgICAgICAgICAgIGV4Y2VwdCBPU0Vycm9yOiBwYXNzCiAgICAgICAgICAgIG9zLmNsb3NlKGZkKQogICAgICAgICAgICByYWlzZQoKICAgIGRlZiBjbG9zZShzZWxmKToKICAgICAgICBmZCwgc2VsZi5mZCA9IHNlbGYuZmQsIE5vbmUKICAgICAgICBpZiBmZCBpcyBub3QgTm9uZToKICAgICAgICAgICAgdHJ5OiBmY250bC5pb2N0bChmZCwgdGVybWlvcy5USU9DTlhDTCkKICAgICAgICAgICAgZXhjZXB0IE9TRXJyb3I6IHBhc3MKICAgICAgICAgICAgb3MuY2xvc2UoZmQpCgogICAgZGVmIGV4Y2hhbmdlKHNlbGYsIGlkZW50LCBpbnN0cnVjdGlvbiwgcGFyYW1zPWIiIiwgbGVuZ3RoPTAsIHRpbWVvdXQ9LjAzNSwgYWNjZXB0ZWRfaWRzPU5vbmUsIGNvbGxlY3Q9RmFsc2UpOgogICAgICAgIGFjY2VwdGVkID0gc2V0KGFjY2VwdGVkX2lkcyBvciAoaWRlbnQsKSkKICAgICAgICBiYXRjaD1pbnN0cnVjdGlvbj09MHg4MjtyZXBsaWVzPXt9CiAgICAgICAgaWYgYmF0Y2g6c2VsZi5sYXN0X3N5bmNfcG9zaXRpb25zPXJlcGxpZXMKICAgICAgICBvdXRwdXQsIHNlbnQgPSBwYWNrZXQoaWRlbnQsIGluc3RydWN0aW9uLCBwYXJhbXMpLCAwCiAgICAgICAgZGVhZGxpbmUgPSBzZWxmLmNsb2NrKCkgKyB0aW1lb3V0CiAgICAgICAgZmlyc3QgPSBOb25lCiAgICAgICAgaWYgY29sbGVjdDoKICAgICAgICAgICAgc2VsZi5sYXN0X3Byb2JlID0geyJpZCI6aWRlbnQsInZhbGlkX3JlcGxpZXMiOjAsImluY29uc2lzdGVudCI6RmFsc2UsInVuZXhwZWN0ZWQiOjB9CiAgICAgICAgdGVybWlvcy50Y2ZsdXNoKHNlbGYuZmQsIHRlcm1pb3MuVENJRkxVU0gpCiAgICAgICAgd2hpbGUgc2VudCA8IGxlbihvdXRwdXQpOgogICAgICAgICAgICByZW1haW5pbmcgPSBkZWFkbGluZSAtIHNlbGYuY2xvY2soKQogICAgICAgICAgICBpZiByZW1haW5pbmcgPD0gMDoKICAgICAgICAgICAgICAgIHJhaXNlIEJ1c1RpbWVvdXQoIuS4suWPo+WPkemAgei2heaXtu+8m+aMh+S7pOacqumHjeWPkSIsIDUwMykKICAgICAgICAgICAgaWYgc2VsZWN0LnNlbGVjdChbXSwgW3NlbGYuZmRdLCBbXSwgcmVtYWluaW5nKVsxXToKICAgICAgICAgICAgICAgIHRyeTogc2VudCArPSBvcy53cml0ZShzZWxmLmZkLCBvdXRwdXRbc2VudDpdKQogICAgICAgICAgICAgICAgZXhjZXB0IEJsb2NraW5nSU9FcnJvcjogcGFzcwogICAgICAgIGJ1ZmZlciA9IGJ5dGVhcnJheSgpCiAgICAgICAgd2hpbGUgc2VsZi5jbG9jaygpIDwgZGVhZGxpbmU6CiAgICAgICAgICAgIGlmIHNlbGVjdC5zZWxlY3QoW3NlbGYuZmRdLCBbXSwgW10sIG1heCgwLCBkZWFkbGluZS1zZWxmLmNsb2NrKCkpKVswXToKICAgICAgICAgICAgICAgIHRyeTogYnVmZmVyLmV4dGVuZChvcy5yZWFkKHNlbGYuZmQsIDUxMikpCiAgICAgICAgICAgICAgICBleGNlcHQgQmxvY2tpbmdJT0Vycm9yOiBjb250aW51ZQogICAgICAgICAgICAgICAgd2hpbGUgbGVuKGJ1ZmZlcikgPj0gNDoKICAgICAgICAgICAgICAgICAgICBpZiBidWZmZXJbOjJdICE9IGIiXHhmZlx4ZmYiIG9yIGJ1ZmZlclsyXSA+PSAyNTQgb3Igbm90IDIgPD0gYnVmZmVyWzNdIDw9IDI1MzoKICAgICAgICAgICAgICAgICAgICAgICAgaWYgYmF0Y2g6cmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5ZCM5q2l6K+75bin5aS05peg5pWIJyw1MDMpCiAgICAgICAgICAgICAgICAgICAgICAgIGRlbCBidWZmZXJbMF0KICAgICAgICAgICAgICAgICAgICAgICAgY29udGludWUKICAgICAgICAgICAgICAgICAgICB3aWR0aCA9IGJ1ZmZlclszXSArIDQKICAgICAgICAgICAgICAgICAgICBpZiBsZW4oYnVmZmVyKSA8IHdpZHRoOiBicmVhawogICAgICAgICAgICAgICAgICAgIHJvdyA9IGJ5dGVzKGJ1ZmZlcls6d2lkdGhdKQogICAgICAgICAgICAgICAgICAgIGlmIHN1bShyb3dbMjpdKSAmIDI1NSAhPSAyNTU6CiAgICAgICAgICAgICAgICAgICAgICAgIHNlbGYuYmFkX2NoZWNrc3VtcyArPSAxCiAgICAgICAgICAgICAgICAgICAgICAgIGlmIGJhdGNoOnJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+WQjOatpeivu+agoemqjOWksei0pScsNTAzKQogICAgICAgICAgICAgICAgICAgICAgICBkZWwgYnVmZmVyWzBdCiAgICAgICAgICAgICAgICAgICAgICAgIGNvbnRpbnVlCiAgICAgICAgICAgICAgICAgICAgZGVsIGJ1ZmZlcls6d2lkdGhdCiAgICAgICAgICAgICAgICAgICAgaWYgcm93WzJdIG5vdCBpbiBhY2NlcHRlZCBvciBsZW4ocm93WzU6LTFdKSAhPSBsZW5ndGg6CiAgICAgICAgICAgICAgICAgICAgICAgIGlmIGJhdGNoOnJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+WQjOatpeivu+WcsOWdgOaIlumVv+W6puW8guW4uCcsNTAzKQogICAgICAgICAgICAgICAgICAgICAgICBpZiBjb2xsZWN0OnNlbGYubGFzdF9wcm9iZVsidW5leHBlY3RlZCJdICs9IDEKICAgICAgICAgICAgICAgICAgICAgICAgY29udGludWUKICAgICAgICAgICAgICAgICAgICBpZiBub3QgY29sbGVjdDoKICAgICAgICAgICAgICAgICAgICAgICAgaWYgcm93WzRdOnJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZiJJRCB7cm93WzJdfSDov5Tlm57orr7lpIfnirbmgIEgMHh7cm93WzRdOjAyWH3vvJvmnKrnu6fnu63lhpnlhaUiLDQwOSwqKih7J2ZhaWxlZF9pZHMnOltyb3dbMl1dfSBpZiBiYXRjaCBlbHNlIHt9KSkKICAgICAgICAgICAgICAgICAgICAgICAgaWYgYmF0Y2g6CiAgICAgICAgICAgICAgICAgICAgICAgICAgICBpZiByb3dbMl0gaW4gcmVwbGllczoKICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICByZXBsaWVzLnBvcChyb3dbMl0pO3JhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+WQjOatpeivu+mHjeWkjeWbnuW6lCcsNTAzKQogICAgICAgICAgICAgICAgICAgICAgICAgICAgcmVwbGllc1tyb3dbMl1dPXJvd1s1Oi0xXTtjb250aW51ZQogICAgICAgICAgICAgICAgICAgICAgICByZXR1cm4gcm93WzU6LTFdCiAgICAgICAgICAgICAgICAgICAgc2lnbmF0dXJlPShyb3dbNF0scm93WzU6LTFdKQogICAgICAgICAgICAgICAgICAgIHNlbGYubGFzdF9wcm9iZVsidmFsaWRfcmVwbGllcyJdICs9IDEKICAgICAgICAgICAgICAgICAgICBpZiBmaXJzdCBpcyBOb25lOgogICAgICAgICAgICAgICAgICAgICAgICBmaXJzdD1zaWduYXR1cmUKICAgICAgICAgICAgICAgICAgICAgICAgZGVhZGxpbmU9bWluKGRlYWRsaW5lLHNlbGYuY2xvY2soKSsuMDAyKQogICAgICAgICAgICAgICAgICAgIGVsaWYgc2lnbmF0dXJlIT1maXJzdDpzZWxmLmxhc3RfcHJvYmVbImluY29uc2lzdGVudCJdPVRydWUKICAgICAgICAgICAgICAgIGlmIGJhdGNoIGFuZCBsZW4ocmVwbGllcyk9PWxlbihhY2NlcHRlZCk6CiAgICAgICAgICAgICAgICAgICAgaWYgYnVmZmVyIG9yIHNlbGYuY2xvY2soKT49ZGVhZGxpbmU6cmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5ZCM5q2l6K+75LiN5a6M5pW05oiW6LaF5pe2Jyw1MDMpCiAgICAgICAgICAgICAgICAgICAgcmV0dXJuIHJlcGxpZXMKICAgICAgICBpZiBiYXRjaDpyYWlzZSBCdXNUaW1lb3V0KCflkIzmraXor7vnvLrlsJHlm57lupQnLDUwMyxmYWlsZWRfaWRzPXNvcnRlZChhY2NlcHRlZC1yZXBsaWVzLmtleXMoKSkpCiAgICAgICAgaWYgY29sbGVjdCBhbmQgZmlyc3QgaXMgbm90IE5vbmU6CiAgICAgICAgICAgIGlmIGJ1ZmZlcjpzZWxmLmxhc3RfcHJvYmVbInVuZXhwZWN0ZWQiXSArPSAxCiAgICAgICAgICAgIGlmIGZpcnN0WzBdOnJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZiJJRCB7aWRlbnR9IOi/lOWbnuiuvuWkh+eKtuaAgSAweHtmaXJzdFswXTowMlh977yb5pyq57un57ut5YaZ5YWlIiw0MDkpCiAgICAgICAgICAgIHJldHVybiBmaXJzdFsxXQogICAgICAgIHJhaXNlIEJ1c1RpbWVvdXQoZiLmnKrmlLbliLAgSUQge2lkZW50fSDnmoTmnInmlYjlm57lpI0iLCA1MDMpCgogICAgZGVmIHBpbmcoc2VsZiwgaWRlbnQsIHRpbWVvdXQ9LjAwOCk6CiAgICAgICAgc2VsZi5leGNoYW5nZShpZGVudCwgMSwgdGltZW91dD10aW1lb3V0KQoKICAgIGRlZiByZWFkKHNlbGYsIGlkZW50LCBhZGRyZXNzLCB3aWR0aCk6CiAgICAgICAgcmV0dXJuIHNlbGYuZXhjaGFuZ2UoaWRlbnQsIDIsIGJ5dGVzKChhZGRyZXNzLCB3aWR0aCkpLCB3aWR0aCkKCiAgICBkZWYgc3luY19yZWFkKHNlbGYsIGlkcyk6CiAgICAgICAgaWYgKG5vdCBpZHMgb3IgbGVuKGlkcyk+MjUxIG9yIGxlbihzZXQoaWRzKSkhPWxlbihpZHMpCiAgICAgICAgICAgICAgICBvciBhbnkodHlwZShpKSBpcyBub3QgaW50IG9yIG5vdCAwPD1pPDI1NCBvciBpPT1JTVVfSUQgZm9yIGkgaW4gaWRzKSk6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+WQjOatpeivu+iIteacuuWcsOWdgOaXoOaViCcsNDAwKQogICAgICAgIHRyeTpyZXR1cm4gc2VsZi5leGNoYW5nZSgyNTQsMHg4MixiJ1x4MzhceDAyJytieXRlcyhpZHMpLDIsLjAyLGlkcykKICAgICAgICBleGNlcHQgTWFpbnRlbmFuY2VFcnJvciBhcyBwcm9ibGVtOgogICAgICAgICAgICBwcm9ibGVtLmRldGFpbFsncG9zaXRpb25zJ109e2k6c3RydWN0LnVucGFjaygnPEgnLHYpWzBdIGZvciBpLHYgaW4gc2VsZi5sYXN0X3N5bmNfcG9zaXRpb25zLml0ZW1zKCl9CiAgICAgICAgICAgIHJhaXNlCgogICAgZGVmIHNjYW5fcGluZyhzZWxmLCBpZGVudCk6CiAgICAgICAgcmV0dXJuIHNlbGYuZXhjaGFuZ2UoaWRlbnQsMSx0aW1lb3V0PS4wMDgsY29sbGVjdD1UcnVlKQoKICAgIGRlZiBzY2FuX3JlYWQoc2VsZiwgaWRlbnQsIGFkZHJlc3MsIHdpZHRoKToKICAgICAgICByZXR1cm4gc2VsZi5leGNoYW5nZShpZGVudCwyLGJ5dGVzKChhZGRyZXNzLHdpZHRoKSksd2lkdGgsY29sbGVjdD1UcnVlKQoKICAgIGRlZiBjYWxpYnJhdGVfY2VudGVyKHNlbGYsIGlkZW50KToKICAgICAgICBpZiB0eXBlKGlkZW50KSBpcyBub3QgaW50IG9yIG5vdCAwIDw9IGlkZW50IDwgMjU0IG9yIGlkZW50ID09IElNVV9JRDoKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5Lit5L2N5qCh5YeG5LuF5YWB6K645oyH5a6a5pyJ5pWI6Ii15py65Zyw5Z2AIiw0MDApCiAgICAgICAgIyBPZmZpY2lhbCBGVC1TQ1MgNC45IEhMUyA+PTMuNDMgUmVjYWw7IG5ldmVyIFNUUyB0b3JxdWU9MTI4IG9yIGdvYWw9MjA0OC4KICAgICAgICBzZWxmLmV4Y2hhbmdlKGlkZW50LDB4MEIpCgogICAgZGVmIHdyaXRlKHNlbGYsIGlkZW50LCBhZGRyZXNzLCB2YWx1ZSwgYWNjZXB0ZWRfaWRzPU5vbmUpOgogICAgICAgIGlmIGlkZW50ID09IElNVV9JRCBvciBhZGRyZXNzIG5vdCBpbiAoSURfQUREUkVTUywgTE9DS19BRERSRVNTLCBUT1JRVUVfQUREUkVTUyk6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIue7tOaKpOeoi+W6j+aLkue7neatpOWvhOWtmOWZqOWGmeWFpSIsIDQwMCkKICAgICAgICBpZiBhZGRyZXNzIGluIChMT0NLX0FERFJFU1MsIFRPUlFVRV9BRERSRVNTKSBhbmQgdmFsdWUgbm90IGluICgoMCwgMSkgaWYgYWRkcmVzcyA9PSBMT0NLX0FERFJFU1MgZWxzZSAoMCwpKToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi57u05oqk56iL5bqP5LiN5YWB6K645LiK5Yqb5oiW56e75Yqo6Ii15py6IiwgNDAwKQogICAgICAgIGlmIGFkZHJlc3MgPT0gSURfQUREUkVTUyBhbmQgdmFsdWUgbm90IGluIFNFUlZPX0lEUzoKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi55uu5qCH57yW5Y+35LiN5piv5pys5py6IDE1IOS4quWFs+iKgiBJRCIsIDQwMCkKICAgICAgICBzZWxmLmV4Y2hhbmdlKGlkZW50LCAzLCBieXRlcygoYWRkcmVzcywgdmFsdWUpKSwgYWNjZXB0ZWRfaWRzPWFjY2VwdGVkX2lkcykKCiAgICBkZWYgX3N3YXBfaWQoc2VsZiwgaWRlbnQsIHZhbHVlLCBvbGQsIG5ldywgdGVtcG9yYXJ5KToKICAgICAgICAjIE9ubHkgdGhlIGludGVybmFsIHRocmVlLW1vdmUgdHJhbnNhY3Rpb24gbWF5IHVzZSBpdHMgY2hlY2tlZCBzcGFyZSBJRC4KICAgICAgICBpZHM9KG9sZCxuZXcsdGVtcG9yYXJ5KQogICAgICAgIGlmIChsZW4oc2V0KGlkcykpIT0zIG9yIGFueSh0eXBlKGkpIGlzIG5vdCBpbnQgb3Igbm90IDE8PWk8PTI1MCBvciBpPT1JTVVfSUQgZm9yIGkgaW4gaWRzKQogICAgICAgICAgICAgICAgb3IgbmV3IG5vdCBpbiBTRVJWT19JRFMgb3IgdGVtcG9yYXJ5IGluIFNFUlZPX0lEUyBvciBpZGVudCBub3QgaW4gaWRzIG9yIHZhbHVlIG5vdCBpbiBpZHMgb3IgaWRlbnQ9PXZhbHVlKToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5LqS5o2i57yW5Y+35YaF6YOo5Zyw5Z2A5peg5pWIJyw0MDApCiAgICAgICAgc2VsZi5leGNoYW5nZShpZGVudCwzLGJ5dGVzKChJRF9BRERSRVNTLHZhbHVlKSksYWNjZXB0ZWRfaWRzPShpZGVudCx2YWx1ZSkpCgogICAgZGVmIF9udW1iZXJpbmdfc2Vjb25kYXJ5KHNlbGYsIGlkZW50KToKICAgICAgICAjIEhMUyBTRUNPTkRfSUQgaXMgYSBzZXBhcmF0ZSBFRVBST00gYWRkcmVzcy4gQ29uZmlybSBpdHMgYWN0dWFsIHZhbHVlCiAgICAgICAgIyBpbnN0ZWFkIG9mIGFzc3VtaW5nIE1BSU5fSUQgbWlycm9yZWQgaXQuIFJldGlyZSB0aGUgb2xkIHdyaXRlIGFsaWFzIGJlZm9yZQogICAgICAgICMgcmV1c2luZyB0aGUgbWFpbiBhZGRyZXNzIGZvciB0aGUgb3RoZXIgcGFydGljaXBhbnQgb2YgYW4gZXhjaGFuZ2UuCiAgICAgICAgIyBUaGlzIHByaXZhdGUgb3BlcmF0aW9uIGNhbiBvbmx5IHNldCB0aGUgYWRkcmVzc2VkIHNlcnZvJ3Mgb3duIGFsaWFzOwogICAgICAgICMgaXQgY2Fubm90IGFzc2lnbiBhbiBhcmJpdHJhcnkgYWxpYXMgb3IgY2hhbmdlIHRoZSBiYXVkIHJlZ2lzdGVyICg2KS4KICAgICAgICBpZiB0eXBlKGlkZW50KSBpcyBub3QgaW50IG9yIG5vdCAxPD1pZGVudDw9MjUwIG9yIGlkZW50PT1JTVVfSUQ6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+e8luWPt+WJr+WcsOWdgOaXoOaViCcsNDAwKQogICAgICAgIHNlbGYuZXhjaGFuZ2UoaWRlbnQsMyxieXRlcygoU0VDT05EQVJZX0lEX0FERFJFU1MsaWRlbnQpKSkKCgpkZWYgYmxhbmtfaW11KHN0YXR1cz0ic3RvcHBlZCIsIHJlYXNvbj0i5bCa5pyq5byA5aeLIElNVSDmtYvor5UiKToKICAgIHJldHVybiB7InN0YXR1cyI6IHN0YXR1cywgInJlYXNvbiI6IHJlYXNvbiwgInJlYWR5IjogRmFsc2UsICJpZCI6IElNVV9JRCwKICAgICAgICAgICAgInJvbGxfZGVnIjogTm9uZSwgInBpdGNoX2RlZyI6IE5vbmUsICJncmF2aXR5IjogTm9uZSwgImd5cm8iOiBOb25lLAogICAgICAgICAgICAicXVhdCI6IE5vbmUsICJzZXF1ZW5jZSI6IE5vbmUsICJhZ2VfbXMiOiBOb25lLCAic2FtcGxlX2FnZV9tcyI6IE5vbmUsCiAgICAgICAgICAgICJyZWZyZXNoX2h6IjogMC4wLCAiY29uc2VjdXRpdmVfc3RhbGVfYmxvY2tzIjogMCwgImNvbW11bmljYXRpb25fZXJyb3JzIjogMH0KCgpkZWYgZGVjb2RlX2ltdShyYXcpOgogICAgaWYgbGVuKHJhdykgIT0gMjAgb3IgcmF3WzE5XSAhPSAxIG9yIHJhd1sxOF0gJiB+MToKICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCJJTVUg6K+K5pat5pWw5o2u5qC85byP5LiN5Yy56YWN77yM6K+35qOA5p+lIEZUNiDlm7rku7YiLCA0MDkpCiAgICBneXJvID0gW3YgKiAuMDE3NSAqIG1hdGgucGkgLyAxODAgZm9yIHYgaW4gc3RydWN0LnVucGFjaygiPDNoIiwgcmF3Wzo2XSldCiAgICB4LCB5LCB6ID0gc3RydWN0LnVucGFjaygiPDNlIiwgcmF3WzY6MTJdKQogICAgbm9ybV9zcSA9IHgqeCArIHkqeSArIHoqegogICAgaWYgbm90IGFsbChtYXRoLmlzZmluaXRlKHYpIGZvciB2IGluICh4LCB5LCB6KSkgb3Igbm9ybV9zcSA+IDEuMDI6CiAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigiSU1VIOWbm+WFg+aVsOaXoOaViO+8jOetieW+heaWsOeahOiejeWQiOaVsOaNriIsIDQwOSkKICAgIHcgPSBtYXRoLnNxcnQobWF4KDAuMCwgMS4wLW5vcm1fc3EpKQogICAgbm9ybSA9IG1hdGguc3FydCh3KncgKyBub3JtX3NxKQogICAgdywgeCwgeSwgeiA9ICh2L25vcm0gZm9yIHYgaW4gKHcsIHgsIHksIHopKQogICAgZ3Jhdml0eSA9IFsyKih3KnkteCp6KSwgLTIqKHcqeCt5KnopLCAyKih4KngreSp5KS0xXQogICAgcm9sbCA9IG1hdGguZGVncmVlcyhtYXRoLmF0YW4yKC1ncmF2aXR5WzFdLCAtZ3Jhdml0eVsyXSkpCiAgICBwaXRjaCA9IG1hdGguZGVncmVlcyhtYXRoLmF0YW4yKGdyYXZpdHlbMF0sIG1hdGguaHlwb3QoZ3Jhdml0eVsxXSwgZ3Jhdml0eVsyXSkpKQogICAgc2VxdWVuY2UsIGFnZSA9IHN0cnVjdC51bnBhY2soIjxJSCIsIHJhd1sxMjoxOF0pCiAgICByZWFkeSA9IGJvb2wocmF3WzE4XSAmIDEpCiAgICByZXR1cm4geyJzdGF0dXMiOiAibGl2ZSIgaWYgcmVhZHkgYW5kIGFnZSA8PSA1MCBlbHNlICJ3YWl0aW5nIiBpZiBub3QgcmVhZHkgZWxzZSAic3RhbGUiLAogICAgICAgICAgICAicmVhc29uIjogIuS8oOaEn+WZqOWdkOagh+ezu+Wnv+aAgSIgaWYgcmVhZHkgYW5kIGFnZSA8PSA1MCBlbHNlICLono3lkIjlsJrmnKrlsLHnu6oiIGlmIG5vdCByZWFkeSBlbHNlICJJTVUg5qC35pys5bey6L+H5pyfIiwKICAgICAgICAgICAgInJlYWR5IjogcmVhZHkgYW5kIGFnZSA8PSA1MCwgImlkIjogSU1VX0lELCAicm9sbF9kZWciOiByb2xsLAogICAgICAgICAgICAicGl0Y2hfZGVnIjogcGl0Y2gsICJncmF2aXR5IjogZ3Jhdml0eSwgImd5cm8iOiBneXJvLCAicXVhdCI6IFt3LCB4LCB5LCB6XSwKICAgICAgICAgICAgInNlcXVlbmNlIjogc2VxdWVuY2UsICJhZ2VfbXMiOiBhZ2UsICJzYW1wbGVfYWdlX21zIjogMC4wfQoKCmRlZiBfcHJvdGVjdGVkX3JlYWQocGF0aCwgbWF4aW11bT0xMzEwNzIpOgogICAgdHJ5OiBiZWZvcmUgPSBwYXRoLmxzdGF0KCkKICAgIGV4Y2VwdCBGaWxlTm90Rm91bmRFcnJvcjogcmV0dXJuIE5vbmUKICAgIGlmIChub3Qgc3RhdC5TX0lTUkVHKGJlZm9yZS5zdF9tb2RlKSBvciBiZWZvcmUuc3RfdWlkICE9IDAgb3IgYmVmb3JlLnN0X21vZGUgJiAwbzAyMgogICAgICAgICAgICBvciBiZWZvcmUuc3Rfc2l6ZSA+IG1heGltdW0pOgogICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuS4reS9jeagoeWHhuS/neaKpOaWh+S7tuadg+mZkOaIluagvOW8j+S4jeWuieWFqO+8jOacquaJp+ihjOagoeWHhiIsNDA5KQogICAgZmQgPSBvcy5vcGVuKHBhdGgsb3MuT19SRE9OTFl8b3MuT19OT0ZPTExPV3xvcy5PX05PTkJMT0NLKQogICAgd2l0aCBvcy5mZG9wZW4oZmQsInJiIikgYXMgc3RyZWFtOgogICAgICAgIGFmdGVyID0gb3MuZnN0YXQoc3RyZWFtLmZpbGVubygpKQogICAgICAgIGlmIChhZnRlci5zdF9pbm8sYWZ0ZXIuc3RfZGV2KSAhPSAoYmVmb3JlLnN0X2lubyxiZWZvcmUuc3RfZGV2KToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5Lit5L2N5qCh5YeG5L+d5oqk5paH5Lu25bey5Y+Y5YyW77yM5pyq5omn6KGM5qCh5YeGIiw0MDkpCiAgICAgICAgdmFsdWUgPSBzdHJlYW0ucmVhZChtYXhpbXVtKzEpCiAgICBpZiBsZW4odmFsdWUpPm1heGltdW06IHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuS4reS9jeagoeWHhuS/neaKpOaWh+S7tui/h+mVvyIsNDA5KQogICAgcmV0dXJuIHZhbHVlCgoKZGVmIF9jZW50ZXJfYXRvbWljKHBhdGgsIGRhdGEpOgogICAgcHJldmlvdXMgPSBwYXRoLmxzdGF0KCkgaWYgcGF0aC5leGlzdHMoKSBlbHNlIE5vbmUKICAgIGZkLG5hbWUgPSB0ZW1wZmlsZS5ta3N0ZW1wKHByZWZpeD0iLiIrcGF0aC5uYW1lKyItIixkaXI9cGF0aC5wYXJlbnQpCiAgICB0cnk6CiAgICAgICAgb3MuZmNobW9kKGZkLHN0YXQuU19JTU9ERShwcmV2aW91cy5zdF9tb2RlKSBpZiBwcmV2aW91cyBlbHNlIDBvNjQ0KQogICAgICAgIGlmIHByZXZpb3VzOiBvcy5mY2hvd24oZmQscHJldmlvdXMuc3RfdWlkLHByZXZpb3VzLnN0X2dpZCkKICAgICAgICB3aXRoIG9zLmZkb3BlbihmZCwid2IiKSBhcyBzdHJlYW06CiAgICAgICAgICAgIHN0cmVhbS53cml0ZShkYXRhKTtzdHJlYW0uZmx1c2goKTtvcy5mc3luYyhzdHJlYW0uZmlsZW5vKCkpCiAgICAgICAgb3MucmVwbGFjZShuYW1lLHBhdGgpCiAgICAgICAgZGlyZWN0b3J5ID0gb3Mub3BlbihwYXRoLnBhcmVudCxvcy5PX1JET05MWXxvcy5PX0RJUkVDVE9SWSkKICAgICAgICB0cnk6IG9zLmZzeW5jKGRpcmVjdG9yeSkKICAgICAgICBmaW5hbGx5OiBvcy5jbG9zZShkaXJlY3RvcnkpCiAgICBmaW5hbGx5OgogICAgICAgIGlmIG9zLnBhdGguZXhpc3RzKG5hbWUpOiBvcy51bmxpbmsobmFtZSkKCgpkZWYgX2NlbnRlcl9wcm9maWxlX3NoYXBlKGRhdGEpOgogICAgbmFtZXM9KCJsZWZ0X2hpcF95YXciLCJsZWZ0X2hpcF9yb2xsIiwibGVmdF9oaXBfcGl0Y2giLCJsZWZ0X2tuZWUiLCJsZWZ0X2Fua2xlIiwKICAgICAgICAibmVja19waXRjaCIsImhlYWRfcGl0Y2giLCJoZWFkX3lhdyIsImhlYWRfcm9sbCIsIm1vdXRoIiwKICAgICAgICAicmlnaHRfaGlwX3lhdyIsInJpZ2h0X2hpcF9yb2xsIiwicmlnaHRfaGlwX3BpdGNoIiwicmlnaHRfa25lZSIsInJpZ2h0X2Fua2xlIikKICAgIGRlZiBmaW5pdGUodmFsdWUpOnJldHVybiB0eXBlKHZhbHVlKSBpbiAoaW50LGZsb2F0KSBhbmQgbWF0aC5pc2Zpbml0ZSh2YWx1ZSkKICAgIGZvciBrZXkgaW4gKCJtb3Rpb25fZW5hYmxlZCIsImltdV9tb3VudF92ZXJpZmllZCIsInVuaXRzX3ZlcmlmaWVkIik6CiAgICAgICAgaWYga2V5IGluIGRhdGEgYW5kIHR5cGUoZGF0YVtrZXldKSBpcyBub3QgYm9vbDogcmV0dXJuIEZhbHNlCiAgICBxdWF0PWRhdGEuZ2V0KCJpbXVfbW91bnRfcXVhdCIsWzEsMCwwLDBdKQogICAgaWYgKG5vdCBpc2luc3RhbmNlKHF1YXQsbGlzdCkgb3IgbGVuKHF1YXQpIT00IG9yIG5vdCBhbGwoZmluaXRlKHYpIGZvciB2IGluIHF1YXQpCiAgICAgICAgICAgIG9yIGFicyhzdW0odip2IGZvciB2IGluIHF1YXQpLTEpPjFlLTYpOiByZXR1cm4gRmFsc2UKICAgIGlmIGRhdGEuZ2V0KCJtb3Rpb25fZW5hYmxlZCIpIGFuZCAobm90IGRhdGEuZ2V0KCJpbXVfbW91bnRfdmVyaWZpZWQiKQogICAgICAgICAgICBvciBhbnkoci5nZXQoImNhbGlicmF0ZWQiKSBpcyBub3QgVHJ1ZSBmb3IgciBpbiBkYXRhWyJqb2ludHMiXSkpOnJldHVybiBGYWxzZQogICAgY3VycmVudD1kYXRhLmdldCgiY3VycmVudF9tYV9wZXJfY291bnQiLDApCiAgICBpZiBub3QgZmluaXRlKGN1cnJlbnQpIG9yIChkYXRhLmdldCgidW5pdHNfdmVyaWZpZWQiKSBhbmQgY3VycmVudDw9MCk6IHJldHVybiBGYWxzZQogICAgZm9yIGluZGV4LHJvdyBpbiBlbnVtZXJhdGUoZGF0YVsiam9pbnRzIl0pOgogICAgICAgIGlmIHJvd1sibmFtZSJdIT1uYW1lc1tpbmRleF06IHJldHVybiBGYWxzZQogICAgICAgIGxvd2VyLHVwcGVyPXJvdy5nZXQoIm1pbl9yYWQiKSxyb3cuZ2V0KCJtYXhfcmFkIikKICAgICAgICBpZiBsb3dlciBpcyBOb25lIGFuZCB1cHBlciBpcyBOb25lOgogICAgICAgICAgICBpZiByb3cuZ2V0KCJjYWxpYnJhdGVkIik6cmV0dXJuIEZhbHNlCiAgICAgICAgZWxpZiBub3QgKGZpbml0ZShsb3dlcikgYW5kIGZpbml0ZSh1cHBlcikgYW5kIGxvd2VyPHVwcGVyKTpyZXR1cm4gRmFsc2UKICAgICAgICBlbHNlOgogICAgICAgICAgICBmb3IgYW5nbGUgaW4gKGxvd2VyLHVwcGVyKToKICAgICAgICAgICAgICAgIHJhdz1yb3dbInplcm9fcmF3Il0rYW5nbGUqcm93WyJkaXJlY3Rpb24iXSo0MDk2L21hdGgudGF1CiAgICAgICAgICAgICAgICBpZiBub3QgMDw9bWF0aC5jb3B5c2lnbihtYXRoLmZsb29yKGFicyhyYXcpKy41KSxyYXcpPD00MDk1OnJldHVybiBGYWxzZQogICAgcmV0dXJuIFRydWUKCgpkZWYgbWlkcG9pbnRfaW52YWxpZGF0ZWRfaWRzKCk6CiAgICBpZiBhbnkocGFyZW50LmlzX3N5bWxpbmsoKSBmb3IgcGFyZW50IGluIChDRU5URVJfRElSRUNUT1JZLCpDRU5URVJfRElSRUNUT1JZLnBhcmVudHMpKToKICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLkuK3kvY3kv53miqTnm67lvZXkuI3lhYHorrjnrKblj7fpk77mjqUiLDQwOSkKICAgIGV4aXN0aW5nX21hcmtlciA9IF9wcm90ZWN0ZWRfcmVhZChDRU5URVJfRElSRUNUT1JZLyJoZDE5MTAtbWlkcG9pbnQtaW52YWxpZGF0ZWQuanNvbiIsNDA5NikKICAgIG1hcmtlZCA9IHNldCgpCiAgICBpZiBleGlzdGluZ19tYXJrZXIgaXMgbm90IE5vbmU6CiAgICAgICAgZGF0YSA9IGpzb24ubG9hZHMoZXhpc3RpbmdfbWFya2VyKQogICAgICAgIGlkcyA9IGRhdGEuZ2V0KCJpbnZhbGlkYXRlZF9pZHMiKSBpZiBpc2luc3RhbmNlKGRhdGEsZGljdCkgZWxzZSBOb25lCiAgICAgICAgaWYgKG5vdCBpc2luc3RhbmNlKGRhdGEsZGljdCkgb3Igc2V0KGRhdGEpIT17InZlcnNpb24iLCJpbnZhbGlkYXRlZF9pZHMifQogICAgICAgICAgICAgICAgb3IgdHlwZShkYXRhWyJ2ZXJzaW9uIl0pIGlzIG5vdCBpbnQgb3IgZGF0YVsidmVyc2lvbiJdIT0xIG9yIG5vdCBpc2luc3RhbmNlKGlkcyxsaXN0KQogICAgICAgICAgICAgICAgb3IgYW55KHR5cGUodikgaXMgbm90IGludCBvciBub3QgMDw9djwyNTQgb3Igdj09MjAwIGZvciB2IGluIGlkcykKICAgICAgICAgICAgICAgIG9yIGxlbihzZXQoaWRzKSkhPWxlbihpZHMpKToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5bey5pyJ5Lit5L2N5qCh5YeG5L+d5oqk6K6w5b2V5qC85byP5pyq55+l77yM5pyq5omn6KGM5qCh5YeGIiw0MDkpCiAgICAgICAgbWFya2VkLnVwZGF0ZShpZHMpCiAgICByZXR1cm4gbWFya2VkCgpkZWYgaW52YWxpZGF0ZV9jZW50ZXJfY2FsaWJyYXRpb24oaWRlbnQpOgogICAgIiIiUGVyc2lzdCBjb25zZXJ2YXRpdmUgZmxhZ3MgYmVmb3JlIGFuIG9yaWdpbi1jaGFuZ2luZyAwQjsgbm8gemVybyByZXdyaXRlLgoKICAgIE9ubHkgZml4ZWQgcm9vdC1vd25lZCBwYXRocyBhbmQgdGhlIGZpeGVkIGluc3RhbGxlZCBzZXJpYWxpemVyIGFyZSB1c2VkLgogICAgRXh0cmFjdCBpdHMgcHVyZSBzZXJpYWxpemVyIGZ1bmN0aW9ucyByYXRoZXIgdGhhbiBpbXBvcnRpbmcgdXNlci9DV0QgY29kZS4KICAgIE1hcmtlciBmaXJzdCwgdGhlbiBzYXZlZC9tYWluOyBhIGZhaWx1cmUgbmV2ZXIgcmVzdG9yZXMgYSBjYWxpYnJhdGVkIGZsYWcuCiAgICAiIiIKICAgIGRpcmVjdG9yeSA9IENFTlRFUl9ESVJFQ1RPUlkKICAgIGZvciBwYXJlbnQgaW4gKGRpcmVjdG9yeSwqZGlyZWN0b3J5LnBhcmVudHMpOgogICAgICAgIGlmIHBhcmVudC5pc19zeW1saW5rKCk6IHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuS4reS9jeagoeWHhuS/neaKpOebruW9leS4jeWFgeiuuOespuWPt+mTvuaOpSIsNDA5KQogICAgZGlyZWN0b3J5Lm1rZGlyKHBhcmVudHM9VHJ1ZSxleGlzdF9vaz1UcnVlKQogICAgbWV0YSA9IGRpcmVjdG9yeS5zdGF0KCkKICAgIGlmIG1ldGEuc3RfdWlkICE9IDAgb3IgbWV0YS5zdF9tb2RlICYgMG8wMjI6CiAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5Lit5L2N5qCh5YeG5L+d5oqk55uu5b2V5p2D6ZmQ5LiN5a6J5YWoIiw0MDkpCiAgICBtYWluID0gZGlyZWN0b3J5LyJoZDE5MTAtY2FsaWJyYXRpb24udG9tbCIKICAgIHNhdmVkID0gZGlyZWN0b3J5LyJoZDE5MTAtY2FsaWJyYXRpb24uc2F2ZWQudG9tbCIKICAgIG1hcmtlciA9IGRpcmVjdG9yeS8iaGQxOTEwLW1pZHBvaW50LWludmFsaWRhdGVkLmpzb24iCiAgICBjb25maWdfcmF3ID0gX3Byb3RlY3RlZF9yZWFkKGRpcmVjdG9yeS8icm9ib3RkLnRvbWwiKQogICAgaWYgY29uZmlnX3JhdyBpcyBub3QgTm9uZToKICAgICAgICBjb25maWcgPSB0b21sbGliLmxvYWRzKGNvbmZpZ19yYXcuZGVjb2RlKCkpCiAgICAgICAgaWYgY29uZmlnLmdldCgiYnVzIix7fSkuZ2V0KCJmZWV0ZWNoX2NhbGlicmF0aW9uIikgIT0gc3RyKG1haW4pOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLlvZPliY3mnI3liqHmoIflrprot6/lvoTkuI3ljLnphY3vvIzmnKrmiafooYzkuK3kvY3moKHlh4YiLDQwOSkKICAgIG1hcmtlZCA9IG1pZHBvaW50X2ludmFsaWRhdGVkX2lkcygpCiAgICB2YWx1ZXM9W10KICAgIHRvcCA9IHsibW90aW9uX2VuYWJsZWQiLCJpbXVfbW91bnRfdmVyaWZpZWQiLCJpbXVfbW91bnRfcXVhdCIsImpvaW50cyIsImN1cnJlbnRfbWFfcGVyX2NvdW50IiwidW5pdHNfdmVyaWZpZWQifQogICAgam9pbnQgPSB7Im5hbWUiLCJpZCIsInplcm9fcmF3IiwiZGlyZWN0aW9uIiwiY2FsaWJyYXRlZCIsIm1pbl9yYWQiLCJtYXhfcmFkIn0KICAgIGZvciBwYXRoIGluIChzYXZlZCxtYWluKToKICAgICAgICByYXcgPSBfcHJvdGVjdGVkX3JlYWQocGF0aCkKICAgICAgICBpZiByYXcgaXMgTm9uZTogY29udGludWUKICAgICAgICBvcmlnaW5hbCA9IHRvbWxsaWIubG9hZHMocmF3LmRlY29kZSgpKQogICAgICAgIHJvd3MgPSBvcmlnaW5hbC5nZXQoImpvaW50cyIpCiAgICAgICAgaWYgKHNldChvcmlnaW5hbCktdG9wIG9yIG5vdCBpc2luc3RhbmNlKHJvd3MsbGlzdCkgb3IgbGVuKHJvd3MpIT0xNQogICAgICAgICAgICAgICAgb3IgYW55KG5vdCBpc2luc3RhbmNlKHIsZGljdCkgb3Igc2V0KHIpLWpvaW50IG9yIHR5cGUoci5nZXQoImlkIikpIGlzIG5vdCBpbnQKICAgICAgICAgICAgICAgICAgICAgICBvciBub3QgMDw9clsiaWQiXTwyNTQgb3IgclsiaWQiXT09MjAwIG9yIG5vdCBpc2luc3RhbmNlKHIuZ2V0KCJuYW1lIiksc3RyKQogICAgICAgICAgICAgICAgICAgICAgIG9yIHR5cGUoci5nZXQoInplcm9fcmF3IikpIGlzIG5vdCBpbnQgb3Igbm90IDA8PXJbInplcm9fcmF3Il08PTQwOTUKICAgICAgICAgICAgICAgICAgICAgICBvciB0eXBlKHIuZ2V0KCJkaXJlY3Rpb24iKSkgaXMgbm90IGludCBvciByWyJkaXJlY3Rpb24iXSBub3QgaW4gKC0xLDEpCiAgICAgICAgICAgICAgICAgICAgICAgb3IgKCJjYWxpYnJhdGVkIiBpbiByIGFuZCB0eXBlKHJbImNhbGlicmF0ZWQiXSkgaXMgbm90IGJvb2wpIGZvciByIGluIHJvd3MpCiAgICAgICAgICAgICAgICBvciBsZW4oe3JbImlkIl0gZm9yIHIgaW4gcm93c30pIT0xNSBvciBsZW4oe3JbIm5hbWUiXSBmb3IgciBpbiByb3dzfSkhPTE1KToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5bey5pyJ5qCH5a6a5paH5Lu257uT5p6E5pyq55+l77yM5pyq5omn6KGM5Lit5L2N5qCh5YeGIiw0MDkpCiAgICAgICAgaWYgbm90IF9jZW50ZXJfcHJvZmlsZV9zaGFwZShvcmlnaW5hbCk6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuW3suacieagh+WumuWtl+auteexu+Wei+aIluaVsOWAvOacquefpe+8jOacquaJp+ihjOS4reS9jeagoeWHhiIsNDA5KQogICAgICAgIGNoYW5nZWQgPSBjb3B5LmRlZXBjb3B5KG9yaWdpbmFsKQogICAgICAgIG1hdGNoZXMgPSBbciBmb3IgciBpbiBjaGFuZ2VkWyJqb2ludHMiXSBpZiByWyJpZCJdPT1pZGVudF0KICAgICAgICBpZiBtYXRjaGVzOgogICAgICAgICAgICBtYXRjaGVzWzBdWyJjYWxpYnJhdGVkIl09RmFsc2U7Y2hhbmdlZFsibW90aW9uX2VuYWJsZWQiXT1GYWxzZQogICAgICAgIHZhbHVlcy5hcHBlbmQoKHBhdGgsb3JpZ2luYWwsY2hhbmdlZCkpCiAgICB1cGRhdGVzPVtdCiAgICBuZWVkX3NhdmVkID0gKG5vdCBhbnkocGF0aD09c2F2ZWQgZm9yIHBhdGgsXyxfIGluIHZhbHVlcykKICAgICAgICBhbmQgYW55KHBhdGg9PW1haW4gYW5kIGFueShyWyJpZCJdPT1pZGVudCBmb3IgciBpbiBjaGFuZ2VkWyJqb2ludHMiXSkgZm9yIHBhdGgsXyxjaGFuZ2VkIGluIHZhbHVlcykpCiAgICBpZiBuZWVkX3NhdmVkIG9yIGFueShvcmlnaW5hbCE9Y2hhbmdlZCBmb3IgXyxvcmlnaW5hbCxjaGFuZ2VkIGluIHZhbHVlcyk6CiAgICAgICAgaWYgYW55KHBhcmVudC5pc19zeW1saW5rKCkgZm9yIHBhcmVudCBpbiBDRU5URVJfU0VSSUFMSVpFUi5wYXJlbnRzKToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5Zu65a6a5qCH5a6a57uE5Lu26Lev5b6E5LiN5YWB6K6456ym5Y+36ZO+5o6lIiw0MDkpCiAgICAgICAgc291cmNlID0gX3Byb3RlY3RlZF9yZWFkKENFTlRFUl9TRVJJQUxJWkVSKQogICAgICAgIGlmIHNvdXJjZSBpcyBOb25lOiByYWlzZSBNYWludGVuYW5jZUVycm9yKCLlm7rlrprmoIflrprluo/liJfljJbnu4Tku7bnvLrlpLHvvIzmnKrmiafooYzkuK3kvY3moKHlh4YiLDQwOSkKICAgICAgICBmdW5jdGlvbnMgPSBbbm9kZSBmb3Igbm9kZSBpbiBhc3QucGFyc2Uoc291cmNlKS5ib2R5CiAgICAgICAgICAgICAgICAgICAgIGlmIGlzaW5zdGFuY2Uobm9kZSxhc3QuRnVuY3Rpb25EZWYpIGFuZCBub2RlLm5hbWUgaW4gKCJrZXkiLCJhdG9tIiwiZHVtcHMiKV0KICAgICAgICBpZiB7bm9kZS5uYW1lIGZvciBub2RlIGluIGZ1bmN0aW9uc30hPXsia2V5IiwiYXRvbSIsImR1bXBzIn0gb3IgbGVuKGZ1bmN0aW9ucykhPTM6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuWbuuWumuagh+WumuW6j+WIl+WMlue7hOS7tuagvOW8j+acquefpe+8jOacquaJp+ihjOS4reS9jeagoeWHhiIsNDA5KQogICAgICAgIG5hbWVzcGFjZT17Impzb24iOmpzb24sIm1hdGgiOm1hdGgsImRhdGV0aW1lIjpkYXRldGltZX0KICAgICAgICBleGVjKGNvbXBpbGUoYXN0Lk1vZHVsZShib2R5PWZ1bmN0aW9ucyx0eXBlX2lnbm9yZXM9W10pLHN0cihDRU5URVJfU0VSSUFMSVpFUiksImV4ZWMiKSxuYW1lc3BhY2UpCiAgICAgICAgZm9yIHBhdGgsb3JpZ2luYWwsY2hhbmdlZCBpbiB2YWx1ZXM6CiAgICAgICAgICAgIGlmIG9yaWdpbmFsPT1jaGFuZ2VkIGFuZCBub3QgKG5lZWRfc2F2ZWQgYW5kIHBhdGg9PW1haW4pOiBjb250aW51ZQogICAgICAgICAgICBlbmNvZGVkPW5hbWVzcGFjZVsiZHVtcHMiXShjaGFuZ2VkKS5lbmNvZGUoKQogICAgICAgICAgICBpZiB0b21sbGliLmxvYWRzKGVuY29kZWQuZGVjb2RlKCkpICE9IGNoYW5nZWQ6CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLmoIflrprkv53miqTluo/liJfljJbmoKHpqozlpLHotKXvvIzmnKrmiafooYzkuK3kvY3moKHlh4YiLDQwOSkKICAgICAgICAgICAgaWYgbmVlZF9zYXZlZCBhbmQgcGF0aD09bWFpbjp1cGRhdGVzLmluc2VydCgwLChzYXZlZCxlbmNvZGVkKSkKICAgICAgICAgICAgaWYgb3JpZ2luYWwhPWNoYW5nZWQ6dXBkYXRlcy5hcHBlbmQoKHBhdGgsZW5jb2RlZCkpCiAgICBtYXJrZWQuYWRkKGlkZW50KQogICAgZXhwZWN0ZWQ9eyJ2ZXJzaW9uIjoxLCJpbnZhbGlkYXRlZF9pZHMiOnNvcnRlZChtYXJrZWQpfQogICAgX2NlbnRlcl9hdG9taWMobWFya2VyLChqc29uLmR1bXBzKGV4cGVjdGVkLHNvcnRfa2V5cz1UcnVlKSsiXG4iKS5lbmNvZGUoKSkKICAgIGlmIGpzb24ubG9hZHMoX3Byb3RlY3RlZF9yZWFkKG1hcmtlciw0MDk2KSkhPWV4cGVjdGVkOgogICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuS4reS9jeS/neaKpOiusOW9leaMgeS5heWMluivu+WbnuS4jeS4gOiHtO+8jOacquaJp+ihjOagoeWHhiIsNTAzKQogICAgZm9yIHBhdGgsZW5jb2RlZCBpbiB1cGRhdGVzOgogICAgICAgIF9jZW50ZXJfYXRvbWljKHBhdGgsZW5jb2RlZCkKICAgICAgICBpZiB0b21sbGliLmxvYWRzKF9wcm90ZWN0ZWRfcmVhZChwYXRoKS5kZWNvZGUoKSkhPXRvbWxsaWIubG9hZHMoZW5jb2RlZC5kZWNvZGUoKSk6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuagh+WumuWkseaViOS/neaKpOivu+WbnuS4jeS4gOiHtO+8jOacquaJp+ihjOagoeWHhiIsNTAzKQogICAgcmV0dXJuIHsiaW52YWxpZGF0ZWRfaWRzIjpzb3J0ZWQobWFya2VkKSwiY2FsaWJyYXRpb25fZmlsZXNfdXBkYXRlZCI6bGVuKHVwZGF0ZXMpLAogICAgICAgICAgICAicmVxdWlyZXNfbmV3X2NhcHR1cmUiOlRydWUsIm1hcmtlcl9wZXJzaXN0ZWQiOlRydWV9CgoKY2xhc3MgU2Vzc2lvbjoKICAgIGRlZiBfX2luaXRfXyhzZWxmLCBjb25maWcsIGJ1cywgc2VydmljZV9jaGVjaz1yb2JvdGRfc3RhdGUsIGF1ZGlvX2ZhY3Rvcnk9Tm9uZSwgY2xvY2s9dGltZS5tb25vdG9uaWMsIGNhbGlicmF0aW9uX2ludmFsaWRhdG9yPU5vbmUpOgogICAgICAgIHNlbGYudG9rZW4sIHNlbGYubW9kZSA9IGNvbmZpZ1sidG9rZW4iXSwgY29uZmlnWyJtb2RlIl0KICAgICAgICBzZWxmLmJ1cywgc2VsZi5zZXJ2aWNlX2NoZWNrLCBzZWxmLmNsb2NrID0gYnVzLCBzZXJ2aWNlX2NoZWNrLCBjbG9jawogICAgICAgIHNlbGYuc3RhcnRlZCA9IHNlbGYubGFzdF9zZWVuID0gY2xvY2soKQogICAgICAgIHNlbGYubGFzdF9zZXJ2aWNlX2NoZWNrID0gMC4wCiAgICAgICAgc2VsZi5zZXJ2aWNlX3Byb2JlPU5vbmUKICAgICAgICBzZWxmLmVuZGVkID0gRmFsc2UKICAgICAgICBzZWxmLmVuZF9yZWFzb24gPSBOb25lCiAgICAgICAgc2VsZi5lcnJvciA9ICIiCiAgICAgICAgc2VsZi5zZXJ2b19yb3dzID0gW10KICAgICAgICBzZWxmLnNlc3Npb25faWQgPSBzZWNyZXRzLnRva2VuX2hleCgxNikgICMgUHVibGljIGlkZW50aXR5LCBuZXZlciB0aGUgb3duZXIgdG9rZW4uCiAgICAgICAgc2VsZi5zY2FuX3Byb2dyZXNzID0gYmxhbmtfc2NhbigpCiAgICAgICAgc2VsZi5zY2FuX3BoYXNlID0gc2VsZi5zY2FuX3JvdyA9IE5vbmUKICAgICAgICBzZWxmLnNjYW5faWRlbnRpdHlfcmF3ID0gTm9uZQogICAgICAgIHNlbGYucHJvYmVfY29uZmxpY3RzID0ge30KICAgICAgICBzZWxmLnBvc2l0aW9uX2ZhaWxlZD1zZXQoKQogICAgICAgIHNlbGYucG9zaXRpb25fZHVlPTAuMAogICAgICAgIHNlbGYucG9zaXRpb25faW5kZXg9MAogICAgICAgIHNlbGYubnVtYmVyaW5nX2V2aWRlbmNlID0ge30KICAgICAgICBzZWxmLmNoYWluID0gTm9uZQogICAgICAgIHNlbGYucmVjZWlwdCA9IE5vbmUKICAgICAgICBzZWxmLmNlbnRlcl9yZWNlaXB0ID0gTm9uZQogICAgICAgIHNlbGYuY2FsaWJyYXRpb25faW52YWxpZGF0b3IgPSBjYWxpYnJhdGlvbl9pbnZhbGlkYXRvciBvciBpbnZhbGlkYXRlX2NlbnRlcl9jYWxpYnJhdGlvbgogICAgICAgIHNlbGYuaW11X3J1bm5pbmcsIHNlbGYuaW11ID0gRmFsc2UsIGJsYW5rX2ltdSgpCiAgICAgICAgc2VsZi5pbXVfYXQgPSBzZWxmLmltdV90aWNrID0gc2VsZi5pbXVfbGFzdF9zZXF1ZW5jZSA9IE5vbmUKICAgICAgICBzZWxmLmltdV9lcnJvcnMgPSBzZWxmLmltdV9zdGFsZSA9IDAKICAgICAgICBzZWxmLmltdV90aW1lcyA9IGNvbGxlY3Rpb25zLmRlcXVlKG1heGxlbj0xNTApCiAgICAgICAgc2VsZi5pbXVfcmVhZF90aW1lcyA9IGNvbGxlY3Rpb25zLmRlcXVlKG1heGxlbj0xNTApCiAgICAgICAgc2VsZi5pbXVfc2FtcGxlX2lkID0gc2VsZi5pbXVfZHVwbGljYXRlcyA9IHNlbGYuaW11X3NlcXVlbmNlX2dhcHMgPSAwCiAgICAgICAgc2VsZi5hdWRpbyA9IE5vbmUKICAgICAgICBzZWxmLmF1ZGlvX2ZhY3RvcnkgPSBhdWRpb19mYWN0b3J5CgogICAgZGVmIGF1ZGlvX2RldmljZShzZWxmKToKICAgICAgICBpZiBzZWxmLmF1ZGlvIGlzIE5vbmU6CiAgICAgICAgICAgIGlmIHNlbGYuYXVkaW9fZmFjdG9yeSBpcyBOb25lOgogICAgICAgICAgICAgICAgZnJvbSBib2FyZF9hdWRpbyBpbXBvcnQgQm9hcmRBdWRpbwogICAgICAgICAgICAgICAgc2VsZi5hdWRpb19mYWN0b3J5ID0gQm9hcmRBdWRpbwogICAgICAgICAgICBzZWxmLmF1ZGlvID0gc2VsZi5hdWRpb19mYWN0b3J5KCkKICAgICAgICByZXR1cm4gc2VsZi5hdWRpbwoKICAgIGRlZiBpbXVfc25hcHNob3Qoc2VsZiwgb3duZWQ9RmFsc2UpOgogICAgICAgIGltdSA9IGRpY3Qoc2VsZi5pbXUpCiAgICAgICAgaWYgc2VsZi5pbXVfYXQgaXMgbm90IE5vbmU6CiAgICAgICAgICAgIGltdVsic2FtcGxlX2FnZV9tcyJdID0gbWF4KDAuMCwgKHNlbGYuY2xvY2soKS1zZWxmLmltdV9hdCkqMTAwMCkKICAgICAgICAgICAgaWYgc2VsZi5jbG9jaygpLXNlbGYuaW11X2F0ID4gSU1VX1NUQUxFX1NFQ09ORFM6CiAgICAgICAgICAgICAgICBpbXUudXBkYXRlKHN0YXR1cz0ic3RhbGUiLCByZWFkeT1GYWxzZSwgcmVhc29uPSJJTVUg5pWw5o2u5bey5YGc5q2i5pu05pawIikKICAgICAgICAgICAgICAgIGZvciBrZXkgaW4gKCJyb2xsX2RlZyIsICJwaXRjaF9kZWciLCAiZ3Jhdml0eSIsICJneXJvIiwgInF1YXQiKToKICAgICAgICAgICAgICAgICAgICBpbXVba2V5XSA9IE5vbmUKICAgICAgICByZXR1cm4geyJhY3RpdmUiOiBub3Qgc2VsZi5lbmRlZCwgIm93bmVkIjogb3duZWQsCiAgICAgICAgICAgICAgICAibW9kZSI6IHNlbGYubW9kZSBpZiBub3Qgc2VsZi5lbmRlZCBlbHNlICJpZGxlIiwKICAgICAgICAgICAgICAgICJpbXVfcnVubmluZyI6IHNlbGYuaW11X3J1bm5pbmcgYW5kIG5vdCBzZWxmLmVuZGVkLCAiaW11IjogaW11fQoKICAgIGRlZiBzbmFwc2hvdChzZWxmLCBvd25lZD1GYWxzZSk6CiAgICAgICAgaW11ID0gc2VsZi5pbXVfc25hcHNob3Qob3duZWQpWyJpbXUiXQogICAgICAgIGF1ZGlvID0gc2VsZi5hdWRpby5zdGF0dXMoKSBpZiBzZWxmLmF1ZGlvIGVsc2UgeyJtaWNyb3Bob25lIjogeyJzdGF0ZSI6ICJzdG9wcGVkIn0sICJzcGVha2VyIjogeyJzdGF0ZSI6ICJzdG9wcGVkIn19CiAgICAgICAgcmV0dXJuIHsiYXZhaWxhYmxlIjogVHJ1ZSwgImFjdGl2ZSI6IG5vdCBzZWxmLmVuZGVkLCAib3duZWQiOiBvd25lZCwKICAgICAgICAgICAgICAgICJtb2RlIjogc2VsZi5tb2RlIGlmIG5vdCBzZWxmLmVuZGVkIGVsc2UgImlkbGUiLCAicm9ib3RkX3J1bm5pbmciOiBGYWxzZSwKICAgICAgICAgICAgICAgICJzZXJpYWxfYXZhaWxhYmxlIjogRmFsc2UsICJpbXVfcnVubmluZyI6IHNlbGYuaW11X3J1bm5pbmcsCiAgICAgICAgICAgICAgICAiaW11IjogaW11LCAiYXVkaW8iOiBhdWRpbywgImRldmljZXMiOiBzZWxmLnNlcnZvX3Jvd3MsCiAgICAgICAgICAgICAgICAiY2hhaW4iOiBzZWxmLmNoYWluLCAicmVjZWlwdCI6IHNlbGYucmVjZWlwdCwgImNlbnRlcl9yZWNlaXB0IjpzZWxmLmNlbnRlcl9yZWNlaXB0LAogICAgICAgICAgICAgICAgImVycm9yIjogc2VsZi5lcnJvciwKICAgICAgICAgICAgICAgICJlbmRfcmVhc29uIjogc2VsZi5lbmRfcmVhc29uLCAic2Vzc2lvbl9pZCI6c2VsZi5zZXNzaW9uX2lkLAogICAgICAgICAgICAgICAgInNjYW4iOmRpY3Qoc2VsZi5zY2FuX3Byb2dyZXNzKSwgIm51bWJlcmVkX2lkcyI6c29ydGVkKHNlbGYubnVtYmVyaW5nX2V2aWRlbmNlKSwKICAgICAgICAgICAgICAgICJudW1iZXJpbmdfZXZpZGVuY2UiOmRpY3Qoc2VsZi5udW1iZXJpbmdfZXZpZGVuY2UpLAogICAgICAgICAgICAgICAgImh1YiI6IHsiYXV0b21hdGljX2RldGVjdGlvbiI6IEZhbHNlLCAibWVzc2FnZSI6ICJIVUIg5Li66KKr5Yqo5L6b55S15YiG57q/5p2/77yM6K+35oyJ5a6e5ouN5o6l57q/5qOA5p+l5L6b55S15LiO6L+e5o6lIn19CgogICAgZGVmIF9jaGVja19vd25lcihzZWxmLCByZXF1ZXN0KToKICAgICAgICB0b2tlbiA9IHJlcXVlc3QuZ2V0KCJ0b2tlbiIpCiAgICAgICAgaWYgbm90IGlzaW5zdGFuY2UodG9rZW4sIHN0cikgb3Igbm90IHNlY3JldHMuY29tcGFyZV9kaWdlc3QodG9rZW4sIHNlbGYudG9rZW4pOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLnu7TmiqTkvJror53mraPnlLHlj6bkuIDkuKrkuK3mjqfkvb/nlKgiLCA0MDkpCiAgICAgICAgc2VsZi5sYXN0X3NlZW4gPSBzZWxmLmNsb2NrKCkKCiAgICBAcHJvcGVydHkKICAgIGRlZiBzY2FuX3J1bm5pbmcoc2VsZik6CiAgICAgICAgcmV0dXJuIHNlbGYuc2Nhbl9wcm9ncmVzc1sicnVubmluZyJdCgogICAgZGVmIF9yZW1lbWJlcl9udW1iZXJlZChzZWxmLCBpbmZvLCBzb3VyY2UpOgogICAgICAgIGlkZW50ID0gaW5mby5nZXQoImlkIikKICAgICAgICBpZiAodHlwZShpZGVudCkgaXMgaW50IGFuZCBpZGVudCBpbiBTRVJWT19JRFMgYW5kIGluZm8uZ2V0KCJraW5kIikgPT0gInNlcnZvIgogICAgICAgICAgICAgICAgYW5kIGluZm8uZ2V0KCJpZGVudGl0eV92ZXJpZmllZCIpIGlzIFRydWUgYW5kIGluZm8uZ2V0KCJyZWdpc3Rlcl9pZCIpID09IGlkZW50CiAgICAgICAgICAgICAgICBhbmQgbm90IGluZm8uZ2V0KCJlcnJvciIpKToKICAgICAgICAgICAgc2VsZi5udW1iZXJpbmdfZXZpZGVuY2VbaWRlbnRdID0geyJpZCI6aWRlbnQsICJzb3VyY2UiOnNvdXJjZSwgInZlcmlmaWVkIjpUcnVlLAogICAgICAgICAgICAgICAgImlkZW50aXR5X3ZlcmlmaWVkIjpUcnVlLCAicmVnaXN0ZXJfaWQiOmlkZW50LCAiY2hlY2tlZF9hdCI6dGltZS50aW1lKCl9CgogICAgQHN0YXRpY21ldGhvZAogICAgZGVmIF9pZGVudGl0eShpZGVudCwgdmVyc2lvbik6CiAgICAgICAgaW5mbyA9IHsiaWQiOmlkZW50LCAia2luZCI6InVua25vd24iLCAiaWRlbnRpdHlfdmVyaWZpZWQiOkZhbHNlLAogICAgICAgICAgICAgICAgImZpcm13YXJlIjpsaXN0KHZlcnNpb25bOjNdKSwgIm1vZGVsX2J5dGVzIjpsaXN0KHZlcnNpb25bMzo1XSl9CiAgICAgICAgaWYgaWRlbnQgPT0gSU1VX0lEOgogICAgICAgICAgICBpZiB2ZXJzaW9uICE9IElNVV9JREVOVElUWToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIklEIDIwMCDouqvku73kuI4gRlQ2IElNVSDkuI3ljLnphY3vvIzmnKrorqTlrprkuLroiLXmnLrmiJYgSU1VIiw0MDkpCiAgICAgICAgICAgIGluZm8udXBkYXRlKGtpbmQ9ImltdSIsIGlkZW50aXR5X3ZlcmlmaWVkPVRydWUpCiAgICAgICAgZWxzZToKICAgICAgICAgICAgaWYgbGVuKHZlcnNpb24pIG5vdCBpbiAoNiw4KSBvciB2ZXJzaW9uWzVdICE9IGlkZW50OgogICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi6K6+5aSH6Lqr5Lu95oiW57yW5Y+36K+75Zue5LiN5LiA6Ie077yM5pyq56Gu6K6k6Ii15py66Lqr5Lu9Iiw0MDkpCiAgICAgICAgICAgIGluZm8udXBkYXRlKGtpbmQ9InNlcnZvIiwgcmVnaXN0ZXJfaWQ9dmVyc2lvbls1XSkKICAgICAgICAgICAgaWYgbGVuKHZlcnNpb24pPT04OmluZm9bJ3NlY29uZGFyeV9pZCddPXZlcnNpb25bN10KICAgICAgICByZXR1cm4gaW5mbwoKICAgIGRlZiBfcHJvYmUoc2VsZiwgbWV0aG9kLCBpZGVudCwgKmFyZ3MpOgogICAgICAgIGJlZm9yZT1zZWxmLmJ1cy5iYWRfY2hlY2tzdW1zCiAgICAgICAgZGlhZ25vc3RpYz1nZXRhdHRyKHNlbGYuYnVzLCJzY2FuXyIrbWV0aG9kLE5vbmUpCiAgICAgICAgdHJ5OnJldHVybiAoZGlhZ25vc3RpYyBvciBnZXRhdHRyKHNlbGYuYnVzLG1ldGhvZCkpKGlkZW50LCphcmdzKQogICAgICAgIGZpbmFsbHk6CiAgICAgICAgICAgIHJlYXNvbnM9c2VsZi5wcm9iZV9jb25mbGljdHMuc2V0ZGVmYXVsdChpZGVudCxbXSkKICAgICAgICAgICAgZGV0YWlsPWdldGF0dHIoc2VsZi5idXMsImxhc3RfcHJvYmUiLE5vbmUpIGlmIGRpYWdub3N0aWMgZWxzZSBOb25lCiAgICAgICAgICAgIGNvZGVzPVtdCiAgICAgICAgICAgIGlmIHNlbGYuYnVzLmJhZF9jaGVja3N1bXM+YmVmb3JlOmNvZGVzLmFwcGVuZCgiY3JjIikKICAgICAgICAgICAgaWYgZGV0YWlsIGFuZCBkZXRhaWwuZ2V0KCJpZCIpPT1pZGVudDoKICAgICAgICAgICAgICAgIGlmIGRldGFpbC5nZXQoInZhbGlkX3JlcGxpZXMiLDApPjE6Y29kZXMuYXBwZW5kKCJtdWx0aSIpCiAgICAgICAgICAgICAgICBpZiBkZXRhaWwuZ2V0KCJpbmNvbnNpc3RlbnQiKTpjb2Rlcy5hcHBlbmQoImlkZW50aXR5IikKICAgICAgICAgICAgICAgIGlmIGRldGFpbC5nZXQoInVuZXhwZWN0ZWQiKTpjb2Rlcy5hcHBlbmQoInJlcGx5IikKICAgICAgICAgICAgZm9yIGNvZGUgaW4gY29kZXM6CiAgICAgICAgICAgICAgICBpZiBjb2RlIG5vdCBpbiByZWFzb25zIGFuZCBsZW4ocmVhc29ucyk8MjpyZWFzb25zLmFwcGVuZChjb2RlKQoKICAgIGRlZiBfY29uZmxpY3Rfcm93KHNlbGYsIGluZm8sIGlkZW50KToKICAgICAgICByZWFzb25zPXNlbGYucHJvYmVfY29uZmxpY3RzLmdldChpZGVudCxbXSkKICAgICAgICBpZiByZWFzb25zOgogICAgICAgICAgICBpZGVudGlmaWVkID0ge2tleTppbmZvW2tleV0gZm9yIGtleSBpbiAoJ2lkJywna2luZCcsJ3JlZ2lzdGVyX2lkJykgaWYga2V5IGluIGluZm99CiAgICAgICAgICAgIGluZm8uY2xlYXIoKQogICAgICAgICAgICBpbmZvLnVwZGF0ZShpZD1pZGVudCxraW5kPSJ1bmtub3duIiwqKntrOnYgZm9yIGssdiBpbiBpZGVudGlmaWVkLml0ZW1zKCkgaWYgayBub3QgaW4gKCdpZCcsJ2tpbmQnKX0pCiAgICAgICAgICAgIGluZm9bJ2tpbmQnXSA9IGlkZW50aWZpZWQuZ2V0KCdraW5kJywndW5rbm93bicpCiAgICAgICAgICAgIGluZm8udXBkYXRlKGlkZW50aXR5X3ZlcmlmaWVkPUZhbHNlLHN1c3BlY3RlZF9kdXBsaWNhdGU9VHJ1ZSwKICAgICAgICAgICAgICAgIGNvbmZsaWN0X3JlYXNvbnM9bGlzdChkaWN0LmZyb21rZXlzKHJlYXNvbnMpKVs6Ml0sZXJyb3I9ZiJJRCB7aWRlbnR9IOeWkeS8vOWGsueqgSIpCiAgICAgICAgcmV0dXJuIGluZm8KCiAgICBkZWYgX3JlYWRfZGV2aWNlX2luZm8oc2VsZiwgaWRlbnQsIGRpYWdub3N0aWNzPUZhbHNlKToKICAgICAgICByZWFkPShsYW1iZGEgYWRkcmVzcyx3aWR0aDpzZWxmLl9wcm9iZSgicmVhZCIsaWRlbnQsYWRkcmVzcyx3aWR0aCkpIGlmIGRpYWdub3N0aWNzIGVsc2UgKGxhbWJkYSBhZGRyZXNzLHdpZHRoOnNlbGYuYnVzLnJlYWQoaWRlbnQsYWRkcmVzcyx3aWR0aCkpCiAgICAgICAgcmF3PXJlYWQoMCw1IGlmIGlkZW50PT1JTVVfSUQgZWxzZSA2KQogICAgICAgIGlmIGRpYWdub3N0aWNzIGFuZCByZWFkKDAsbGVuKHJhdykpIT1yYXc6CiAgICAgICAgICAgIHNlbGYucHJvYmVfY29uZmxpY3RzLnNldGRlZmF1bHQoaWRlbnQsW10pLmFwcGVuZCgiaWRlbnRpdHkiKQogICAgICAgIGluZm89c2VsZi5faWRlbnRpdHkoaWRlbnQscmF3KQogICAgICAgIGlmIGlkZW50IT1JTVVfSUQ6CiAgICAgICAgICAgIGluZm9bInRvcnF1ZV9vbiJdPXJlYWQoVE9SUVVFX0FERFJFU1MsMSlbMF0hPTAKICAgICAgICAgICAgaW5mb1siaWRlbnRpdHlfdmVyaWZpZWQiXT1UcnVlCiAgICAgICAgcmV0dXJuIHNlbGYuX2NvbmZsaWN0X3JvdyhpbmZvLGlkZW50KSBpZiBkaWFnbm9zdGljcyBlbHNlIGluZm8KCiAgICBkZWYgc2NhbihzZWxmKToKICAgICAgICAiIiJTdGFydCBhIHJlYWQtb25seSBqb2I7IG9uZSBib3VuZGVkIFVBUlQgdHJhbnNhY3Rpb24gcGVyIGV2ZW50LWxvb3AgdGljay4iIiIKICAgICAgICBpZiBzZWxmLnNjYW5fcnVubmluZzoKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5omr5o+P5q2j5Zyo6L+b6KGM77yM6K+35YWI5YGc5q2i5b2T5YmN5omr5o+PIiw0MDkpCiAgICAgICAgc2VsZi5jaGFpbiA9IHNlbGYucmVjZWlwdCA9IE5vbmUKICAgICAgICBzZWxmLnNlcnZvX3Jvd3MgPSBbXQogICAgICAgIHNlbGYuc2Nhbl9wcm9ncmVzcyA9IGJsYW5rX3NjYW4oc2VsZi5zY2FuX3Byb2dyZXNzWyJnZW5lcmF0aW9uIl0rMSkKICAgICAgICBzZWxmLnNjYW5fcHJvZ3Jlc3MudXBkYXRlKHN0YXRlPSJydW5uaW5nIixydW5uaW5nPVRydWUsY3VycmVudF9pZD1TQ0FOX1NUQVJUX0lELAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgaW52YWxpZGF0aW9uX3JlYXNvbj0i5omr5o+P5bCa5pyq5a6M5oiQIikKICAgICAgICBzZWxmLnNjYW5fcGhhc2UsIHNlbGYuc2Nhbl9yb3cgPSAicGluZyIsIE5vbmUKICAgICAgICBzZWxmLnNjYW5faWRlbnRpdHlfcmF3PU5vbmUKICAgICAgICBzZWxmLnByb2JlX2NvbmZsaWN0cz17fQogICAgICAgIHNlbGYucG9zaXRpb25fZmFpbGVkLmNsZWFyKCkKICAgICAgICBzZWxmLnBvc2l0aW9uX2luZGV4PTAKICAgICAgICBzZWxmLnBvc2l0aW9uX2R1ZT0wLjAKICAgICAgICByZXR1cm4gZGljdChzZWxmLnNjYW5fcHJvZ3Jlc3MpCgogICAgZGVmIHN0b3Bfc2NhbihzZWxmLCBlcnJvcj0iIik6CiAgICAgICAgaWYgc2VsZi5zY2FuX3J1bm5pbmc6CiAgICAgICAgICAgIHNlbGYuc2Nhbl9wcm9ncmVzcy51cGRhdGUoc3RhdGU9ImNhbmNlbGxlZCIscnVubmluZz1GYWxzZSxjYW5jZWxsZWQ9VHJ1ZSwKICAgICAgICAgICAgICAgIGNvbXBsZXRlZD1GYWxzZSxlcnJvcj1lcnJvcixyZXF1aXJlc19yZXNjYW49VHJ1ZSwKICAgICAgICAgICAgICAgIGludmFsaWRhdGlvbl9yZWFzb249ZXJyb3Igb3IgIuaJq+aPj+W3suWBnOatou+8jOacquaJq+WujOeahCBJRCDlsJrmnKrmo4DmtYsiKQogICAgICAgICAgICBpZiBzZWxmLnNjYW5fcm93IGlzIG5vdCBOb25lIGFuZCBub3Qgc2VsZi5zY2FuX3Jvdy5nZXQoImlkZW50aXR5X3ZlcmlmaWVkIik6CiAgICAgICAgICAgICAgICBzZWxmLnNjYW5fcm93LnNldGRlZmF1bHQoImVycm9yIiwi5omr5o+P5bey5YGc5q2i77yM6K6+5aSH6Lqr5Lu95bCa5pyq5a6M5oiQ56Gu6K6kIikKICAgICAgICAgICAgc2VsZi5zY2FuX3BoYXNlID0gc2VsZi5zY2FuX3JvdyA9IE5vbmUKICAgICAgICByZXR1cm4gZGljdChzZWxmLnNjYW5fcHJvZ3Jlc3MpCgogICAgZGVmIF9maW5pc2hfc2Nhbl9pZChzZWxmKToKICAgICAgICBwcm9ncmVzcyA9IHNlbGYuc2Nhbl9wcm9ncmVzcwogICAgICAgIHByb2dyZXNzWyJzY2FubmVkIl0gKz0gMQogICAgICAgIHByb2dyZXNzWyJsYXN0X2NvbXBsZXRlZF9pZCJdID0gcHJvZ3Jlc3NbImN1cnJlbnRfaWQiXQogICAgICAgIHByb2dyZXNzWyJmb3VuZCJdID0gbGVuKHNlbGYuc2Vydm9fcm93cykKICAgICAgICBwcm9ncmVzc1siY29uZmxpY3RfaWRzIl0gPSBzb3J0ZWQoclsiaWQiXSBmb3IgciBpbiBzZWxmLnNlcnZvX3Jvd3MgaWYgci5nZXQoInN1c3BlY3RlZF9kdXBsaWNhdGUiKSkKICAgICAgICBwcm9ncmVzc1sic2Vydm9fY291bnQiXSA9IHN1bShyLmdldCgia2luZCIpPT0ic2Vydm8iIGFuZCByLmdldCgiaWRlbnRpdHlfdmVyaWZpZWQiKSBpcyBUcnVlCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgYW5kIG5vdCByLmdldCgiZXJyb3IiKSBmb3IgciBpbiBzZWxmLnNlcnZvX3Jvd3MpCiAgICAgICAgcHJvZ3Jlc3NbImltdV9jb3VudCJdID0gc3VtKHIuZ2V0KCJraW5kIik9PSJpbXUiIGFuZCByLmdldCgiaWRlbnRpdHlfdmVyaWZpZWQiKSBpcyBUcnVlCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIGFuZCBub3Qgci5nZXQoImVycm9yIikgZm9yIHIgaW4gc2VsZi5zZXJ2b19yb3dzKQogICAgICAgIHNlbGYuc2Nhbl9yb3cgPSBOb25lCiAgICAgICAgc2VsZi5zY2FuX2lkZW50aXR5X3JhdyA9IE5vbmUKICAgICAgICBpZiBwcm9ncmVzc1siY3VycmVudF9pZCJdID09IFNDQU5fRU5EX0lEOgogICAgICAgICAgICBwcm9ncmVzcy51cGRhdGUoc3RhdGU9ImNvbXBsZXRlZCIscnVubmluZz1GYWxzZSxjb21wbGV0ZWQ9VHJ1ZSxjYW5jZWxsZWQ9RmFsc2UsCiAgICAgICAgICAgICAgICAgICAgICAgICAgICByZXF1aXJlc19yZXNjYW49Ym9vbChwcm9ncmVzc1siY29uZmxpY3RfaWRzIl0gb3IgcHJvZ3Jlc3NbImVycm9yIl0pLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgaW52YWxpZGF0aW9uX3JlYXNvbj0i55aR5Ly857yW5Y+3L+mAmuS/oeWGsueqge+8jOivt+aguOWvue+8m+aXoOaPkOekuuS5n+S4jeiDveivgeaYjuWUr+S4gCIgaWYgcHJvZ3Jlc3NbImNvbmZsaWN0X2lkcyJdIG9yIHByb2dyZXNzWyJlcnJvciJdIGVsc2UgIiIpCiAgICAgICAgICAgIHNlbGYuc2Nhbl9waGFzZSA9IE5vbmUKICAgICAgICBlbHNlOgogICAgICAgICAgICBwcm9ncmVzc1siY3VycmVudF9pZCJdICs9IDEKICAgICAgICAgICAgc2VsZi5zY2FuX3BoYXNlID0gInBpbmciCgogICAgZGVmIF9zY2FuX3N0ZXAoc2VsZik6CiAgICAgICAgaWRlbnQ9c2VsZi5zY2FuX3Byb2dyZXNzWyJjdXJyZW50X2lkIl0KICAgICAgICB0cnk6CiAgICAgICAgICAgIGlmIHNlbGYuc2Nhbl9waGFzZT09InBpbmciOgogICAgICAgICAgICAgICAgc2VsZi5wcm9iZV9jb25mbGljdHNbaWRlbnRdPVtdCiAgICAgICAgICAgICAgICB0cnk6c2VsZi5fcHJvYmUoInBpbmciLGlkZW50KQogICAgICAgICAgICAgICAgZXhjZXB0IEJ1c1RpbWVvdXQ6CiAgICAgICAgICAgICAgICAgICAgaWYgc2VsZi5wcm9iZV9jb25mbGljdHNbaWRlbnRdOgogICAgICAgICAgICAgICAgICAgICAgICBzZWxmLnNjYW5fcHJvZ3Jlc3NbJ2Vycm9yJ109ZiLmjqLmtYsgSUQge2lkZW50fSDml7bpgJrkv6HlvILluLjvvIzmnKrnoa7orqTor6XlnLDlnYDmnInorr7lpIciCiAgICAgICAgICAgICAgICAgICAgc2VsZi5fZmluaXNoX3NjYW5faWQoKTtyZXR1cm4KICAgICAgICAgICAgICAgIHNlbGYuc2Nhbl9yb3c9eyJpZCI6aWRlbnQsImtpbmQiOiJ1bmtub3duIiwiaWRlbnRpdHlfdmVyaWZpZWQiOkZhbHNlfQogICAgICAgICAgICAgICAgc2VsZi5zZXJ2b19yb3dzLmFwcGVuZChzZWxmLnNjYW5fcm93KQogICAgICAgICAgICAgICAgc2VsZi5zY2FuX3Byb2dyZXNzWyJmb3VuZCJdPWxlbihzZWxmLnNlcnZvX3Jvd3MpCiAgICAgICAgICAgICAgICBpZiBzZWxmLnByb2JlX2NvbmZsaWN0c1tpZGVudF06CiAgICAgICAgICAgICAgICAgICAgc2VsZi5fY29uZmxpY3Rfcm93KHNlbGYuc2Nhbl9yb3csaWRlbnQpO3NlbGYuX2ZpbmlzaF9zY2FuX2lkKCk7cmV0dXJuCiAgICAgICAgICAgICAgICBzZWxmLnNjYW5fcGhhc2U9ImlkZW50aXR5IgogICAgICAgICAgICBlbGlmIHNlbGYuc2Nhbl9waGFzZT09ImlkZW50aXR5IjoKICAgICAgICAgICAgICAgIHJhdz1zZWxmLl9wcm9iZSgicmVhZCIsaWRlbnQsMCw1IGlmIGlkZW50PT1JTVVfSUQgZWxzZSA4KQogICAgICAgICAgICAgICAgc2VsZi5zY2FuX3Jvdy51cGRhdGUoc2VsZi5faWRlbnRpdHkoaWRlbnQscmF3KSkKICAgICAgICAgICAgICAgIHNlbGYuc2Nhbl9yb3dbImlkZW50aXR5X3ZlcmlmaWVkIl09RmFsc2UKICAgICAgICAgICAgICAgIHNlbGYuc2Nhbl9pZGVudGl0eV9yYXc9cmF3CiAgICAgICAgICAgICAgICBzZWxmLnNjYW5fcGhhc2U9ImlkZW50aXR5LWNvbmZpcm0iCiAgICAgICAgICAgIGVsaWYgc2VsZi5zY2FuX3BoYXNlPT0iaWRlbnRpdHktY29uZmlybSI6CiAgICAgICAgICAgICAgICByYXc9c2VsZi5fcHJvYmUoInJlYWQiLGlkZW50LDAsbGVuKHNlbGYuc2Nhbl9pZGVudGl0eV9yYXcpKQogICAgICAgICAgICAgICAgaWYgcmF3IT1zZWxmLnNjYW5faWRlbnRpdHlfcmF3OnNlbGYucHJvYmVfY29uZmxpY3RzLnNldGRlZmF1bHQoaWRlbnQsW10pLmFwcGVuZCgiaWRlbnRpdHkiKQogICAgICAgICAgICAgICAgaWYgaWRlbnQ9PUlNVV9JRDoKICAgICAgICAgICAgICAgICAgICBzZWxmLnNjYW5fcm93WyJpZGVudGl0eV92ZXJpZmllZCJdPW5vdCBzZWxmLnByb2JlX2NvbmZsaWN0cy5nZXQoaWRlbnQpCiAgICAgICAgICAgICAgICAgICAgc2VsZi5fY29uZmxpY3Rfcm93KHNlbGYuc2Nhbl9yb3csaWRlbnQpO3NlbGYuX2ZpbmlzaF9zY2FuX2lkKCkKICAgICAgICAgICAgICAgIGVsc2U6c2VsZi5zY2FuX3BoYXNlPSJ0b3JxdWUiCiAgICAgICAgICAgIGVsaWYgc2VsZi5zY2FuX3BoYXNlPT0idG9ycXVlIjoKICAgICAgICAgICAgICAgIHNlbGYuc2Nhbl9yb3dbInRvcnF1ZV9vbiJdPXNlbGYuX3Byb2JlKCJyZWFkIixpZGVudCxUT1JRVUVfQUREUkVTUywxKVswXSE9MAogICAgICAgICAgICAgICAgc2VsZi5zY2FuX3Jvd1siaWRlbnRpdHlfdmVyaWZpZWQiXT1UcnVlCiAgICAgICAgICAgICAgICBzZWxmLl9jb25mbGljdF9yb3coc2VsZi5zY2FuX3JvdyxpZGVudCkKICAgICAgICAgICAgICAgIHNlbGYuX3JlbWVtYmVyX251bWJlcmVkKHNlbGYuc2Nhbl9yb3csInNjYW5faWRlbnRpdHkiKQogICAgICAgICAgICAgICAgaWYgc2VsZi5zY2FuX3Jvdy5nZXQoJ2lkZW50aXR5X3ZlcmlmaWVkJyk6c2VsZi5zY2FuX3BoYXNlPSdwb3NpdGlvbicKICAgICAgICAgICAgICAgIGVsc2U6c2VsZi5fZmluaXNoX3NjYW5faWQoKQogICAgICAgICAgICBlbGlmIHNlbGYuc2Nhbl9waGFzZT09J3Bvc2l0aW9uJzoKICAgICAgICAgICAgICAgIHNlbGYuX3JlYWRfcG9zaXRpb24oc2VsZi5zY2FuX3JvdykKICAgICAgICAgICAgICAgIHNlbGYuX2ZpbmlzaF9zY2FuX2lkKCkKICAgICAgICBleGNlcHQgTWFpbnRlbmFuY2VFcnJvciBhcyBwcm9ibGVtOgogICAgICAgICAgICBpZiBzZWxmLnNjYW5fcm93IGlzIE5vbmU6CiAgICAgICAgICAgICAgICBzZWxmLnNjYW5fcm93PXsiaWQiOmlkZW50LCJraW5kIjoidW5rbm93biIsImlkZW50aXR5X3ZlcmlmaWVkIjpGYWxzZX0KICAgICAgICAgICAgICAgIHNlbGYuc2Vydm9fcm93cy5hcHBlbmQoc2VsZi5zY2FuX3JvdykKICAgICAgICAgICAgaWYgaXNpbnN0YW5jZShwcm9ibGVtLEJ1c1RpbWVvdXQpIG9yIHNlbGYuc2Nhbl9waGFzZSBpbiAoImlkZW50aXR5IiwiaWRlbnRpdHktY29uZmlybSIpOgogICAgICAgICAgICAgICAgc2VsZi5wcm9iZV9jb25mbGljdHMuc2V0ZGVmYXVsdChpZGVudCxbXSkuYXBwZW5kKCJyZXBseSIpCiAgICAgICAgICAgIHNlbGYuc2Nhbl9yb3cudXBkYXRlKGlkZW50aXR5X3ZlcmlmaWVkPUZhbHNlLGVycm9yPXN0cihwcm9ibGVtKVs6ODBdKQogICAgICAgICAgICBzZWxmLl9jb25mbGljdF9yb3coc2VsZi5zY2FuX3JvdyxpZGVudCkKICAgICAgICAgICAgc2VsZi5fZmluaXNoX3NjYW5faWQoKQogICAgICAgIGV4Y2VwdCBFeGNlcHRpb24gYXMgcHJvYmxlbToKICAgICAgICAgICAgc2VsZi5zY2FuX3Byb2dyZXNzLnVwZGF0ZShzdGF0ZT0iZXJyb3IiLHJ1bm5pbmc9RmFsc2UsY29tcGxldGVkPUZhbHNlLGNhbmNlbGxlZD1GYWxzZSwKICAgICAgICAgICAgICAgIGVycm9yPSLkuLLlj6Pmiavmj4/lt7LlgZzmraLvvJoiK3N0cihwcm9ibGVtKSxyZXF1aXJlc19yZXNjYW49VHJ1ZSwKICAgICAgICAgICAgICAgIGludmFsaWRhdGlvbl9yZWFzb249IuaJq+aPj+mAmuS/oeWksei0pe+8jOivt+ajgOafpeS4suWPo+WSjOaOpee6v+WQjumHjeaWsOaJq+aPjyIpCiAgICAgICAgICAgIGlmIHNlbGYuc2Nhbl9yb3cgaXMgbm90IE5vbmU6c2VsZi5zY2FuX3Jvdy51cGRhdGUoaWRlbnRpdHlfdmVyaWZpZWQ9RmFsc2UsZXJyb3I9c2VsZi5zY2FuX3Byb2dyZXNzWyJlcnJvciJdKQogICAgICAgICAgICBzZWxmLnNjYW5fcGhhc2U9c2VsZi5zY2FuX3Jvdz1Ob25lCgogICAgZGVmIF9yZWFkX3Bvc2l0aW9uKHNlbGYsIHJvdyk6CiAgICAgICAgaWRlbnQ9cm93WydpZCddO3Jvd1sncG9zaXRpb25fcmF3J109Tm9uZQogICAgICAgIGJlZm9yZT1zZWxmLmJ1cy5iYWRfY2hlY2tzdW1zCiAgICAgICAgZGlhZ25vc3RpYz1nZXRhdHRyKHNlbGYuYnVzLCdzY2FuX3JlYWQnLE5vbmUpCiAgICAgICAgdHJ5OgogICAgICAgICAgICByYXc9c3RydWN0LnVucGFjaygnPEgnLChkaWFnbm9zdGljIG9yIHNlbGYuYnVzLnJlYWQpKGlkZW50LDU2LDIpKVswXQogICAgICAgICAgICBkZXRhaWw9Z2V0YXR0cihzZWxmLmJ1cywnbGFzdF9wcm9iZScsTm9uZSkgaWYgZGlhZ25vc3RpYyBlbHNlIE5vbmUKICAgICAgICAgICAgaWYgKHNlbGYuYnVzLmJhZF9jaGVja3N1bXMhPWJlZm9yZSBvciBkZXRhaWwgYW5kCiAgICAgICAgICAgICAgICAgICAgKGRldGFpbC5nZXQoJ3ZhbGlkX3JlcGxpZXMnKSE9MSBvciBkZXRhaWwuZ2V0KCdpbmNvbnNpc3RlbnQnKSBvciBkZXRhaWwuZ2V0KCd1bmV4cGVjdGVkJykpKToKICAgICAgICAgICAgICAgIHJhaXNlIFZhbHVlRXJyb3IoJ3Bvc2l0aW9uIHJlcGx5IGludmFsaWQnKQogICAgICAgICAgICByb3dbJ3Bvc2l0aW9uX3JhdyddPXJhdztyb3cucG9wKCdwb3NpdGlvbl9lcnJvcicsTm9uZSk7c2VsZi5wb3NpdGlvbl9mYWlsZWQuZGlzY2FyZChpZGVudCkKICAgICAgICBleGNlcHQgKE1haW50ZW5hbmNlRXJyb3IsT1NFcnJvcixWYWx1ZUVycm9yLHN0cnVjdC5lcnJvcik6CiAgICAgICAgICAgIHJvd1sncG9zaXRpb25fZXJyb3InXT0n6K+75Y+W5aSx6LSlJztzZWxmLnBvc2l0aW9uX2ZhaWxlZC5hZGQoaWRlbnQpCgogICAgZGVmIF9zYW1wbGVfcG9zaXRpb24oc2VsZiwgbm93KToKICAgICAgICBpZiBub3c8c2VsZi5wb3NpdGlvbl9kdWU6cmV0dXJuCiAgICAgICAgZHVlPXNlbGYucG9zaXRpb25fZHVlIG9yIG5vdwogICAgICAgIHNlbGYucG9zaXRpb25fZHVlPWR1ZSsoaW50KG1heCgwLG5vdy1kdWUpLy4wMikrMSkqLjAyCiAgICAgICAgcm93cz1bciBmb3IgciBpbiBzZWxmLnNlcnZvX3Jvd3MgaWYgci5nZXQoJ2tpbmQnKT09J3NlcnZvJyBhbmQgci5nZXQoJ2lkZW50aXR5X3ZlcmlmaWVkJykgaXMgVHJ1ZQogICAgICAgICAgICAgIGFuZCByLmdldCgnaWQnKSE9SU1VX0lEIGFuZCByLmdldCgncmVnaXN0ZXJfaWQnKT09ci5nZXQoJ2lkJykgYW5kIG5vdCByLmdldCgnZXJyb3InKQogICAgICAgICAgICAgIGFuZCBub3Qgci5nZXQoJ3N1c3BlY3RlZF9kdXBsaWNhdGUnKV0KICAgICAgICBpZiBub3Qgcm93czpyZXR1cm4KICAgICAgICBpZHM9W3JbJ2lkJ10gZm9yIHIgaW4gcm93c10KICAgICAgICB0cnk6CiAgICAgICAgICAgIHZhbHVlcz17aTpzdHJ1Y3QudW5wYWNrKCc8SCcsdilbMF0gZm9yIGksdiBpbiBzZWxmLmJ1cy5zeW5jX3JlYWQoaWRzKS5pdGVtcygpfQogICAgICAgIGV4Y2VwdCAoTWFpbnRlbmFuY2VFcnJvcixPU0Vycm9yLFZhbHVlRXJyb3Isc3RydWN0LmVycm9yKSBhcyBwcm9ibGVtOgogICAgICAgICAgICB2YWx1ZXM9Z2V0YXR0cihwcm9ibGVtLCdkZXRhaWwnLHt9KS5nZXQoJ3Bvc2l0aW9ucycse30pCiAgICAgICAgZm9yIHJvdyBpbiByb3dzOgogICAgICAgICAgICBpZGVudD1yb3dbJ2lkJ10KICAgICAgICAgICAgaWYgaWRlbnQgaW4gdmFsdWVzOgogICAgICAgICAgICAgICAgcm93Wydwb3NpdGlvbl9yYXcnXT12YWx1ZXNbaWRlbnRdO3Jvdy5wb3AoJ3Bvc2l0aW9uX2Vycm9yJyxOb25lKTtzZWxmLnBvc2l0aW9uX2ZhaWxlZC5kaXNjYXJkKGlkZW50KQogICAgICAgICAgICBlbHNlOgogICAgICAgICAgICAgICAgcm93LnVwZGF0ZShwb3NpdGlvbl9yYXc9Tm9uZSxwb3NpdGlvbl9lcnJvcj0n6K+75Y+W5aSx6LSlJyk7c2VsZi5wb3NpdGlvbl9mYWlsZWQuYWRkKGlkZW50KQogICAgICAgIGZpbmlzaGVkPXNlbGYuY2xvY2soKQogICAgICAgIGlmIHNlbGYucG9zaXRpb25fZHVlPD1maW5pc2hlZDpzZWxmLnBvc2l0aW9uX2R1ZSs9KGludCgoZmluaXNoZWQtc2VsZi5wb3NpdGlvbl9kdWUpLy4wMikrMSkqLjAyCgogICAgZGVmIF9zY2FuX2Zvcl93cml0ZShzZWxmLCBkaWFnbm9zdGljcz1GYWxzZSk6CiAgICAgICAgIiIiRnJlc2ggMC4uMjUzIGNoZWNrOyBuZXZlciBib3Jyb3cgdGhlIHB1YmxpYyBzY2FuIG9yIGhpc3RvcnkuIiIiCiAgICAgICAgcm93cz1bXQogICAgICAgIGZvciBpZGVudCBpbiByYW5nZSgyNTQpOgogICAgICAgICAgICBpZiBkaWFnbm9zdGljczpzZWxmLnByb2JlX2NvbmZsaWN0c1tpZGVudF09W10KICAgICAgICAgICAgdHJ5OgogICAgICAgICAgICAgICAgaWYgZGlhZ25vc3RpY3M6c2VsZi5fcHJvYmUoInBpbmciLGlkZW50KQogICAgICAgICAgICAgICAgZWxzZTpzZWxmLmJ1cy5waW5nKGlkZW50KQogICAgICAgICAgICBleGNlcHQgQnVzVGltZW91dDoKICAgICAgICAgICAgICAgIGlmIGRpYWdub3N0aWNzIGFuZCBzZWxmLnByb2JlX2NvbmZsaWN0cy5nZXQoaWRlbnQpOgogICAgICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZiLmjqLmtYsgSUQge2lkZW50fSDml7bpgJrkv6HlvILluLjvvIzmnKrnoa7orqTorr7lpIfvvJvmnKrmiafooYznu7TmiqTlhpnlhaUiLDQwOSkKICAgICAgICAgICAgICAgIGNvbnRpbnVlCiAgICAgICAgICAgIGV4Y2VwdCBNYWludGVuYW5jZUVycm9yIGFzIHByb2JsZW06CiAgICAgICAgICAgICAgICBpbmZvPXsiaWQiOmlkZW50LCJraW5kIjoidW5rbm93biIsImlkZW50aXR5X3ZlcmlmaWVkIjpGYWxzZSwiZXJyb3IiOnN0cihwcm9ibGVtKX0KICAgICAgICAgICAgICAgIHJvd3MuYXBwZW5kKHNlbGYuX2NvbmZsaWN0X3JvdyhpbmZvLGlkZW50KSBpZiBkaWFnbm9zdGljcyBlbHNlIGluZm8pO2NvbnRpbnVlCiAgICAgICAgICAgIHRyeTppbmZvPXNlbGYuX3JlYWRfZGV2aWNlX2luZm8oaWRlbnQsZGlhZ25vc3RpY3MpCiAgICAgICAgICAgIGV4Y2VwdCBNYWludGVuYW5jZUVycm9yIGFzIHByb2JsZW06CiAgICAgICAgICAgICAgICBpbmZvPXsiaWQiOmlkZW50LCJraW5kIjoidW5rbm93biIsImlkZW50aXR5X3ZlcmlmaWVkIjpGYWxzZSwiZXJyb3IiOnN0cihwcm9ibGVtKX0KICAgICAgICAgICAgICAgIGlmIGRpYWdub3N0aWNzOnNlbGYucHJvYmVfY29uZmxpY3RzLnNldGRlZmF1bHQoaWRlbnQsW10pLmFwcGVuZCgicmVwbHkiKQogICAgICAgICAgICByb3dzLmFwcGVuZChzZWxmLl9jb25mbGljdF9yb3coaW5mbyxpZGVudCkgaWYgZGlhZ25vc3RpY3MgZWxzZSBpbmZvKQogICAgICAgIHJldHVybiByb3dzCgogICAgQHN0YXRpY21ldGhvZAogICAgZGVmIF9obHNfcHJvZmlsZShpbmZvKToKICAgICAgICBmdz1pbmZvLmdldCgiZmlybXdhcmUiLFtdKTttb2RlbD1pbmZvLmdldCgibW9kZWxfYnl0ZXMiLFtdKQogICAgICAgIHJldHVybiBsZW4oZncpPT0zIGFuZCBmd1swXT09MyBhbmQgNDA8PWZ3WzFdPD01OSBhbmQgZndbMl09PTAgYW5kIGxlbihtb2RlbCk9PTIgYW5kIG1vZGVsWzBdPT0xMAoKICAgIGRlZiBfY2hhaW5fd3JpdGVfY2FuZGlkYXRlKHNlbGYsIHJvd3MsIG9sZCwgbmV3KToKICAgICAgICBvY2N1cGllZD1bclsiaWQiXSBmb3IgciBpbiByb3dzIGlmIHJbImlkIl09PW5ldyBhbmQgbmV3IT1vbGRdCiAgICAgICAgaWYgb2NjdXBpZWQ6cmFpc2UgTWFpbnRlbmFuY2VFcnJvcihmIuebruaghyBJRCB7bmV3fSDlt7LmnInlm57lupTvvIzmnKrmiafooYznu7TmiqTlhpnlhaUiLDQwOSkKICAgICAgICBmb3IgaW5mbyBpbiByb3dzOgogICAgICAgICAgICBpZGVudD1pbmZvWyJpZCJdCiAgICAgICAgICAgIGlmIGluZm8uZ2V0KCJzdXNwZWN0ZWRfZHVwbGljYXRlIik6CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKGYiSUQge2lkZW50fSDnlpHkvLzph43lpI0v6YCa5L+h5Yay56qB77yM6K+35Y+q5o6l5Y2V6aKX5qC45a+577yb5pyq5omn6KGM57u05oqk5YaZ5YWlIiw0MDkpCiAgICAgICAgICAgIGlmIGluZm8uZ2V0KCJlcnJvciIpIG9yIG5vdCBpbmZvLmdldCgiaWRlbnRpdHlfdmVyaWZpZWQiKToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZiJJRCB7aWRlbnR9IOi6q+S7veaIluWbnuW6lOacquehruiupO+8jOacquaJp+ihjOe7tOaKpOWGmeWFpSIsNDA5KQogICAgICAgICAgICBpZiBpbmZvLmdldCgia2luZCIpPT0iaW11IiBhbmQgaWRlbnQ9PUlNVV9JRDpjb250aW51ZQogICAgICAgICAgICBpZiBpbmZvLmdldCgia2luZCIpIT0ic2Vydm8iIG9yIGluZm8uZ2V0KCJyZWdpc3Rlcl9pZCIpIT1pZGVudCBvciBub3Qgc2VsZi5faGxzX3Byb2ZpbGUoaW5mbyk6CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKGYiSUQge2lkZW50fSDnmoTlia8gSUQg5Y2P6K6u5pyq56Gu6K6k77yM6K+35Y2V6aKX5qOA5p+lIiw0MDkpCiAgICAgICAgICAgIGluZm9bInNlY29uZGFyeV9pZCJdPXNlbGYuX3Byb2JlKCdyZWFkJyxpZGVudCw3LDEpWzBdCiAgICAgICAgICAgIHNlY29uZGFyeT1pbmZvWyJzZWNvbmRhcnlfaWQiXQogICAgICAgICAgICBpZiBzZWxmLnByb2JlX2NvbmZsaWN0cy5nZXQoaWRlbnQpIG9yIG5vdCAwPD1zZWNvbmRhcnk8PTI1MyBvciAoaWRlbnQhPW9sZCBhbmQgc2Vjb25kYXJ5IGluIChvbGQsbmV3KSBhbmQgc2Vjb25kYXJ5IT1pZGVudCk6CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKGYiSUQge2lkZW50fSDnmoTlia8gSUQge3NlY29uZGFyeX0g5LiO5pys5qyh5YaZ5YWl5Zyw5Z2A5Yay56qB5oiW5Zue5bqU5byC5bi477yM6K+35Y2V6aKX5qOA5p+lIiw0MDkpCiAgICAgICAgY2FuZGlkYXRlPW5leHQoKHIgZm9yIHIgaW4gcm93cyBpZiByWyJpZCJdPT1vbGQgYW5kIHIuZ2V0KCJraW5kIik9PSJzZXJ2byIpLE5vbmUpCiAgICAgICAgaWYgY2FuZGlkYXRlIGlzIE5vbmU6cmFpc2UgTWFpbnRlbmFuY2VFcnJvcihmJ+acquWPkeeOsOacieaViOeahOaJgOmAieiIteacuiBJRCB7b2xkfe+8jOacquaJp+ihjOe7tOaKpOWGmeWFpScsNDA5KQogICAgICAgIHJldHVybiBjYW5kaWRhdGUKCiAgICBkZWYgX2NlbnRlcl9jaGFpbl9jYW5kaWRhdGUoc2VsZiwgc2VsZWN0ZWQsIG9wZXJhdGlvbj0n5Lit5L2N5qCh5YeGJyk6CiAgICAgICAgcD1zZWxmLnNjYW5fcHJvZ3Jlc3MKICAgICAgICByb3dzPXNlbGYuc2Vydm9fcm93cwogICAgICAgIGlmIG5vdCAoc2VsZi5tb2RlPT0nbnVtYmVyaW5nJyBhbmQgcC5nZXQoJ3N0YXRlJyk9PSdjb21wbGV0ZWQnIGFuZCBwLmdldCgnY29tcGxldGVkJykgaXMgVHJ1ZQogICAgICAgICAgICAgICAgYW5kIHAuZ2V0KCdydW5uaW5nJykgaXMgRmFsc2UgYW5kIHAuZ2V0KCdyZXF1aXJlc19yZXNjYW4nKSBpcyBGYWxzZSBhbmQgcC5nZXQoJ2dlbmVyYXRpb24nLDApPjAKICAgICAgICAgICAgICAgIGFuZCBwLmdldCgnc2Nhbm5lZCcpPT1wLmdldCgndG90YWwnKT09MjUwIGFuZCBub3QgcC5nZXQoJ2Vycm9yJykgYW5kIG5vdCBwLmdldCgnY29uZmxpY3RfaWRzJykKICAgICAgICAgICAgICAgIGFuZCBsZW4ocm93cyk9PXAuZ2V0KCdmb3VuZCcpIGFuZCBsZW4oe3IuZ2V0KCdpZCcpIGZvciByIGluIHJvd3N9KT09bGVuKHJvd3MpKToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcign6K+35YWI5a6M5oiQ5pyJ5pWI5omr5o+PJyw0MDkpCiAgICAgICAgY2FuZGlkYXRlPW5leHQoKHIgZm9yIHIgaW4gcm93cyBpZiByWydpZCddPT1zZWxlY3RlZCBhbmQgci5nZXQoJ2tpbmQnKT09J3NlcnZvJyksTm9uZSkKICAgICAgICBpZiBjYW5kaWRhdGUgaXMgTm9uZTpyYWlzZSBNYWludGVuYW5jZUVycm9yKGYn5pyq5Y+R546w5pyJ5pWI55qE5omA6YCJ6Ii15py6IElEIHtzZWxlY3RlZH3vvIx7b3BlcmF0aW9ufeacquaJp+ihjCcsNDA5KQogICAgICAgIGZvciBpbmZvIGluIHJvd3M6CiAgICAgICAgICAgIGlkZW50PWluZm9bJ2lkJ10KICAgICAgICAgICAgaWYgaW5mby5nZXQoJ2tpbmQnKT09J2ltdScgYW5kIGlkZW50PT1JTVVfSUQgYW5kIGluZm8uZ2V0KCdpZGVudGl0eV92ZXJpZmllZCcpIGFuZCBub3QgaW5mby5nZXQoJ2Vycm9yJyk6Y29udGludWUKICAgICAgICAgICAgc2Vjb25kYXJ5PWluZm8uZ2V0KCdzZWNvbmRhcnlfaWQnKQogICAgICAgICAgICBpZiAoaW5mby5nZXQoJ3N1c3BlY3RlZF9kdXBsaWNhdGUnKSBvciBpbmZvLmdldCgnZXJyb3InKSBvciBub3QgaW5mby5nZXQoJ2lkZW50aXR5X3ZlcmlmaWVkJykKICAgICAgICAgICAgICAgICAgICBvciBpbmZvLmdldCgncmVnaXN0ZXJfaWQnKSE9aWRlbnQgb3Igbm90IHNlbGYuX2hsc19wcm9maWxlKGluZm8pCiAgICAgICAgICAgICAgICAgICAgb3IgdHlwZShzZWNvbmRhcnkpIGlzIG5vdCBpbnQgb3Igbm90IDA8PXNlY29uZGFyeTw9MjUzKToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZidJRCB7aWRlbnR9IOeahOWJryBJRCDnvJPlrZjmnKrnoa7orqTvvIzor7fph43mlrDmiavmj4/vvJt7b3BlcmF0aW9ufeacquaJp+ihjCcsNDA5KQogICAgICAgICAgICBpZiBpZGVudCE9c2VsZWN0ZWQgYW5kIHNlY29uZGFyeT09c2VsZWN0ZWQ6CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKGYnSUQge2lkZW50fSDnmoTlia8gSUQge3NlY29uZGFyeX0g5LiO5omA6YCJ5Zyw5Z2A5Yay56qB77yM6K+35Y2V6aKX5qOA5p+lJyw0MDkpCiAgICAgICAgcmV0dXJuIHJvd3MsY2FuZGlkYXRlCgogICAgZGVmIF9yZWZyZXNoX2RldmljZXMoc2VsZiwgcm93cywgcmVuYW1lZD1Ob25lKToKICAgICAgICBwcmV2aW91cz17ci5nZXQoJ2lkJyk6ciBmb3IgciBpbiBzZWxmLnNlcnZvX3Jvd3N9CiAgICAgICAgZm9yIHJvdyBpbiByb3dzOgogICAgICAgICAgICBpZGVudD0ocmVuYW1lZCBvciB7fSkuZ2V0KHJvdy5nZXQoJ2lkJykscm93LmdldCgnaWQnKSkKICAgICAgICAgICAgb2xkPXByZXZpb3VzLmdldChpZGVudCx7fSkKICAgICAgICAgICAgaWYgKCdwb3NpdGlvbl9yYXcnIG5vdCBpbiByb3cgYW5kICdwb3NpdGlvbl9lcnJvcicgbm90IGluIHJvdwogICAgICAgICAgICAgICAgICAgIGFuZCByb3cuZ2V0KCdraW5kJyk9PW9sZC5nZXQoJ2tpbmQnKT09J3NlcnZvJwogICAgICAgICAgICAgICAgICAgIGFuZCByb3cuZ2V0KCdpZGVudGl0eV92ZXJpZmllZCcpIGlzIFRydWUgYW5kIG9sZC5nZXQoJ2lkZW50aXR5X3ZlcmlmaWVkJykgaXMgVHJ1ZQogICAgICAgICAgICAgICAgICAgIGFuZCByb3cuZ2V0KCdyZWdpc3Rlcl9pZCcpPT1yb3cuZ2V0KCdpZCcpIGFuZCBvbGQuZ2V0KCdyZWdpc3Rlcl9pZCcpPT1pZGVudAogICAgICAgICAgICAgICAgICAgIGFuZCBub3Qgcm93LmdldCgnZXJyb3InKSBhbmQgbm90IG9sZC5nZXQoJ2Vycm9yJykKICAgICAgICAgICAgICAgICAgICBhbmQgbm90IHJvdy5nZXQoJ3N1c3BlY3RlZF9kdXBsaWNhdGUnKSBhbmQgbm90IG9sZC5nZXQoJ3N1c3BlY3RlZF9kdXBsaWNhdGUnKQogICAgICAgICAgICAgICAgICAgIGFuZCByb3cuZ2V0KCdmaXJtd2FyZScpPT1vbGQuZ2V0KCdmaXJtd2FyZScpIGFuZCByb3cuZ2V0KCdtb2RlbF9ieXRlcycpPT1vbGQuZ2V0KCdtb2RlbF9ieXRlcycpKToKICAgICAgICAgICAgICAgIGZvciBrZXkgaW4gKCdwb3NpdGlvbl9yYXcnLCdwb3NpdGlvbl9lcnJvcicpOgogICAgICAgICAgICAgICAgICAgIGlmIGtleSBpbiBvbGQ6cm93W2tleV09b2xkW2tleV0KICAgICAgICBzZWxmLnNlcnZvX3Jvd3M9cm93cwogICAgICAgIHNlbGYuc2Nhbl9wcm9ncmVzcy51cGRhdGUoZm91bmQ9bGVuKHJvd3MpLAogICAgICAgICAgICBzZXJ2b19jb3VudD1zdW0oci5nZXQoJ2tpbmQnKT09J3NlcnZvJyBhbmQgci5nZXQoJ2lkZW50aXR5X3ZlcmlmaWVkJykgaXMgVHJ1ZSBhbmQgbm90IHIuZ2V0KCdlcnJvcicpIGZvciByIGluIHJvd3MpLAogICAgICAgICAgICBpbXVfY291bnQ9c3VtKHIuZ2V0KCdraW5kJyk9PSdpbXUnIGFuZCByLmdldCgnaWRlbnRpdHlfdmVyaWZpZWQnKSBpcyBUcnVlIGFuZCBub3Qgci5nZXQoJ2Vycm9yJykgZm9yIHIgaW4gcm93cyksCiAgICAgICAgICAgIGNvbmZsaWN0X2lkcz1zb3J0ZWQoclsnaWQnXSBmb3IgciBpbiByb3dzIGlmIHIuZ2V0KCdzdXNwZWN0ZWRfZHVwbGljYXRlJykpKQoKICAgIGRlZiBfcmVxdWlyZV9zdG9wcGVkKHNlbGYsIGtub3duPUZhbHNlKToKICAgICAgICBzdGF0ZT1rbm93biBpZiBrbm93biBpcyBub3QgRmFsc2UgZWxzZSBzZWxmLnNlcnZpY2VfcHJvYmUuc3RhdGUoKSBpZiBzZWxmLnNlcnZpY2VfcHJvYmUgaXMgbm90IE5vbmUgZWxzZSBGYWxzZQogICAgICAgIGlmIHNlbGYuc2VydmljZV9wcm9iZSBpcyBOb25lIGFuZCBzdGF0ZSBpcyBGYWxzZTpzdGF0ZT1zZWxmLnNlcnZpY2VfY2hlY2soKVsicm9ib3RkX3J1bm5pbmciXQogICAgICAgIGVsaWYgc3RhdGUgaXMgTm9uZSBhbmQgc2VsZi5zZXJ2aWNlX3Byb2JlIGlzIG5vdCBOb25lOnN0YXRlPXNlbGYuc2VydmljZV9wcm9iZS5mcmVzaCgpCiAgICAgICAgaWYgc3RhdGUgaXMgbm90IEZhbHNlOgogICAgICAgICAgICBzZWxmLmVuZGVkID0gVHJ1ZQogICAgICAgICAgICBzZWxmLmVuZF9yZWFzb24gPSAicm9ib3RkX3N0YXJ0ZWQiIGlmIHN0YXRlIGlzIFRydWUgZWxzZSAnc2VydmljZV9zdGF0ZV91bmtub3duJwogICAgICAgICAgICBzZWxmLmVycm9yID0gIuacuuWZqOS6uuacjeWKoeW3suWQr+WKqO+8jOe7tOaKpOWGmeWFpeW3suWPlua2iCIgaWYgc3RhdGUgaXMgVHJ1ZSBlbHNlICfmnI3liqHnirbmgIHmnKrnn6XvvIznu7TmiqTlhpnlhaXlt7Llj5bmtognCiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3Ioc2VsZi5lcnJvciwgNDA5LCByZWFzb25fY29kZT1zZWxmLmVuZF9yZWFzb24pCgogICAgZGVmIF93cml0ZV9jaGVja2VkKHNlbGYsIGlkZW50LCBhZGRyZXNzLCB2YWx1ZSk6CiAgICAgICAgIyBMb3N0IGFja25vd2xlZGdlbWVudCBpcyByZXNvbHZlZCBieSBhIHJlYWQsIG5ldmVyIGJ5IHJlcGVhdGluZyB0aGUgd3JpdGUuCiAgICAgICAgc2VsZi5fcmVxdWlyZV9zdG9wcGVkKCkKICAgICAgICB0cnk6IHNlbGYuYnVzLndyaXRlKGlkZW50LCBhZGRyZXNzLCB2YWx1ZSkKICAgICAgICBleGNlcHQgQnVzVGltZW91dDogcGFzcwogICAgICAgIGlmIHNlbGYuYnVzLnJlYWQoaWRlbnQsIGFkZHJlc3MsIDEpICE9IGJ5dGVzKCh2YWx1ZSwpKToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcihmIklEIHtpZGVudH0g5Y+C5pWw6K+75Zue5LiN5LiA6Ie077yM5pON5L2c5bey5YGc5q2iIiwgNTAzKQoKICAgIGRlZiBfc2VsZWN0ZWRfaWRlbnRpdHkoc2VsZiwgaWRlbnQsIGNhY2hlZCk6CiAgICAgICAgdHJ5OgogICAgICAgICAgICBzZWxmLnByb2JlX2NvbmZsaWN0c1tpZGVudF09W10KICAgICAgICAgICAgcmF3PXNlbGYuX3Byb2JlKCdyZWFkJyxpZGVudCwwLDgpCiAgICAgICAgICAgIGlmIHNlbGYuX3Byb2JlKCdyZWFkJyxpZGVudCwwLDgpIT1yYXcgb3Igc2VsZi5wcm9iZV9jb25mbGljdHMuZ2V0KGlkZW50KToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZidJRCB7aWRlbnR9IOWbnuW6lOaIlui6q+S7veS4jeS4gOiHtO+8jOivt+mHjeaWsOaJq+aPjycsNDA5KQogICAgICAgICAgICBpbmZvPXNlbGYuX2lkZW50aXR5KGlkZW50LHJhdykKICAgICAgICAgICAgaWYgKG5vdCBzZWxmLl9obHNfcHJvZmlsZShpbmZvKSBvciBpbmZvLmdldCgncmVnaXN0ZXJfaWQnKSE9aWRlbnQKICAgICAgICAgICAgICAgICAgICBvciBhbnkoaW5mby5nZXQoaykhPWNhY2hlZC5nZXQoaykgZm9yIGsgaW4gKCdmaXJtd2FyZScsJ21vZGVsX2J5dGVzJywnc2Vjb25kYXJ5X2lkJykpKToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZidJRCB7aWRlbnR9IOS4juacrOasoeaJq+aPj+i6q+S7veS4jeS4gOiHtO+8jOivt+mHjeaWsOaJq+aPjycsNDA5KQogICAgICAgICAgICByZXR1cm4geyoqY2FjaGVkLCoqaW5mbywnaWRlbnRpdHlfdmVyaWZpZWQnOlRydWV9CiAgICAgICAgZXhjZXB0IChNYWludGVuYW5jZUVycm9yLE9TRXJyb3IpOgogICAgICAgICAgICBzZWxmLnNjYW5fcHJvZ3Jlc3MudXBkYXRlKHJlcXVpcmVzX3Jlc2Nhbj1UcnVlLGludmFsaWRhdGlvbl9yZWFzb249IuaJgOmAieiIteacuui6q+S7veaIluWbnuW6lOW3suaUueWPmO+8jOivt+mHjeaWsOaJq+aPjyIpCiAgICAgICAgICAgIHJhaXNlCgogICAgZGVmIF9hd2FpdF9pZChzZWxmLCBpZGVudCk6CiAgICAgICAgZGVhZGxpbmU9c2VsZi5jbG9jaygpKy4wOAogICAgICAgIHdoaWxlIFRydWU6CiAgICAgICAgICAgIHRyeTpyYXc9c2VsZi5fcHJvYmUoJ3JlYWQnLGlkZW50LElEX0FERFJFU1MsMSkKICAgICAgICAgICAgZXhjZXB0IEJ1c1RpbWVvdXQ6CiAgICAgICAgICAgICAgICBpZiBzZWxmLnByb2JlX2NvbmZsaWN0cy5nZXQoaWRlbnQpIG9yIHNlbGYuY2xvY2soKT49ZGVhZGxpbmU6cmFpc2UKICAgICAgICAgICAgZWxzZToKICAgICAgICAgICAgICAgIGlmIHJhdyE9Ynl0ZXMoKGlkZW50LCkpIG9yIHNlbGYucHJvYmVfY29uZmxpY3RzLmdldChpZGVudCk6CiAgICAgICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcihmJ0lEIHtpZGVudH0g5YaZ5ZCO57yW5Y+36K+75Zue5byC5bi4Jyw1MDMpCiAgICAgICAgICAgICAgICByZXR1cm4KCiAgICBkZWYgX3N3YXBfYWJzZW50KHNlbGYsIGlkZW50KToKICAgICAgICBzZWxmLnByb2JlX2NvbmZsaWN0c1tpZGVudF09W10KICAgICAgICB0cnk6c2VsZi5fcHJvYmUoJ3BpbmcnLGlkZW50KQogICAgICAgIGV4Y2VwdCBCdXNUaW1lb3V0OgogICAgICAgICAgICBpZiBub3Qgc2VsZi5wcm9iZV9jb25mbGljdHMuZ2V0KGlkZW50KTpyZXR1cm4KICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKGYnSUQge2lkZW50fSDku43mnInlm57lupTmiJbpgJrkv6HlhrLnqoHvvIzor7fph43mlrDmiavmj4/moLjlr7knLDQwOSkKCiAgICBkZWYgX3N3YXBfaWRlbnRpdHkoc2VsZiwgaWRlbnQsIGNhY2hlZD1Ob25lKToKICAgICAgICBzZWxmLnByb2JlX2NvbmZsaWN0c1tpZGVudF09W10KICAgICAgICBpbmZvPXNlbGYuX3JlYWRfZGV2aWNlX2luZm8oaWRlbnQsVHJ1ZSkKICAgICAgICBpbmZvWydzZWNvbmRhcnlfaWQnXT1zZWxmLl9wcm9iZSgncmVhZCcsaWRlbnQsNywxKVswXQogICAgICAgIGluZm9bJ2xvY2tfdmFsdWUnXT1zZWxmLl9wcm9iZSgncmVhZCcsaWRlbnQsTE9DS19BRERSRVNTLDEpWzBdCiAgICAgICAgaWYgKGluZm8uZ2V0KCdraW5kJykhPSdzZXJ2bycgb3Igbm90IGluZm8uZ2V0KCdpZGVudGl0eV92ZXJpZmllZCcpCiAgICAgICAgICAgICAgICBvciBpbmZvLmdldCgncmVnaXN0ZXJfaWQnKSE9aWRlbnQgb3IgaW5mby5nZXQoJ3N1c3BlY3RlZF9kdXBsaWNhdGUnKQogICAgICAgICAgICAgICAgb3IgaW5mby5nZXQoJ2Vycm9yJykgb3Igbm90IHNlbGYuX2hsc19wcm9maWxlKGluZm8pIG9yIHNlbGYucHJvYmVfY29uZmxpY3RzLmdldChpZGVudCkpOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKGYnSUQge2lkZW50fSDouqvku73miJbpgJrkv6HmnKrnoa7orqTvvIzmnKrnu6fnu63kupLmjaInLDQwOSkKICAgICAgICBpZiBjYWNoZWQgaXMgbm90IE5vbmUgYW5kIGFueShpbmZvLmdldChrKSE9Y2FjaGVkLmdldChrKSBmb3IgayBpbiAoJ2Zpcm13YXJlJywnbW9kZWxfYnl0ZXMnLCdzZWNvbmRhcnlfaWQnKSk6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZidJRCB7aWRlbnR9IOi6q+S7veW3suWPmOWMlu+8jOivt+mHjeaWsOaJq+aPj+WQjuS6kuaNoicsNDA5KQogICAgICAgIHNlbGYuX3JlYWRfcG9zaXRpb24oaW5mbykKICAgICAgICByZXR1cm4gaW5mbwoKICAgIGRlZiBfbnVtYmVyaW5nX3JlYWRiYWNrKHNlbGYsIGlkZW50LCBwcmltYXJ5X3ZlcmlmaWVkPUZhbHNlKToKICAgICAgICBpZiAobm90IHByaW1hcnlfdmVyaWZpZWQgYW5kIHNlbGYuX3Byb2JlKCdyZWFkJyxpZGVudCxJRF9BRERSRVNTLDEpIT1ieXRlcygoaWRlbnQsKSkKICAgICAgICAgICAgICAgIG9yIHNlbGYucHJvYmVfY29uZmxpY3RzLmdldChpZGVudCkpOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKGYnSUQge2lkZW50fSDkuLvnvJblj7fmnKrpgJrov4for7vlm54nLDUwMykKICAgICAgICBzZWNvbmRhcnk9c2VsZi5fcHJvYmUoJ3JlYWQnLGlkZW50LFNFQ09OREFSWV9JRF9BRERSRVNTLDEpCiAgICAgICAgaWYgc2VsZi5wcm9iZV9jb25mbGljdHMuZ2V0KGlkZW50KToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcihmJ0lEIHtpZGVudH0g5Ymv57yW5Y+35Zue5bqU5byC5bi4Jyw1MDMpCiAgICAgICAgaWYgc2Vjb25kYXJ5IT1ieXRlcygoaWRlbnQsKSk6CiAgICAgICAgICAgIHNlbGYuX3JlcXVpcmVfc3RvcHBlZCgpCiAgICAgICAgICAgIHRyeTpzZWxmLmJ1cy5fbnVtYmVyaW5nX3NlY29uZGFyeShpZGVudCkKICAgICAgICAgICAgZXhjZXB0IEJ1c1RpbWVvdXQ6cGFzcyAgIyBSZWFkIHRvIHJlc29sdmUgYSBsb3N0IEFDSzsgbmV2ZXIgcmVwbGF5LgogICAgICAgICAgICBpZiAoc2VsZi5fcHJvYmUoJ3JlYWQnLGlkZW50LFNFQ09OREFSWV9JRF9BRERSRVNTLDEpIT1ieXRlcygoaWRlbnQsKSkKICAgICAgICAgICAgICAgICAgICBvciBzZWxmLnByb2JlX2NvbmZsaWN0cy5nZXQoaWRlbnQpKToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZidJRCB7aWRlbnR9IOWJr+e8luWPt+acqumAmui/h+ivu+WbnicsNTAzKQogICAgICAgIHJldHVybiBpZGVudAoKICAgIGRlZiBzd2FwX2lkcyhzZWxmLCBvbGQsIG5ldyk6CiAgICAgICAgIiIiT25lIGV4cGxpY2l0LCB2ZXJpZmllZCB0aHJlZS1tb3ZlIGV4Y2hhbmdlOyBubyBJRCB3cml0ZSBpcyByZXBsYXllZC4iIiIKICAgICAgICBzdGVwcz1bXTtpbnZhbGlkYXRlZD1bXTthdHRlbXB0cz0wO3RlbXBvcmFyeT1Ob25lO2NhbGlicmF0aW9uX3N0YXJ0ZWQ9RmFsc2UKICAgICAgICByZWNlaXB0PXsnb2xkX2lkJzpvbGQsJ25ld19pZCc6bmV3LCd0YXJnZXRfb2xkX2lkJzpuZXcsJ3RhcmdldF9uZXdfaWQnOm9sZCwKICAgICAgICAgICAgJ3N3YXBwZWQnOkZhbHNlLCd2ZXJpZmllZCc6RmFsc2UsJ3RlbXBvcmFyeV9pZCc6Tm9uZSwnY29tcGxldGVkX3N0ZXBzJzpzdGVwcywKICAgICAgICAgICAgJ25lZWRzX3JlY2FsaWJyYXRpb25faWRzJzppbnZhbGlkYXRlZCwnaWRfd3JpdGVfYXR0ZW1wdHMnOjAsJ3VuY2VydGFpbic6RmFsc2V9CiAgICAgICAgc2VsZi5yZWNlaXB0PXJlY2VpcHQKICAgICAgICB0cnk6CiAgICAgICAgICAgIHJvd3MsY2FuZGlkYXRlPXNlbGYuX2NlbnRlcl9jaGFpbl9jYW5kaWRhdGUob2xkLCfnvJblj7fkupLmjaInKQogICAgICAgICAgICB0YXJnZXQ9bmV4dCgociBmb3IgciBpbiByb3dzIGlmIHIuZ2V0KCdpZCcpPT1uZXcgYW5kIHIuZ2V0KCdraW5kJyk9PSdzZXJ2bycpLE5vbmUpCiAgICAgICAgICAgIGlmIG9sZD09MToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ0lEIDEg6K+355u05o6l5L+d5a2Y5Yiw56m66Zey5YWz6IqC57yW5Y+377yb55uu5qCH5bey5Y2g55So5pe26K+35YWI6YCJ5oup5YW25LuW56m66Zey57yW5Y+3Jyw0MDkpCiAgICAgICAgICAgIGlmIG9sZD09bmV3IG9yIHRhcmdldCBpcyBOb25lOgogICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5LqS5o2i55uu5qCH5b+F6aG75piv5Y+m5LiA6aKX5bey5omr5o+P5LiU6Lqr5Lu956Gu6K6k55qE6Ii15py6Jyw0MDkpCiAgICAgICAgICAgIHJlc2VydmVkPXtyWydpZCddIGZvciByIGluIHJvd3N9fHtyLmdldCgnc2Vjb25kYXJ5X2lkJykgZm9yIHIgaW4gcm93c318e0lNVV9JRH0KICAgICAgICAgICAgdGVtcG9yYXJ5PW5leHQoKGkgZm9yIGkgaW4gcmFuZ2UoU0NBTl9FTkRfSUQsU0NBTl9TVEFSVF9JRC0xLC0xKQogICAgICAgICAgICAgICAgaWYgaSBub3QgaW4gcmVzZXJ2ZWQgYW5kIGkgbm90IGluIFNFUlZPX0lEUyksTm9uZSkKICAgICAgICAgICAgaWYgdGVtcG9yYXJ5IGlzIE5vbmU6cmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5rKh5pyJ5Y+v55So5Li05pe257yW5Y+377yM5pyq5omn6KGM5LqS5o2iJyw0MDkpCiAgICAgICAgICAgIHJlY2VpcHRbJ3RlbXBvcmFyeV9pZCddPXRlbXBvcmFyeQogICAgICAgICAgICBmb3Igcm93IGluIHJvd3M6CiAgICAgICAgICAgICAgICBpZiByb3cuZ2V0KCdraW5kJyk9PSdzZXJ2bycgYW5kIHJvdy5nZXQoJ3NlY29uZGFyeV9pZCcpIGluIChvbGQsbmV3KSBhbmQgcm93WydzZWNvbmRhcnlfaWQnXSE9cm93WydpZCddOgogICAgICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZiJJRCB7cm93WydpZCddfSDnmoTlia8gSUQg5LiO5LqS5o2i5Zyw5Z2A5Yay56qB77yM6K+36YeN5paw5qOA5p+lIiw0MDkpCiAgICAgICAgICAgIGZpcnN0PXNlbGYuX3N3YXBfaWRlbnRpdHkob2xkLGNhbmRpZGF0ZSk7c2Vjb25kPXNlbGYuX3N3YXBfaWRlbnRpdHkobmV3LHRhcmdldCkKICAgICAgICAgICAgc2VsZi5fc3dhcF9hYnNlbnQodGVtcG9yYXJ5KQogICAgICAgICAgICAjIEFsbCBpZGVudGl0eS90b3BvbG9neSBjaGVja3MgcHJlY2VkZSBjYWxpYnJhdGlvbiBvciByZWdpc3RlciB3cml0ZXMuCiAgICAgICAgICAgIGZvciBpZGVudCBpbiAob2xkLG5ldyk6CiAgICAgICAgICAgICAgICBpZiBpZGVudCBpbiBTRVJWT19JRFM6CiAgICAgICAgICAgICAgICAgICAgY2FsaWJyYXRpb25fc3RhcnRlZD1UcnVlCiAgICAgICAgICAgICAgICAgICAgc2VsZi5jYWxpYnJhdGlvbl9pbnZhbGlkYXRvcihpZGVudCk7aW52YWxpZGF0ZWQuYXBwZW5kKGlkZW50KQogICAgICAgICAgICBzZWxmLnNjYW5fcHJvZ3Jlc3MudXBkYXRlKHJlcXVpcmVzX3Jlc2Nhbj1UcnVlLGludmFsaWRhdGlvbl9yZWFzb249J+e8luWPt+S6kuaNouWwmuacquWujOaIkCcpCiAgICAgICAgICAgIGRlZiBtb3ZlKHNvdXJjZSxkZXN0aW5hdGlvbik6CiAgICAgICAgICAgICAgICBub25sb2NhbCBhdHRlbXB0cwogICAgICAgICAgICAgICAgc2VsZi5fd3JpdGVfY2hlY2tlZChzb3VyY2UsVE9SUVVFX0FERFJFU1MsMCkKICAgICAgICAgICAgICAgIHNlbGYuX3dyaXRlX2NoZWNrZWQoc291cmNlLExPQ0tfQUREUkVTUywwKQogICAgICAgICAgICAgICAgc2VsZi5fc3dhcF9hYnNlbnQoZGVzdGluYXRpb24pCiAgICAgICAgICAgICAgICBzZWxmLl9yZXF1aXJlX3N0b3BwZWQoKTthdHRlbXB0cys9MTtyZWNlaXB0WydpZF93cml0ZV9hdHRlbXB0cyddPWF0dGVtcHRzCiAgICAgICAgICAgICAgICBpZiBzZWxmLmNlbnRlcl9yZWNlaXB0IGFuZCBzZWxmLmNlbnRlcl9yZWNlaXB0LmdldCgnc2Vydm9faWQnKSBpbiAob2xkLG5ldyk6c2VsZi5jZW50ZXJfcmVjZWlwdD1Ob25lCiAgICAgICAgICAgICAgICB0cnk6c2VsZi5idXMuX3N3YXBfaWQoc291cmNlLGRlc3RpbmF0aW9uLG9sZCxuZXcsdGVtcG9yYXJ5KQogICAgICAgICAgICAgICAgZXhjZXB0IEJ1c1RpbWVvdXQ6cGFzcwogICAgICAgICAgICAgICAgc2VsZi5fYXdhaXRfaWQoZGVzdGluYXRpb24pCiAgICAgICAgICAgICAgICBzZWxmLl9udW1iZXJpbmdfcmVhZGJhY2soZGVzdGluYXRpb24scHJpbWFyeV92ZXJpZmllZD1UcnVlKQogICAgICAgICAgICAgICAgc2VsZi5fd3JpdGVfY2hlY2tlZChkZXN0aW5hdGlvbixMT0NLX0FERFJFU1MsMSkKICAgICAgICAgICAgICAgIGlmIHNlbGYuX3Byb2JlKCdyZWFkJyxkZXN0aW5hdGlvbixJRF9BRERSRVNTLDEpIT1ieXRlcygoZGVzdGluYXRpb24sKSk6CiAgICAgICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcihmJ0lEIHtkZXN0aW5hdGlvbn0g6ZSB5a6a5ZCO57yW5Y+35pyq56Gu6K6kJyw1MDMpCiAgICAgICAgICAgICAgICBzZWxmLl9zd2FwX2Fic2VudChzb3VyY2UpCiAgICAgICAgICAgICAgICBzdGVwcy5hcHBlbmQoeydmcm9tX2lkJzpzb3VyY2UsJ3RvX2lkJzpkZXN0aW5hdGlvbiwndmVyaWZpZWQnOlRydWUsJ3JlbG9ja2VkJzpUcnVlfSkKICAgICAgICAgICAgbW92ZShvbGQsdGVtcG9yYXJ5KTttb3ZlKG5ldyxvbGQpO21vdmUodGVtcG9yYXJ5LG5ldykKICAgICAgICAgICAgbGVmdD1zZWxmLl9zd2FwX2lkZW50aXR5KG5ldyk7cmlnaHQ9c2VsZi5fc3dhcF9pZGVudGl0eShvbGQpCiAgICAgICAgICAgIGZvciBtb3ZlZCxvcmlnaW5hbCBpbiAoKGxlZnQsZmlyc3QpLChyaWdodCxzZWNvbmQpKToKICAgICAgICAgICAgICAgIGlmIGFueShtb3ZlZC5nZXQoaykhPW9yaWdpbmFsLmdldChrKSBmb3IgayBpbiAoJ2Zpcm13YXJlJywnbW9kZWxfYnl0ZXMnKSk6CiAgICAgICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5LqS5o2i5ZCO6K6+5aSH6Lqr5Lu95pyq56Gu6K6kJyw1MDMpCiAgICAgICAgICAgICAgICBpZiBtb3ZlZC5nZXQoJ3NlY29uZGFyeV9pZCcpIT1tb3ZlZFsnaWQnXSBvciBtb3ZlZC5nZXQoJ3RvcnF1ZV9vbicpIGlzIG5vdCBGYWxzZToKICAgICAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCfkupLmjaLlkI7nmoTlia8gSUQg5oiW5Y245Yqb54q25oCB5pyq56Gu6K6kJyw1MDMpCiAgICAgICAgICAgIHNlbGYuX3N3YXBfYWJzZW50KHRlbXBvcmFyeSkKICAgICAgICAgICAgc2VsZi5fcmVmcmVzaF9kZXZpY2VzKFtsZWZ0IGlmIHJbJ2lkJ109PW9sZCBlbHNlIHJpZ2h0IGlmIHJbJ2lkJ109PW5ldyBlbHNlIHIgZm9yIHIgaW4gcm93c10pCiAgICAgICAgICAgIHNlbGYucG9zaXRpb25fZmFpbGVkLmRpZmZlcmVuY2VfdXBkYXRlKChvbGQsbmV3LHRlbXBvcmFyeSkpCiAgICAgICAgICAgIGZvciBpZGVudCBpbiAob2xkLG5ldyk6c2VsZi5udW1iZXJpbmdfZXZpZGVuY2UucG9wKGlkZW50LE5vbmUpCiAgICAgICAgICAgIHNlbGYuX3JlbWVtYmVyX251bWJlcmVkKGxlZnQsJ3ZlcmlmaWVkX3N3YXAnKTtzZWxmLl9yZW1lbWJlcl9udW1iZXJlZChyaWdodCwndmVyaWZpZWRfc3dhcCcpCiAgICAgICAgICAgIHNlbGYuc2Nhbl9wcm9ncmVzcy51cGRhdGUocmVxdWlyZXNfcmVzY2FuPUZhbHNlLGludmFsaWRhdGlvbl9yZWFzb249JycpCiAgICAgICAgICAgIHJlY2VpcHQudXBkYXRlKHN3YXBwZWQ9VHJ1ZSx2ZXJpZmllZD1UcnVlLHN0ZXBzPWxpc3Qoc3RlcHMpLHVuY2VydGFpbj1GYWxzZSwKICAgICAgICAgICAgICAgIG5lZWRzX3Bvd2VyX2N5Y2xlX3ZlcmlmaWNhdGlvbj1UcnVlLG1lc3NhZ2U9Ziflt7LkupLmjaIgSUQge29sZH0g5LiOIElEIHtuZXd977yM5Lik6aKX5Z2H5bey6ZSB5a6a5bm26K+75Zue77yb5a+55bqU5YWz6IqC6ZyA6YeN5paw5qCH5a6aJykKICAgICAgICBleGNlcHQgRXhjZXB0aW9uIGFzIHByb2JsZW06CiAgICAgICAgICAgIHJlY2VpcHQudXBkYXRlKHVuY2VydGFpbj1hdHRlbXB0cz4wLGVycm9yPXN0cihwcm9ibGVtKSxpZF93cml0ZV9hdHRlbXB0cz1hdHRlbXB0cywKICAgICAgICAgICAgICAgIHByZWNoZWNrX2ZhaWxlZD1ub3QgY2FsaWJyYXRpb25fc3RhcnRlZCBhbmQgYXR0ZW1wdHM9PTApCiAgICAgICAgICAgIHNlbGYuc2Nhbl9wcm9ncmVzcy51cGRhdGUocmVxdWlyZXNfcmVzY2FuPVRydWUsaW52YWxpZGF0aW9uX3JlYXNvbj0n57yW5Y+35LqS5o2i5pyq5a6M5oiQ77yM6K+35omL5Yqo5omr5o+P56Gu6K6kJykKICAgICAgICAgICAgIyBSZWNvdmVyeSBvYnNlcnZlcyBvbmx5IHRoZXNlIGFkZHJlc3Nlcy4gSXQgbmV2ZXIgcm9sbHMgYmFjayBvcgogICAgICAgICAgICAjIHJlcGVhdHMgYW4gSUQgd3JpdGUgYWZ0ZXIgYW4gdW5jZXJ0YWluIHJlc3VsdC4KICAgICAgICAgICAgcmVjb3Zlcnk9W10KICAgICAgICAgICAgZm9yIGlkZW50IGluIGRpY3QuZnJvbWtleXMoKG9sZCxuZXcsdGVtcG9yYXJ5KSk6CiAgICAgICAgICAgICAgICBpZiBpZGVudCBpcyBOb25lOmNvbnRpbnVlCiAgICAgICAgICAgICAgICB0cnk6aW5mbz1zZWxmLl9zd2FwX2lkZW50aXR5KGlkZW50KQogICAgICAgICAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbjpyZWNvdmVyeS5hcHBlbmQoeydpZCc6aWRlbnQsJ2NvbmZpcm1lZCc6RmFsc2V9KQogICAgICAgICAgICAgICAgZWxzZTpyZWNvdmVyeS5hcHBlbmQoeydpZCc6aWRlbnQsJ2NvbmZpcm1lZCc6VHJ1ZSwqKntrOmluZm8uZ2V0KGspIGZvciBrIGluCiAgICAgICAgICAgICAgICAgICAgKCdwb3NpdGlvbl9yYXcnLCdyZWdpc3Rlcl9pZCcsJ3NlY29uZGFyeV9pZCcsJ2xvY2tfdmFsdWUnLCd0b3JxdWVfb24nKX19KQogICAgICAgICAgICByZWNlaXB0WydyZWNvdmVyeSddPXJlY292ZXJ5CiAgICAgICAgICAgIG9ic2VydmVkPSfjgIEnLmpvaW4oc3RyKHJbJ2lkJ10pIGZvciByIGluIHJlY292ZXJ5IGlmIHJbJ2NvbmZpcm1lZCddKSBvciAn5bCa5pyq56Gu6K6kJwogICAgICAgICAgICBjb21wbGV0ZWQ9J+OAgScuam9pbihmIntyWydmcm9tX2lkJ1194oaSe3JbJ3RvX2lkJ119IiBmb3IgciBpbiBzdGVwcykgb3IgJ+aXoCcKICAgICAgICAgICAgc2VsZi5lcnJvcj0oZifnvJblj7fkupLmjaLmnKrlrozmiJDvvJvkuLTml7YgSUQge3RlbXBvcmFyeSBpZiB0ZW1wb3JhcnkgaXMgbm90IE5vbmUgZWxzZSAi5pyq5YiG6YWNIn3vvJsnCiAgICAgICAgICAgICAgICBmJ+W3suWujOaIkCB7bGVuKHN0ZXBzKX0vMyDmraXvvIh7Y29tcGxldGVkfe+8ie+8m+W3suehruiupOW9k+WJjSBJRO+8mntvYnNlcnZlZH3jgIInCiAgICAgICAgICAgICAgICAn5pyq6Ieq5Yqo6YeN6K+V5oiW5Zue5rua77yM6K+35omL5Yqo5omr5o+P5qC45a+544CCJytzdHIocHJvYmxlbSkpCiAgICAgICAgICAgIHJlY2VpcHRbJ21lc3NhZ2UnXT1zZWxmLmVycm9yCgogICAgZGVmIHdyaXRlX2lkKHNlbGYsIHJlcXVlc3QpOgogICAgICAgIHNlbGYuY2hhaW4gPSBzZWxmLnJlY2VpcHQgPSBOb25lCiAgICAgICAgc2VsZi5fcmVxdWlyZV9zdG9wcGVkKCkKICAgICAgICBvbGQsIG5ldyA9IHJlcXVlc3QuZ2V0KCJvbGRfaWQiKSwgcmVxdWVzdC5nZXQoIm5ld19pZCIpCiAgICAgICAgaWYgdHlwZShvbGQpIGlzIG5vdCBpbnQgb3Igbm90IDAgPD0gb2xkIDwgMjU0IG9yIG9sZCA9PSBJTVVfSUQgb3IgdHlwZShuZXcpIGlzIG5vdCBpbnQgb3IgbmV3IG5vdCBpbiBTRVJWT19JRFM6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuivt+i+k+WFpeacieaViOWOnyBJRO+8jOW5tumAieaLqeacrOacuiAxNSDkuKrnm67moIflhbPoioIgSUQiLCA0MDApCiAgICAgICAgY29uZmlybWF0aW9ucz1zZXQocmVxdWVzdCkmeydzZWxlY3RlZF9zZXJ2b19jb25maXJtZWQnLCd1bmlxdWVfaWQxX2NvbmZpcm1lZCcsJ3NpbmdsZV9zZXJ2b19jb25maXJtZWQnfQogICAgICAgIGlmIChsZW4oY29uZmlybWF0aW9ucykhPTEgb3IgcmVxdWVzdFtuZXh0KGl0ZXIoY29uZmlybWF0aW9ucykpXSBpcyBub3QgVHJ1ZQogICAgICAgICAgICAgICAgb3IgJ3VuaXF1ZV9pZDFfY29uZmlybWVkJyBpbiBjb25maXJtYXRpb25zIGFuZCBvbGQhPTEpOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCfor7fpgInmi6nkuIDnp43nvJblj7fnoa7orqTmlrnlvI/lubbnoa7orqTmiYDpgInoiLXmnLrvvJvmlrDml6fnoa7orqTmlrnlvI/kuI3og73mt7fnlKgnLDQwMCkKICAgICAgICBpZiAnc3dhcCcgaW4gcmVxdWVzdDoKICAgICAgICAgICAgaWYgcmVxdWVzdFsnc3dhcCddIGlzIG5vdCBUcnVlIG9yIGNvbmZpcm1hdGlvbnMhPXsnc2VsZWN0ZWRfc2Vydm9fY29uZmlybWVkJ306CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCfkupLmjaLnvJblj7fpnIDopoHmmI7noa7pgInmi6nlvZPliY3oiLXmnLrlkozlt7LljaDnlKjnm67moIfnvJblj7cnLDQwMCkKICAgICAgICAgICAgc2VsZi5zd2FwX2lkcyhvbGQsbmV3KTtyZXR1cm4KICAgICAgICBjaGFpbj0nc2luZ2xlX3NlcnZvX2NvbmZpcm1lZCcgbm90IGluIGNvbmZpcm1hdGlvbnMKICAgICAgICBpZiBjaGFpbiBhbmQgY29uZmlybWF0aW9ucz09eydzZWxlY3RlZF9zZXJ2b19jb25maXJtZWQnfToKICAgICAgICAgICAgcm93cyxjYWNoZWQ9c2VsZi5fY2VudGVyX2NoYWluX2NhbmRpZGF0ZShvbGQsJ+e8luWPt+S/neWtmCcpCiAgICAgICAgICAgIGlmIG5ldyE9b2xkIGFuZCBhbnkoclsnaWQnXT09bmV3IG9yIHIuZ2V0KCdzZWNvbmRhcnlfaWQnKT09bmV3IGZvciByIGluIHJvd3MgaWYgclsnaWQnXSE9b2xkKToKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoZifnm67moIcgSUQge25ld30g5oiW5Ymv5Zyw5Z2A5bey5Y2g55So77yM5pyq5omn6KGM57yW5Y+35L+d5a2YJyw0MDkpCiAgICAgICAgICAgIGNhbmRpZGF0ZT1zZWxmLl9zZWxlY3RlZF9pZGVudGl0eShvbGQsY2FjaGVkKQogICAgICAgICAgICByb3dzPVtjYW5kaWRhdGUgaWYgclsnaWQnXT09b2xkIGVsc2UgZGljdChyKSBmb3IgciBpbiByb3dzXQogICAgICAgIGVsc2U6CiAgICAgICAgICAgIHJvd3M9c2VsZi5fc2Nhbl9mb3Jfd3JpdGUoZGlhZ25vc3RpY3M9VHJ1ZSkKICAgICAgICAgICAgaWYgY2hhaW46Y2FuZGlkYXRlPXNlbGYuX2NoYWluX3dyaXRlX2NhbmRpZGF0ZShyb3dzLG9sZCxuZXcpCiAgICAgICAgICAgIGVsc2U6CiAgICAgICAgICAgICAgICBpZiAobGVuKHJvd3MpIT0xIG9yIHJvd3NbMF1bJ2lkJ10hPW9sZCBvciByb3dzWzBdLmdldCgnZXJyb3InKSBvciByb3dzWzBdLmdldCgnc3VzcGVjdGVkX2R1cGxpY2F0ZScpCiAgICAgICAgICAgICAgICAgICAgICAgIG9yIHJvd3NbMF0uZ2V0KCdraW5kJykhPSdzZXJ2bycgb3Igcm93c1swXS5nZXQoJ2lkZW50aXR5X3ZlcmlmaWVkJykgaXMgbm90IFRydWUKICAgICAgICAgICAgICAgICAgICAgICAgb3Igcm93c1swXS5nZXQoJ3JlZ2lzdGVyX2lkJykhPW9sZCk6CiAgICAgICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5b2T5YmN5qOA5rWL57uT5p6c5LiN5piv5oyH5a6a55qE5YGl5bq35Y2V6aKX6Ii15py677yM6K+35Y+q5o6l5Y2V6aKX5bm25o6S5p+l55aR5Ly86YeN5aSNIElEJyw0MDkpCiAgICAgICAgICAgICAgICBjYW5kaWRhdGU9cm93c1swXQogICAgICAgIHNlbGYuc2Nhbl9wcm9ncmVzcy51cGRhdGUocmVxdWlyZXNfcmVzY2FuPVRydWUsCiAgICAgICAgICAgIGludmFsaWRhdGlvbl9yZWFzb249Iue8luWPt+WGmeWFpeato+WcqOi/m+ihjOeLrOeri+WuieWFqOaguOmqjO+8jOivt+S7peWGmeWQjuivu+WbnuaIlumHjeaWsOaJq+aPj+S4uuWHhiIpCiAgICAgICAgaWYgb2xkID09IG5ldzoKICAgICAgICAgICAgc2VsZi5yZWNlaXB0ID0geyJvbGRfaWQiOiBvbGQsICJuZXdfaWQiOiBuZXcsICJ2ZXJpZmllZCI6IFRydWUsICJ1bmNoYW5nZWQiOiBUcnVlLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgIm5lZWRzX3Bvd2VyX2N5Y2xlX3ZlcmlmaWNhdGlvbiI6IFRydWUsICJtZXNzYWdlIjogIuW9k+WJjee8luWPt+W3suWMuemFje+8m+ivt+mHjeaWsOS4iueUteWQjuWkjeafpSJ9CiAgICAgICAgICAgIHNlbGYuX3JlbWVtYmVyX251bWJlcmVkKGNhbmRpZGF0ZSwidmVyaWZpZWRfd3JpdGUiKQogICAgICAgICAgICBzZWxmLl9yZWZyZXNoX2RldmljZXMocm93cykKICAgICAgICAgICAgc2VsZi5zY2FuX3Byb2dyZXNzLnVwZGF0ZShyZXF1aXJlc19yZXNjYW49RmFsc2UsaW52YWxpZGF0aW9uX3JlYXNvbj0iIikKICAgICAgICAgICAgcmV0dXJuCiAgICAgICAgaWYgY2hhaW46c2VsZi5fc3dhcF9hYnNlbnQobmV3KQogICAgICAgIHNlbGYuX3dyaXRlX2NoZWNrZWQob2xkLCBUT1JRVUVfQUREUkVTUywgMCkKICAgICAgICBzZWxmLl93cml0ZV9jaGVja2VkKG9sZCwgTE9DS19BRERSRVNTLCAwKQogICAgICAgIHRyeToKICAgICAgICAgICAgdHJ5OgogICAgICAgICAgICAgICAgaWYgKG9sZCBpbiBtaWRwb2ludF9pbnZhbGlkYXRlZF9pZHMoKSBvciAoc2VsZi5jZW50ZXJfcmVjZWlwdCBhbmQgc2VsZi5jZW50ZXJfcmVjZWlwdC5nZXQoInZlcmlmaWVkIikKICAgICAgICAgICAgICAgICAgICAgICAgYW5kIHNlbGYuY2VudGVyX3JlY2VpcHQuZ2V0KCJzZXJ2b19pZCIpPT1vbGQpKToKICAgICAgICAgICAgICAgICAgICBzZWxmLmNhbGlicmF0aW9uX2ludmFsaWRhdG9yKG5ldykKICAgICAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbiBhcyBwcm9ibGVtOgogICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5Lit5L2N5ZCO55qE5paw57yW5Y+35qCH5a6a5L+d5oqk5pyq56Gu6K6k77yM5pyq5YaZ5YWlIElE77yaIitzdHIocHJvYmxlbSksNTAzKSBmcm9tIE5vbmUKICAgICAgICAgICAgc2VsZi5fcmVxdWlyZV9zdG9wcGVkKCkKICAgICAgICAgICAgdHJ5OiBzZWxmLmJ1cy53cml0ZShvbGQsIElEX0FERFJFU1MsIG5ldywgYWNjZXB0ZWRfaWRzPShvbGQsIG5ldykpCiAgICAgICAgICAgIGV4Y2VwdCBCdXNUaW1lb3V0OiBwYXNzCiAgICAgICAgICAgIHNlbGYuX2F3YWl0X2lkKG5ldykKICAgICAgICAgICAgc2VsZi5fbnVtYmVyaW5nX3JlYWRiYWNrKG5ldyxwcmltYXJ5X3ZlcmlmaWVkPVRydWUpCiAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbiBhcyBwcm9ibGVtOgogICAgICAgICAgICB0cnk6CiAgICAgICAgICAgICAgICBpZiBub3Qgc2VsZi5lbmRlZCBhbmQgc2VsZi5idXMucmVhZChvbGQsIElEX0FERFJFU1MsIDEpID09IGJ5dGVzKChvbGQsKSk6CiAgICAgICAgICAgICAgICAgICAgc2VsZi5fd3JpdGVfY2hlY2tlZChvbGQsIExPQ0tfQUREUkVTUywgMSkKICAgICAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbjogcGFzcwogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLnvJblj7flhpnlhaXnu5PmnpzlsJrmnKrnoa7orqTvvJvmsqHmnInph43lj5HlhpnlhaXjgILor7fph43mlrDmo4DmtYvvvIzlv4XopoHml7bmlq3nlLXlpI3mn6XvvJoiICsgc3RyKHByb2JsZW0pLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIDUwMywgdW5jZXJ0YWluPVRydWUpIGZyb20gTm9uZQogICAgICAgIHRyeToKICAgICAgICAgICAgc2VsZi5fd3JpdGVfY2hlY2tlZChuZXcsIExPQ0tfQUREUkVTUywgMSkKICAgICAgICAgICAgaWYgc2VsZi5idXMucmVhZChuZXcsIElEX0FERFJFU1MsIDEpICE9IGJ5dGVzKChuZXcsKSk6CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCfnvJblj7fplIHlrprlkI7or7vlm57lpLHotKUnLDUwMykKICAgICAgICAgICAgdHJ5OnNlbGYuX3Byb2JlKCdwaW5nJyxvbGQpCiAgICAgICAgICAgIGV4Y2VwdCBCdXNUaW1lb3V0OgogICAgICAgICAgICAgICAgaWYgc2VsZi5wcm9iZV9jb25mbGljdHMuZ2V0KG9sZCk6cmFpc2UgTWFpbnRlbmFuY2VFcnJvcihmJ+aXpyBJRCB7b2xkfSDlm57lupTlvILluLgnLDUwMykKICAgICAgICAgICAgZWxzZTpyYWlzZSBNYWludGVuYW5jZUVycm9yKGYn5penIElEIHtvbGR9IOS7jeacieWbnuWkje+8jOeWkeS8vOWQjOe8luWPt+iuvuWkhycsNTAzKQogICAgICAgICAgICBzZWNvbmRhcnk9c2VsZi5idXMucmVhZChuZXcsU0VDT05EQVJZX0lEX0FERFJFU1MsMSlbMF0KICAgICAgICAgICAgaWYgc2Vjb25kYXJ5IT1uZXc6cmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5paw5Li7IElEIOW3suivu+Wbnu+8jOS9huWJryBJRCDmnKrlkIzmraXnoa7orqQnLDUwMykKICAgICAgICBleGNlcHQgRXhjZXB0aW9uIGFzIHByb2JsZW06CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+e8luWPt+WGmeWQjueKtuaAgeWwmuacquehruiupO+8m+ayoeaciemHjeWPkeWGmeWFpe+8jOivt+mHjeaWsOaJq+aPj++8micrc3RyKHByb2JsZW0pLDUwMyx1bmNlcnRhaW49VHJ1ZSkgZnJvbSBOb25lCiAgICAgICAgdXBkYXRlZCA9IHsqKmNhbmRpZGF0ZSwgImlkIjpuZXcsInJlZ2lzdGVyX2lkIjpuZXcsInRvcnF1ZV9vbiI6RmFsc2V9CiAgICAgICAgdXBkYXRlZFsic2Vjb25kYXJ5X2lkIl09c2Vjb25kYXJ5CiAgICAgICAgc2VsZi5fcmVmcmVzaF9kZXZpY2VzKFt1cGRhdGVkIGlmIHJvdy5nZXQoJ2lkJyk9PW9sZCBlbHNlIHJvdyBmb3Igcm93IGluIHJvd3NdLHJlbmFtZWQ9e25ldzpvbGR9KQogICAgICAgIGlmIG9sZCBpbiBzZWxmLnBvc2l0aW9uX2ZhaWxlZDpzZWxmLnBvc2l0aW9uX2ZhaWxlZC5kaXNjYXJkKG9sZCk7c2VsZi5wb3NpdGlvbl9mYWlsZWQuYWRkKG5ldykKICAgICAgICBzZWxmLm51bWJlcmluZ19ldmlkZW5jZS5wb3Aob2xkLE5vbmUpCiAgICAgICAgc2VsZi5fcmVtZW1iZXJfbnVtYmVyZWQodXBkYXRlZCwidmVyaWZpZWRfd3JpdGUiKQogICAgICAgIHNlbGYuc2Nhbl9wcm9ncmVzcy51cGRhdGUocmVxdWlyZXNfcmVzY2FuPUZhbHNlLGludmFsaWRhdGlvbl9yZWFzb249IiIpCiAgICAgICAgc2VsZi5yZWNlaXB0ID0geyJvbGRfaWQiOiBvbGQsICJuZXdfaWQiOiBuZXcsICJ2ZXJpZmllZCI6IFRydWUsCiAgICAgICAgICAgICAgICAgICAgICAgICJuZWVkc19wb3dlcl9jeWNsZV92ZXJpZmljYXRpb24iOiBUcnVlLAogICAgICAgICAgICAgICAgICAgICAgICAibWVzc2FnZSI6IGYi5bey5YaZ5YWlIElEIHtuZXd9IOW5tumUgeWumuOAgeivu+WbnuehruiupO+8m+ivt+mHjeaWsOS4iueUteWQjuWkjeafpSJ9CgogICAgZGVmIGNhbGlicmF0ZV9jZW50ZXIoc2VsZiwgcmVxdWVzdCk6CiAgICAgICAgc2VsZi5jZW50ZXJfcmVjZWlwdCA9IE5vbmUKICAgICAgICBpZiAndW5pcXVlX2lkMV9jb25maXJtZWQnIGluIHJlcXVlc3Q6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+e8luWPt+ehruiupOS4jeiDveeUqOS6juS4reS9jeagoeWHhu+8jOivt+WNleeLrOehruiupOaJgOmAieiIteacuicsNDAwKQogICAgICAgIGlkZW50ID0gcmVxdWVzdC5nZXQoInNlcnZvX2lkIikKICAgICAgICBzZWxlY3RlZD0nc2VsZWN0ZWRfc2Vydm9fY29uZmlybWVkJyBpbiByZXF1ZXN0CiAgICAgICAgc2luZ2xlPSdzaW5nbGVfc2Vydm9fY29uZmlybWVkJyBpbiByZXF1ZXN0CiAgICAgICAgaWYgKHR5cGUoaWRlbnQpIGlzIG5vdCBpbnQgb3Igbm90IDA8PWlkZW50PDI1NCBvciBpZGVudD09SU1VX0lECiAgICAgICAgICAgICAgICBvciBzZWxlY3RlZD09c2luZ2xlIG9yIHJlcXVlc3QuZ2V0KCdzZWxlY3RlZF9zZXJ2b19jb25maXJtZWQnIGlmIHNlbGVjdGVkIGVsc2UgJ3NpbmdsZV9zZXJ2b19jb25maXJtZWQnKSBpcyBub3QgVHJ1ZQogICAgICAgICAgICAgICAgb3IgcmVxdWVzdC5nZXQoImNlbnRlcl9jb25maXJtZWQiKSBpcyBub3QgVHJ1ZSk6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+S4reS9jeagoeWHhumcgOimgeehruiupOaJgOmAiSBIRDE5MTDvvIzlubbnoa7orqTku6XlvZPliY3kvY3nva7orr7kuLogMjA0OO+8m+ehruiupOaWueW8j+S4jeiDvea3t+eUqCcsNDAwKQogICAgICAgIHNlbGYuX3JlcXVpcmVfc3RvcHBlZCgpCiAgICAgICAgc2VsZi5jZW50ZXJfcmVjZWlwdD17J3NlcnZvX2lkJzppZGVudCwndmVyaWZpZWQnOkZhbHNlLCdjb21tYW5kX3NlbnQnOkZhbHNlLCdjb21tYW5kX2NvdW50JzowLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICd1bmNlcnRhaW4nOkZhbHNlLCdwcmVjaGVja19mYWlsZWQnOlRydWV9CiAgICAgICAgaWYgc2VsZWN0ZWQ6CiAgICAgICAgICAgIHJvd3MsaW5mbz1zZWxmLl9jZW50ZXJfY2hhaW5fY2FuZGlkYXRlKGlkZW50KQogICAgICAgICAgICBpbmZvPXNlbGYuX3NlbGVjdGVkX2lkZW50aXR5KGlkZW50LGluZm8pCiAgICAgICAgZWxzZToKICAgICAgICAgICAgcm93cz1zZWxmLl9zY2FuX2Zvcl93cml0ZSgpCiAgICAgICAgICAgIGlmIChsZW4ocm93cykhPTEgb3Igcm93c1swXS5nZXQoJ2lkJykhPWlkZW50IG9yIHJvd3NbMF0uZ2V0KCdraW5kJykhPSdzZXJ2bycKICAgICAgICAgICAgICAgICAgICBvciBub3Qgcm93c1swXS5nZXQoJ2lkZW50aXR5X3ZlcmlmaWVkJykgb3Igcm93c1swXS5nZXQoJ2Vycm9yJykpOgogICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcign5pen54mI5Y2V6aKX56Gu6K6k5Y+q5YWB6K645oyH5a6a5Y2V6aKX6Ii15py677yb5Lit5L2N5qCh5YeG5pyq5omn6KGMJyw0MDkpCiAgICAgICAgICAgIGluZm89cm93c1swXQogICAgICAgIGZ3PWluZm9bImZpcm13YXJlIl0KICAgICAgICBpZiBub3QgKGZ3WzBdPT0zIGFuZCA0Mzw9ZndbMV08PTU5IGFuZCBmd1syXT09MCBhbmQgaW5mb1sibW9kZWxfYnl0ZXMiXVswXT09MTApOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLoiLXmnLrlm7rku7bkuI3lnKjlt7LmoLjlr7nnmoQgSExTIDMuNDPigJMzLjU5IOWwj+err+WFvOWuueiMg+WbtO+8jOS4reS9jeagoeWHhuacquaJp+ihjCIsNDA5KQogICAgICAgIHJlY2VpcHQ9eyJzZXJ2b19pZCI6aWRlbnQsInZlcmlmaWVkIjpGYWxzZSwidW5jaGFuZ2VkIjpGYWxzZSwidW5jZXJ0YWluIjpGYWxzZSwiZXJyb3IiOiIiLAogICAgICAgICAgICAiY29tbWFuZF9zZW50IjpGYWxzZSwiY29tbWFuZF9jb3VudCI6MCwiYWNrX3JlY2VpdmVkIjpOb25lLCJyZWxvY2tlZCI6RmFsc2UsInRvcnF1ZV9vZmYiOkZhbHNlLAogICAgICAgICAgICAidmVyaWZpZWRfdG9sZXJhbmNlX2NvdW50cyI6MCwibmVlZHNfcG93ZXJfY3ljbGVfdmVyaWZpY2F0aW9uIjpUcnVlLCJuZWVkc19yZWNhbGlicmF0aW9uIjpGYWxzZSwKICAgICAgICAgICAgImZpcm13YXJlIjpmdywibW9kZWxfYnl0ZXMiOmluZm9bIm1vZGVsX2J5dGVzIl0sImNvbXBhdGliaWxpdHkiOiJITFMtY29tcGF0aWJsZTsgb3BlcmF0b3ItY29uZmlybWVkIEhEMTkxMCJ9CiAgICAgICAgc2VsZi5jZW50ZXJfcmVjZWlwdD1yZWNlaXB0CiAgICAgICAgdW5sb2NrX2F0dGVtcHRlZD1GYWxzZTtwcm9ibGVtPU5vbmUKICAgICAgICBkZWYgcmVhZF9wYWlyKHByZWZpeCk6CiAgICAgICAgICAgIGZvciBuYW1lLGFkZHJlc3MgaW4gKCgicG9zaXRpb24iLDU2KSwoIm9mZnNldCIsMzEpKToKICAgICAgICAgICAgICAgIHJhdz1zdHJ1Y3QudW5wYWNrKCI8SCIsc2VsZi5idXMucmVhZChpZGVudCxhZGRyZXNzLDIpKVswXQogICAgICAgICAgICAgICAgdmFsdWU9LShyYXcmMHg3ZmZmKSBpZiByYXcmMHg4MDAwIGVsc2UgcmF3CiAgICAgICAgICAgICAgICByZWNlaXB0W3ByZWZpeCsiXyIrbmFtZSsiX3JhdyJdPXJhdztyZWNlaXB0W3ByZWZpeCsiXyIrbmFtZV09dmFsdWUKICAgICAgICB0cnk6CiAgICAgICAgICAgIHNlbGYuY2hhaW49Tm9uZQogICAgICAgICAgICBzZWxmLnNjYW5fcHJvZ3Jlc3MudXBkYXRlKHJlcXVpcmVzX3Jlc2Nhbj1UcnVlLGludmFsaWRhdGlvbl9yZWFzb249IuS4reS9jeagoeWHhue7k+aenOWwmuacquehruiupCIpCiAgICAgICAgICAgIHNlbGYuX3dyaXRlX2NoZWNrZWQoaWRlbnQsVE9SUVVFX0FERFJFU1MsMCkKICAgICAgICAgICAgdW5sb2NrX2F0dGVtcHRlZD1UcnVlO3NlbGYuX3dyaXRlX2NoZWNrZWQoaWRlbnQsTE9DS19BRERSRVNTLDApCiAgICAgICAgICAgIHJlYWRfcGFpcigiYmVmb3JlIikKICAgICAgICAgICAgcmVjZWlwdFsidW5jaGFuZ2VkIl09cmVjZWlwdFsiYmVmb3JlX3Bvc2l0aW9uIl09PTIwNDgKICAgICAgICAgICAgaWYgbm90IHJlY2VpcHRbInVuY2hhbmdlZCJdOgogICAgICAgICAgICAgICAgcmVjZWlwdFsibmVlZHNfcmVjYWxpYnJhdGlvbiJdPVRydWUKICAgICAgICAgICAgICAgIHJlY2VpcHRbImNhbGlicmF0aW9uX2ludmFsaWRhdGlvbiJdPXNlbGYuY2FsaWJyYXRpb25faW52YWxpZGF0b3IoaWRlbnQpCiAgICAgICAgICAgICAgICBzZWxmLl9yZXF1aXJlX3N0b3BwZWQoKQogICAgICAgICAgICAgICAgcmVjZWlwdC51cGRhdGUoY29tbWFuZF9zZW50PVRydWUsY29tbWFuZF9jb3VudD0xLG5lZWRzX3JlY2FsaWJyYXRpb249VHJ1ZSkKICAgICAgICAgICAgICAgIHRyeTpzZWxmLmJ1cy5jYWxpYnJhdGVfY2VudGVyKGlkZW50KTtyZWNlaXB0WyJhY2tfcmVjZWl2ZWQiXT1UcnVlCiAgICAgICAgICAgICAgICBleGNlcHQgQnVzVGltZW91dDpyZWNlaXB0WyJhY2tfcmVjZWl2ZWQiXT1GYWxzZQogICAgICAgICAgICBkZWFkbGluZT1zZWxmLmNsb2NrKCkrLjA4CiAgICAgICAgICAgIHdoaWxlIFRydWU6CiAgICAgICAgICAgICAgICB0cnk6cmVhZF9wYWlyKCdhZnRlcicpCiAgICAgICAgICAgICAgICBleGNlcHQgQnVzVGltZW91dDoKICAgICAgICAgICAgICAgICAgICBpZiBzZWxmLmNsb2NrKCk+PWRlYWRsaW5lOnJhaXNlCiAgICAgICAgICAgICAgICAgICAgY29udGludWUKICAgICAgICAgICAgICAgIGlmIChyZWNlaXB0LmdldCgnYWZ0ZXJfcG9zaXRpb24nKT09MjA0OCBhbmQKICAgICAgICAgICAgICAgICAgICAgICAgKHJlY2VpcHRbJ3VuY2hhbmdlZCddIG9yIHJlY2VpcHQuZ2V0KCdhZnRlcl9vZmZzZXQnKSE9cmVjZWlwdC5nZXQoJ2JlZm9yZV9vZmZzZXQnKSkpOmJyZWFrCiAgICAgICAgICAgICAgICBpZiBzZWxmLmNsb2NrKCk+PWRlYWRsaW5lOmJyZWFrCiAgICAgICAgICAgICAgICB0aW1lLnNsZWVwKC4wMDEpICAjIFJlYWQtb25seSBzZXR0bGluZyBwb2xsLCBvbmx5IHdoaWxlIGZlZWRiYWNrIGlzIG5vdCByZWFkeS4KICAgICAgICBleGNlcHQgRXhjZXB0aW9uIGFzIGV4Yzpwcm9ibGVtPWV4YwogICAgICAgIGZpbmFsbHk6CiAgICAgICAgICAgIGlmIHVubG9ja19hdHRlbXB0ZWQgYW5kIG5vdCBzZWxmLmVuZGVkOgogICAgICAgICAgICAgICAgdHJ5OgogICAgICAgICAgICAgICAgICAgIHNlbGYuX3JlcXVpcmVfc3RvcHBlZCgpCiAgICAgICAgICAgICAgICAgICAgdHJ5OnNlbGYuYnVzLndyaXRlKGlkZW50LExPQ0tfQUREUkVTUywxKQogICAgICAgICAgICAgICAgICAgIGV4Y2VwdCBCdXNUaW1lb3V0OnBhc3MKICAgICAgICAgICAgICAgICAgICByZWNlaXB0WyJyZWxvY2tlZCJdPXNlbGYuYnVzLnJlYWQoaWRlbnQsTE9DS19BRERSRVNTLDEpPT1iIlx4MDEiCiAgICAgICAgICAgICAgICAgICAgcmVjZWlwdFsidG9ycXVlX29mZiJdPXNlbGYuYnVzLnJlYWQoaWRlbnQsVE9SUVVFX0FERFJFU1MsMSk9PWIiXHgwMCIKICAgICAgICAgICAgICAgICAgICByZWFkX3BhaXIoInJlbG9ja2VkX2FmdGVyIikKICAgICAgICAgICAgICAgIGV4Y2VwdCBFeGNlcHRpb24gYXMgZXhjOgogICAgICAgICAgICAgICAgICAgIGlmIHByb2JsZW0gaXMgTm9uZTpwcm9ibGVtPWV4YwogICAgICAgIHZlcmlmaWVkPShwcm9ibGVtIGlzIE5vbmUgYW5kIHJlY2VpcHRbInJlbG9ja2VkIl0gYW5kIHJlY2VpcHRbInRvcnF1ZV9vZmYiXQogICAgICAgICAgICBhbmQgcmVjZWlwdC5nZXQoImFmdGVyX3Bvc2l0aW9uIik9PTIwNDggYW5kIHJlY2VpcHQuZ2V0KCJyZWxvY2tlZF9hZnRlcl9wb3NpdGlvbiIpPT0yMDQ4CiAgICAgICAgICAgIGFuZCByZWNlaXB0LmdldCgiYWZ0ZXJfb2Zmc2V0Iik9PXJlY2VpcHQuZ2V0KCJyZWxvY2tlZF9hZnRlcl9vZmZzZXQiKQogICAgICAgICAgICBhbmQgKHJlY2VpcHRbInVuY2hhbmdlZCJdIG9yIHJlY2VpcHQuZ2V0KCJhZnRlcl9vZmZzZXQiKSE9cmVjZWlwdC5nZXQoImJlZm9yZV9vZmZzZXQiKSkpCiAgICAgICAgcmVjZWlwdFsidmVyaWZpZWQiXT12ZXJpZmllZAogICAgICAgIGlmIG5vdCB2ZXJpZmllZDoKICAgICAgICAgICAgcmVjZWlwdFsidW5jZXJ0YWluIl09cmVjZWlwdFsiY29tbWFuZF9zZW50Il0KICAgICAgICAgICAgcmVjZWlwdFsiZXJyb3IiXT0oIuS4reS9jeagoeWHhuaJp+ihjOe7k+aenOWwmuacquehruiupO+8jOacquiHquWKqOmHjeWPkSAweDBC77yb6K+35YWI6YeN5paw6K+75Y+W5L2N572u5LiO5YGP56e777yM5b+F6KaB5pe25pat55S15aSN5p+lIgogICAgICAgICAgICAgICAgaWYgcmVjZWlwdFsiY29tbWFuZF9zZW50Il0gZWxzZSAi5Lit5L2N5qCh5YeG5pyq5omn6KGM77yb6K+35qOA5p+l6K6+5aSH5LiO5qCH5a6a5L+d5oqk5ZCO6YeN6K+VIikKICAgICAgICAgICAgaWYgbm90IHJlY2VpcHRbInJlbG9ja2VkIl06cmVjZWlwdFsiZXJyb3IiXSs9Iu+8m0VFUFJPTSDlm57plIHnirbmgIHmnKrnoa7orqQiCiAgICAgICAgICAgIGlmIHByb2JsZW0gaXMgbm90IE5vbmU6cmVjZWlwdFsiZXJyb3IiXSs9Iu+8miIrc3RyKHByb2JsZW0pCiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IocmVjZWlwdFsiZXJyb3IiXSw1MDMsdW5jZXJ0YWluPXJlY2VpcHRbInVuY2VydGFpbiJdLGNlbnRlcl9yZWNlaXB0PXJlY2VpcHQpCiAgICAgICAgaW5mby51cGRhdGUocG9zaXRpb25fcmF3PXJlY2VpcHRbJ2FmdGVyX3Bvc2l0aW9uX3JhdyddLG9mZnNldF9yYXc9cmVjZWlwdFsnYWZ0ZXJfb2Zmc2V0X3JhdyddLHRvcnF1ZV9vbj1GYWxzZSkKICAgICAgICBpbmZvLnBvcCgncG9zaXRpb25fZXJyb3InLE5vbmUpO3NlbGYucG9zaXRpb25fZmFpbGVkLmRpc2NhcmQoaWRlbnQpCiAgICAgICAgaWYgc2VsZWN0ZWQ6c2VsZi5zY2FuX3Byb2dyZXNzLnVwZGF0ZShyZXF1aXJlc19yZXNjYW49RmFsc2UsaW52YWxpZGF0aW9uX3JlYXNvbj0iIikKICAgICAgICBlbHNlOnNlbGYuX3JlZnJlc2hfZGV2aWNlcyhyb3dzKQogICAgICAgIHJldHVybiByZWNlaXB0CgogICAgZGVmIHZlcmlmeV9jaGFpbihzZWxmKToKICAgICAgICBzZWxmLmNoYWluID0gTm9uZQogICAgICAgIG1pc3NpbmcsIGNoZWNrZWQgPSBbXSwgW10KICAgICAgICBmb3IgaWRlbnQgaW4gU0VSVk9fSURTOgogICAgICAgICAgICB0cnk6CiAgICAgICAgICAgICAgICBzZWxmLmJ1cy5waW5nKGlkZW50KQogICAgICAgICAgICAgICAgaW5mbyA9IHNlbGYuX3JlYWRfZGV2aWNlX2luZm8oaWRlbnQpCiAgICAgICAgICAgICAgICBpZiBpbmZvLmdldCgia2luZCIpICE9ICJzZXJ2byIgb3Igbm90IGluZm8uZ2V0KCJpZGVudGl0eV92ZXJpZmllZCIpOgogICAgICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuiIteacuui6q+S7veaIlue8luWPt+ivu+WbnuS4jeWMuemFjSIpCiAgICAgICAgICAgICAgICBzZWxmLl9yZW1lbWJlcl9udW1iZXJlZChpbmZvLCJjaGFpbl9pZGVudGl0eSIpCiAgICAgICAgICAgIGV4Y2VwdCBNYWludGVuYW5jZUVycm9yOgogICAgICAgICAgICAgICAgbWlzc2luZy5hcHBlbmQoaWRlbnQpCiAgICAgICAgICAgIGVsc2U6CiAgICAgICAgICAgICAgICBjaGVja2VkLmFwcGVuZChpZGVudCkKICAgICAgICB0cnk6IGltdV9wcmVzZW50ID0gc2VsZi5idXMucmVhZChJTVVfSUQsIDAsIDUpID09IElNVV9JREVOVElUWQogICAgICAgIGV4Y2VwdCBNYWludGVuYW5jZUVycm9yOiBpbXVfcHJlc2VudCA9IEZhbHNlCiAgICAgICAgc2VsZi5jaGFpbiA9IHsibnVtYmVyaW5nX3ZlcmlmaWVkIjogbm90IG1pc3NpbmcgYW5kIGltdV9wcmVzZW50LCAibWlzc2luZ19pZHMiOiBtaXNzaW5nLAogICAgICAgICAgICAgICAgICAgICAgImltdV9wcmVzZW50IjogaW11X3ByZXNlbnQsICJjaGVja2VkX2lkcyI6IGNoZWNrZWQsCiAgICAgICAgICAgICAgICAgICAgICAiY2hlY2tlZF9hdCI6IHRpbWUudGltZSgpfQoKICAgIGRlZiBfcmVhZF9pbXUoc2VsZik6CiAgICAgICAgc3RhcnRlZCA9IHNlbGYuY2xvY2soKQogICAgICAgIHJhdyA9IHNlbGYuYnVzLnJlYWQoSU1VX0lELCBJTVVfRElBR05PU1RJQ19BRERSRVNTLCBJTVVfRElBR05PU1RJQ19MRU5HVEgpCiAgICAgICAgc2FtcGxlID0gZGVjb2RlX2ltdShyYXcpCiAgICAgICAgc2FtcGxlWyJ0cmFuc2FjdGlvbl9tcyJdID0gKHNlbGYuY2xvY2soKS1zdGFydGVkKSoxMDAwCiAgICAgICAgaWYgc2FtcGxlWyJhZ2VfbXMiXSArIHNhbXBsZVsidHJhbnNhY3Rpb25fbXMiXSA+IDUwOgogICAgICAgICAgICBzYW1wbGUudXBkYXRlKHN0YXR1cz0ic3RhbGUiLCByZWFkeT1GYWxzZSwgcmVhc29uPSJJTVUg5qC35pys5bey6L+H5pyfIikKICAgICAgICBzZWxmLmltdV9zYW1wbGVfaWQgKz0gMQogICAgICAgIHNlbGYuaW11X3JlYWRfdGltZXMuYXBwZW5kKHNlbGYuY2xvY2soKSkKICAgICAgICBpZiBzYW1wbGVbInNlcXVlbmNlIl0gPT0gc2VsZi5pbXVfbGFzdF9zZXF1ZW5jZToKICAgICAgICAgICAgc2VsZi5pbXVfc3RhbGUgKz0gMQogICAgICAgICAgICBzZWxmLmltdV9kdXBsaWNhdGVzICs9IDEKICAgICAgICBlbHNlOgogICAgICAgICAgICBzZWxmLmltdV9zdGFsZSA9IDAKICAgICAgICAgICAgc2VsZi5pbXVfdGltZXMuYXBwZW5kKHNlbGYuY2xvY2soKSkKICAgICAgICAgICAgaWYgc2VsZi5pbXVfbGFzdF9zZXF1ZW5jZSBpcyBub3QgTm9uZToKICAgICAgICAgICAgICAgIGRlbHRhID0gKHNhbXBsZVsic2VxdWVuY2UiXSAtIHNlbGYuaW11X2xhc3Rfc2VxdWVuY2UpICYgMHhmZmZmZmZmZgogICAgICAgICAgICAgICAgaWYgMSA8IGRlbHRhIDwgMHg4MDAwMDAwMDoKICAgICAgICAgICAgICAgICAgICBzZWxmLmltdV9zZXF1ZW5jZV9nYXBzICs9IGRlbHRhLTEKICAgICAgICBzZWxmLmltdV9sYXN0X3NlcXVlbmNlID0gc2FtcGxlWyJzZXF1ZW5jZSJdCiAgICAgICAgaWYgc2VsZi5pbXVfc3RhbGUgPj0gMzoKICAgICAgICAgICAgc2FtcGxlLnVwZGF0ZShzdGF0dXM9InN0YWxlIiwgcmVhZHk9RmFsc2UsIHJlYXNvbj0iSU1VIOagt+acrOW6j+WPt+WBnOatouabtOaWsCIpCiAgICAgICAgaWYgc2FtcGxlWyJzdGF0dXMiXSAhPSAibGl2ZSI6CiAgICAgICAgICAgIGZvciBrZXkgaW4gKCJyb2xsX2RlZyIsICJwaXRjaF9kZWciLCAiZ3Jhdml0eSIsICJneXJvIiwgInF1YXQiKToKICAgICAgICAgICAgICAgIHNhbXBsZVtrZXldID0gTm9uZQogICAgICAgIHJhdGUgPSAoKGxlbihzZWxmLmltdV90aW1lcyktMSkvKHNlbGYuaW11X3RpbWVzWy0xXS1zZWxmLmltdV90aW1lc1swXSkKICAgICAgICAgICAgICAgIGlmIGxlbihzZWxmLmltdV90aW1lcykgPiAxIGFuZCBzZWxmLmltdV90aW1lc1stMV0gPiBzZWxmLmltdV90aW1lc1swXSBlbHNlIDAuMCkKICAgICAgICBwb2xsX3JhdGUgPSAoKGxlbihzZWxmLmltdV9yZWFkX3RpbWVzKS0xKS8oc2VsZi5pbXVfcmVhZF90aW1lc1stMV0tc2VsZi5pbXVfcmVhZF90aW1lc1swXSkKICAgICAgICAgICAgICAgICAgICAgaWYgbGVuKHNlbGYuaW11X3JlYWRfdGltZXMpID4gMSBhbmQgc2VsZi5pbXVfcmVhZF90aW1lc1stMV0gPiBzZWxmLmltdV9yZWFkX3RpbWVzWzBdIGVsc2UgMC4wKQogICAgICAgIHNhbXBsZS51cGRhdGUoc2FtcGxlX2lkPXNlbGYuaW11X3NhbXBsZV9pZCwgcmVmcmVzaF9oej1yYXRlLCBwb2xsX2h6PXBvbGxfcmF0ZSwKICAgICAgICAgICAgICAgICAgICAgIHRhcmdldF9oej0xL0lNVV9QT0xMX1NFQ09ORFMsIHN0cmVhbV9oej0xL0lNVV9TVFJFQU1fU0VDT05EUywKICAgICAgICAgICAgICAgICAgICAgIGR1cGxpY2F0ZV9yZWFkcz1zZWxmLmltdV9kdXBsaWNhdGVzLCBzZXF1ZW5jZV9nYXBfdG90YWw9c2VsZi5pbXVfc2VxdWVuY2VfZ2FwcywKICAgICAgICAgICAgICAgICAgICAgIHNlcXVlbmNlX2dhcF9ub3RlPSJGVDYg5bqP5Y+36Leo6LaK5YyF5ZCr5pyq6L2u6K+i55qE6J6N5ZCI5qC35pys77yM5LiN562J5LqO5Liy5Y+j5Lii5YyFIiwKICAgICAgICAgICAgICAgICAgICAgIGNvbnNlY3V0aXZlX3N0YWxlX2Jsb2Nrcz1zZWxmLmltdV9zdGFsZSwKICAgICAgICAgICAgICAgICAgICAgIGNvbW11bmljYXRpb25fZXJyb3JzPXNlbGYuaW11X2Vycm9ycywgYmFkX2NoZWNrc3Vtcz1zZWxmLmJ1cy5iYWRfY2hlY2tzdW1zKQogICAgICAgIHNlbGYuaW11LCBzZWxmLmltdV9hdCA9IHNhbXBsZSwgc2VsZi5jbG9jaygpCgogICAgZGVmIHRpY2soc2VsZik6CiAgICAgICAgaWYgc2VsZi5lbmRlZDpyZXR1cm4KICAgICAgICBub3cgPSBzZWxmLmNsb2NrKCkKICAgICAgICBpZiBub3ctc2VsZi5sYXN0X3NlZW4gPiBMRUFTRV9TRUNPTkRTIG9yIG5vdy1zZWxmLnN0YXJ0ZWQgPiBNQVhfU0VTU0lPTl9TRUNPTkRTOgogICAgICAgICAgICBzZWxmLmVycm9yID0gIue7tOaKpOS8muivneW3suWIsOacn++8jOS4suWPo+W3sumHiuaUviIKICAgICAgICAgICAgc2VsZi5lbmRfcmVhc29uID0gImxlYXNlX2V4cGlyZWQiIGlmIG5vdy1zZWxmLmxhc3Rfc2VlbiA+IExFQVNFX1NFQ09ORFMgZWxzZSAic2Vzc2lvbl90aW1lX2xpbWl0IgogICAgICAgICAgICBzZWxmLmVuZGVkID0gVHJ1ZQogICAgICAgICAgICBzZWxmLnN0b3Bfc2NhbihzZWxmLmVycm9yKQogICAgICAgICAgICByZXR1cm4KICAgICAgICBzdGF0ZT1GYWxzZQogICAgICAgIGlmIHNlbGYuc2VydmljZV9wcm9iZSBpcyBub3QgTm9uZTpzdGF0ZT1zZWxmLnNlcnZpY2VfcHJvYmUuc3RhdGUoKQogICAgICAgIGVsaWYgbm93LXNlbGYubGFzdF9zZXJ2aWNlX2NoZWNrID49IC41OgogICAgICAgICAgICBzZWxmLmxhc3Rfc2VydmljZV9jaGVjayA9IG5vdwogICAgICAgICAgICBzdGF0ZT1zZWxmLnNlcnZpY2VfY2hlY2soKVsicm9ib3RkX3J1bm5pbmciXQogICAgICAgIGlmIHN0YXRlIGlzIG5vdCBGYWxzZToKICAgICAgICAgICAgc2VsZi5lbmRlZCA9IFRydWUKICAgICAgICAgICAgc2VsZi5lbmRfcmVhc29uID0gInJvYm90ZF9zdGFydGVkIiBpZiBzdGF0ZSBpcyBUcnVlIGVsc2UgJ3NlcnZpY2Vfc3RhdGVfdW5rbm93bicKICAgICAgICAgICAgc2VsZi5lcnJvciA9ICLmnLrlmajkurrmnI3liqHlt7LlkK/liqjvvIznu7TmiqTmtYvor5Xlt7LlgZzmraIiIGlmIHN0YXRlIGlzIFRydWUgZWxzZSAn5peg5rOV56Gu6K6k5py65Zmo5Lq65pyN5Yqh54q25oCB77yM57u05oqk5rWL6K+V5bey5YGc5q2iJwogICAgICAgICAgICBzZWxmLnN0b3Bfc2NhbihzZWxmLmVycm9yKQogICAgICAgICAgICByZXR1cm4KICAgICAgICBpZiBzZWxmLnNjYW5fcnVubmluZzoKICAgICAgICAgICAgc2VsZi5fc2Nhbl9zdGVwKCkKICAgICAgICBlbGlmIChzZWxmLm1vZGU9PSdudW1iZXJpbmcnIGFuZCBzZWxmLnNjYW5fcHJvZ3Jlc3MuZ2V0KCdjb21wbGV0ZWQnKSBpcyBUcnVlCiAgICAgICAgICAgICAgICBhbmQgc2VsZi5zY2FuX3Byb2dyZXNzLmdldCgncmVxdWlyZXNfcmVzY2FuJykgaXMgRmFsc2UpOgogICAgICAgICAgICBzZWxmLl9zYW1wbGVfcG9zaXRpb24obm93KQogICAgICAgIGlmIHNlbGYuaW11X3J1bm5pbmcgYW5kIChzZWxmLmltdV90aWNrIGlzIE5vbmUgb3Igbm93ID49IHNlbGYuaW11X3RpY2spOgogICAgICAgICAgICBkdWUgPSBub3cgaWYgc2VsZi5pbXVfdGljayBpcyBOb25lIGVsc2Ugc2VsZi5pbXVfdGljawogICAgICAgICAgICBzZWxmLmltdV90aWNrID0gZHVlICsgKGludChtYXgoMCwgbm93LWR1ZSkvSU1VX1BPTExfU0VDT05EUykrMSkqSU1VX1BPTExfU0VDT05EUwogICAgICAgICAgICB0cnk6IHNlbGYuX3JlYWRfaW11KCkKICAgICAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbiBhcyBwcm9ibGVtOgogICAgICAgICAgICAgICAgc2VsZi5pbXVfZXJyb3JzICs9IDEKICAgICAgICAgICAgICAgIHNlbGYuaW11X3NhbXBsZV9pZCArPSAxCiAgICAgICAgICAgICAgICBzZWxmLmltdSA9IGJsYW5rX2ltdSgiZXJyb3IiLCBzdHIocHJvYmxlbSkpCiAgICAgICAgICAgICAgICBzZWxmLmltdS51cGRhdGUoc2FtcGxlX2lkPXNlbGYuaW11X3NhbXBsZV9pZCwgY29tbXVuaWNhdGlvbl9lcnJvcnM9c2VsZi5pbXVfZXJyb3JzLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIGJhZF9jaGVja3N1bXM9c2VsZi5idXMuYmFkX2NoZWNrc3VtcywgdGFyZ2V0X2h6PTEvSU1VX1BPTExfU0VDT05EUywKICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICBzdHJlYW1faHo9MS9JTVVfU1RSRUFNX1NFQ09ORFMpCiAgICAgICAgICAgICAgICBzZWxmLmltdV9hdCA9IHNlbGYuY2xvY2soKQogICAgICAgICAgICBmaW5pc2hlZCA9IHNlbGYuY2xvY2soKQogICAgICAgICAgICBpZiBzZWxmLmltdV90aWNrIDw9IGZpbmlzaGVkOgogICAgICAgICAgICAgICAgc2VsZi5pbXVfdGljayArPSAoaW50KChmaW5pc2hlZC1zZWxmLmltdV90aWNrKS9JTVVfUE9MTF9TRUNPTkRTKSsxKSpJTVVfUE9MTF9TRUNPTkRTCgogICAgZGVmIGhhbmRsZShzZWxmLCByZXF1ZXN0KToKICAgICAgICBhY3Rpb24gPSByZXF1ZXN0LmdldCgiYWN0aW9uIikKICAgICAgICBpZiBzZWxmLmVuZGVkIGFuZCBhY3Rpb24gIT0gInN0YXR1cyI6CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoKHNlbGYuZXJyb3Igb3IgIue7tOaKpOS8muivneW3sue7k+adnyIpKyLvvJvmnKzmrKHmk43kvZzmnKrmiafooYzvvIzor7fph43mlrDov5vlhaUiLCA0MDksCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgcmVhc29uX2NvZGU9c2VsZi5lbmRfcmVhc29uIG9yICJzZXNzaW9uX2VuZGVkIikKICAgICAgICBpZiBhY3Rpb24gPT0gInN0YXR1cyI6CiAgICAgICAgICAgIG93bmVkID0gaXNpbnN0YW5jZShyZXF1ZXN0LmdldCgidG9rZW4iKSwgc3RyKSBhbmQgc2VjcmV0cy5jb21wYXJlX2RpZ2VzdChyZXF1ZXN0WyJ0b2tlbiJdLCBzZWxmLnRva2VuKQogICAgICAgICAgICBpZiBvd25lZDogc2VsZi5sYXN0X3NlZW4gPSBzZWxmLmNsb2NrKCkKICAgICAgICAgICAgcmV0dXJuIHNlbGYuc25hcHNob3Qob3duZWQpCiAgICAgICAgc2VsZi5fY2hlY2tfb3duZXIocmVxdWVzdCkKICAgICAgICBpZiBhY3Rpb24hPSdlbmQnIGFuZCBzZWxmLnNlcnZpY2VfcHJvYmUgaXMgbm90IE5vbmU6CiAgICAgICAgICAgIGtub3duPXNlbGYuc2VydmljZV9wcm9iZS5zdGF0ZSgpCiAgICAgICAgICAgIGlmIGtub3duIGlzIG5vdCBGYWxzZTpzZWxmLl9yZXF1aXJlX3N0b3BwZWQoa25vd24pCiAgICAgICAgaWYgc2VsZi5zY2FuX3J1bm5pbmcgYW5kIGFjdGlvbiBub3QgaW4gKCJzY2FuLXN0b3AiLCJlbmQiKToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5omr5o+P5q2j5Zyo6L+b6KGM77yM6K+35YWI5YGc5q2i5omr5o+P5YaN5omn6KGM5YW25LuW57u05oqk5pON5L2cIiw0MDksCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgcmVhc29uX2NvZGU9InNjYW5fcnVubmluZyIpCiAgICAgICAgc2VsZi5lcnJvciA9ICIiCiAgICAgICAgaWYgYWN0aW9uID09ICJlbmQiOgogICAgICAgICAgICBzZWxmLmNsb3NlKCkKICAgICAgICBlbGlmIGFjdGlvbiBpbiAoInNjYW4iLCAic2Nhbi1zdG9wIiwgIndyaXRlIiwgInZlcmlmeS1jaGFpbiIsICJjZW50ZXItY2FsaWJyYXRlIik6CiAgICAgICAgICAgIGlmIHNlbGYubW9kZSAhPSAibnVtYmVyaW5nIjoKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIue8luWPt+aTjeS9nOmcgOimgeWFiOi/m+WFpee8luWPt+e7tOaKpOaooeW8jyIsIDQwOSkKICAgICAgICAgICAgc2VsZi5pbXVfcnVubmluZyA9IEZhbHNlCiAgICAgICAgICAgIGlmIGFjdGlvbiA9PSAic2NhbiI6IHNlbGYuc2NhbigpCiAgICAgICAgICAgIGVsaWYgYWN0aW9uID09ICJzY2FuLXN0b3AiOiBzZWxmLnN0b3Bfc2NhbigpCiAgICAgICAgICAgIGVsaWYgYWN0aW9uID09ICJ3cml0ZSI6IHNlbGYud3JpdGVfaWQocmVxdWVzdCkKICAgICAgICAgICAgZWxpZiBhY3Rpb24gPT0gImNlbnRlci1jYWxpYnJhdGUiOiBzZWxmLmNhbGlicmF0ZV9jZW50ZXIocmVxdWVzdCkKICAgICAgICAgICAgZWxzZTogc2VsZi52ZXJpZnlfY2hhaW4oKQogICAgICAgIGVsaWYgYWN0aW9uID09ICJpbXUtc3RhcnQiOgogICAgICAgICAgICBpZiBzZWxmLm1vZGUgIT0gImhhcmR3YXJlLXRlc3QiOiByYWlzZSBNYWludGVuYW5jZUVycm9yKCLor7flhYjov5vlhaXmnb/ljaHmtYvor5XmqKHlvI8iLCA0MDkpCiAgICAgICAgICAgIGlmIHNlbGYuYnVzLnJlYWQoSU1VX0lELCAwLCA1KSAhPSBJTVVfSURFTlRJVFk6CiAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLmo4DmtYvliLDnmoTorr7lpIfkuI3mmK/lvZPliY0gRlQ2IElNVe+8jOivt+aguOWvueWbuuS7tuS4juaOpee6vyIsIDQwOSkKICAgICAgICAgICAgc2VsZi5pbXVfZXJyb3JzID0gc2VsZi5pbXVfc3RhbGUgPSAwCiAgICAgICAgICAgIHNlbGYuaW11X2xhc3Rfc2VxdWVuY2UgPSBOb25lCiAgICAgICAgICAgIHNlbGYuaW11X3RpbWVzLmNsZWFyKCkKICAgICAgICAgICAgc2VsZi5pbXVfcmVhZF90aW1lcy5jbGVhcigpCiAgICAgICAgICAgIHNlbGYuaW11X2R1cGxpY2F0ZXMgPSBzZWxmLmltdV9zZXF1ZW5jZV9nYXBzID0gMAogICAgICAgICAgICBzZWxmLmltdSA9IGJsYW5rX2ltdSgid2FpdGluZyIsICLnrYnlvoUgSU1VIOaWsOmynOiejeWQiOaVsOaNriIpCiAgICAgICAgICAgIHNlbGYuaW11X3J1bm5pbmcsIHNlbGYuaW11X3RpY2sgPSBUcnVlLCBOb25lCiAgICAgICAgICAgIHNlbGYuX3JlYWRfaW11KCkKICAgICAgICAgICAgc2VsZi5pbXVfdGljayA9IHNlbGYuY2xvY2soKStJTVVfUE9MTF9TRUNPTkRTCiAgICAgICAgZWxpZiBhY3Rpb24gPT0gImltdS1zdG9wIjoKICAgICAgICAgICAgc2VsZi5pbXVfcnVubmluZywgc2VsZi5pbXVfYXQgPSBGYWxzZSwgTm9uZQogICAgICAgICAgICBzZWxmLmltdSA9IGJsYW5rX2ltdSgpCiAgICAgICAgZWxpZiBhY3Rpb24gaW4gKCJtaWMtc3RhcnQiLCAibWljLXN0b3AiLCAiZHVjay1wbGF5IiwgImR1Y2stc3RvcCIpOgogICAgICAgICAgICBpZiBzZWxmLm1vZGUgIT0gImhhcmR3YXJlLXRlc3QiOiByYWlzZSBNYWludGVuYW5jZUVycm9yKCLor7flhYjov5vlhaXmnb/ljaHmtYvor5XmqKHlvI8iLCA0MDkpCiAgICAgICAgICAgIG1ldGhvZCA9IHsibWljLXN0YXJ0IjogInN0YXJ0X21pY3JvcGhvbmUiLCAibWljLXN0b3AiOiAic3RvcF9taWNyb3Bob25lIiwKICAgICAgICAgICAgICAgICAgICAgICJkdWNrLXBsYXkiOiAicGxheV9kdWNrIiwgImR1Y2stc3RvcCI6ICJzdG9wX3NwZWFrZXIifVthY3Rpb25dCiAgICAgICAgICAgIGdldGF0dHIoc2VsZi5hdWRpb19kZXZpY2UoKSwgbWV0aG9kKSgpCiAgICAgICAgZWxzZToKICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5LiN5pSv5oyB55qE57u05oqk5pON5L2cIiwgNDAwKQogICAgICAgIHJlc3VsdD1zZWxmLnNuYXBzaG90KFRydWUpCiAgICAgICAgaWYgYWN0aW9uPT0nd3JpdGUnIGFuZCByZXF1ZXN0LmdldCgnc3dhcCcpIGlzIFRydWUgYW5kIHNlbGYucmVjZWlwdCBhbmQgbm90IHNlbGYucmVjZWlwdC5nZXQoJ3ZlcmlmaWVkJyk6CiAgICAgICAgICAgIHJlc3VsdFsnYWNjZXB0ZWQnXT1GYWxzZQogICAgICAgIHJldHVybiByZXN1bHQKCiAgICBkZWYgY2xvc2Uoc2VsZik6CiAgICAgICAgc2VsZi5lbmRfcmVhc29uID0gc2VsZi5lbmRfcmVhc29uIG9yICJlbmRlZCIKICAgICAgICBzZWxmLnN0b3Bfc2NhbihzZWxmLmVycm9yIG9yICLnu7TmiqTkvJror53lt7Lnu5PmnZ8iKQogICAgICAgIHNlbGYubnVtYmVyaW5nX2V2aWRlbmNlLmNsZWFyKCkKICAgICAgICBzZWxmLmVuZGVkLCBzZWxmLmltdV9ydW5uaW5nLCBzZWxmLmltdV9hdCA9IFRydWUsIEZhbHNlLCBOb25lCiAgICAgICAgc2VsZi5pbXUgPSBibGFua19pbXUoKQogICAgICAgIGlmIHNlbGYuc2VydmljZV9wcm9iZSBpcyBub3QgTm9uZTpzZWxmLnNlcnZpY2VfcHJvYmUuY2xvc2UoKQogICAgICAgIGlmIHNlbGYuYXVkaW86CiAgICAgICAgICAgIHNlbGYuYXVkaW8uY2xvc2UoKQoKCmRlZiBzZW5kX3JlcXVlc3QocmVxdWVzdCwgcGF0aD1TT0NLRVRfUEFUSCwgdGltZW91dD04KToKICAgIGVuY29kZWQgPSAoanNvbi5kdW1wcyhyZXF1ZXN0LCBlbnN1cmVfYXNjaWk9RmFsc2UpKyJcbiIpLmVuY29kZSgpCiAgICBpZiBsZW4oZW5jb2RlZCkgPiA4MTkyOiByYWlzZSBNYWludGVuYW5jZUVycm9yKCLnu7TmiqTor7fmsYLov4fplb8iLCA0MDApCiAgICBhY3Rpb24gPSByZXF1ZXN0LmdldCgiYWN0aW9uIikKICAgIHVuY2VydGFpbiA9IGFjdGlvbiAhPSAic3RhdHVzIgogICAgaWYgYWN0aW9uID09ICJ3cml0ZSI6CiAgICAgICAgYWR2aWNlID0gIu+8m+e8luWPt+WGmeWFpee7k+aenOWwmuacquehruiupO+8jOacquiHquWKqOmHjeWPkeOAguivt+WFiOmHjeaWsOajgOa1i+e8luWPt+W5tuehruiupOWunumZhee7k+aenO+8jOWGjeWGs+WumuaYr+WQpuaTjeS9nCIKICAgIGVsaWYgYWN0aW9uID09ICJjZW50ZXItY2FsaWJyYXRlIjoKICAgICAgICBhZHZpY2UgPSAi77yb5Lit5L2N57uT5p6c5bCa5pyq56Gu6K6k77yM5pyq6Ieq5Yqo6YeN5Y+R77yM6K+35Yu/5YaN5qyh5qCh5YeG77yM5YWI6K+75Zue5L2N572u5LiO5YGP56e7IgogICAgZWxpZiBhY3Rpb24gPT0gInN0YXR1cyI6CiAgICAgICAgYWR2aWNlID0gIu+8m+W9k+WJjee7tOaKpOeKtuaAgeacquehruiupO+8jOacquiHquWKqOmHjeWPke+8jOivt+ajgOafpei/nuaOpeWQjumHjeaWsOafpeivoiIKICAgIGVsc2U6CiAgICAgICAgYWR2aWNlID0gIu+8m+aTjeS9nOaJp+ihjOe7k+aenOWwmuacquehruiupO+8jOacquiHquWKqOmHjeWPke+8jOivt+WFiOmHjeaWsOafpeivouaIluajgOa1i+WunumZheeKtuaAgSIKICAgIGRlZiBmYWlsdXJlKG1lc3NhZ2UsIHJlYXNvbik6CiAgICAgICAgcmV0dXJuIE1haW50ZW5hbmNlRXJyb3IobWVzc2FnZSthZHZpY2UsIDUwMywgcmVhc29uX2NvZGU9cmVhc29uLCB1bmNlcnRhaW49dW5jZXJ0YWluKQogICAgdHJ5OgogICAgICAgIHdpdGggc29ja2V0LnNvY2tldChzb2NrZXQuQUZfVU5JWCwgc29ja2V0LlNPQ0tfU1RSRUFNKSBhcyBjb25uZWN0aW9uOgogICAgICAgICAgICBjb25uZWN0aW9uLnNldHRpbWVvdXQodGltZW91dCkKICAgICAgICAgICAgY29ubmVjdGlvbi5jb25uZWN0KHBhdGgpCiAgICAgICAgICAgIGNvbm5lY3Rpb24uc2VuZGFsbChlbmNvZGVkKQogICAgICAgICAgICB3aXRoIGNvbm5lY3Rpb24ubWFrZWZpbGUoInJiIikgYXMgcmVhZGVyOiByYXcgPSByZWFkZXIucmVhZGxpbmUoTUFYX1JFUExZX0JZVEVTKzEpCiAgICBleGNlcHQgKEZpbGVOb3RGb3VuZEVycm9yLCBDb25uZWN0aW9uUmVmdXNlZEVycm9yKToKICAgICAgICByYWlzZQogICAgZXhjZXB0IChzb2NrZXQudGltZW91dCwgVGltZW91dEVycm9yKToKICAgICAgICByYWlzZSBmYWlsdXJlKCLnrYnlvoXnu7TmiqTlm57miafotoXml7YiLCAibWFpbnRlbmFuY2VfcmVwbHlfdGltZW91dCIpIGZyb20gTm9uZQogICAgZXhjZXB0IE9TRXJyb3I6CiAgICAgICAgcmFpc2UgZmFpbHVyZSgi57u05oqk6L+e5o6l5Zyo6L+U5Zue5Zue5omn5YmN5Lit5patIiwgIm1haW50ZW5hbmNlX3JlcGx5X2Rpc2Nvbm5lY3RlZCIpIGZyb20gTm9uZQogICAgaWYgbm90IHJhdzoKICAgICAgICByYWlzZSBmYWlsdXJlKCLnu7TmiqTnqIvluo/lhbPpl63kuobov57mjqXvvIzmnKrmlLbliLDlm57miaciLCAibWFpbnRlbmFuY2VfcmVwbHlfZW9mIikKICAgIGlmIGxlbihyYXcpID4gTUFYX1JFUExZX0JZVEVTOgogICAgICAgIHJhaXNlIGZhaWx1cmUoIue7tOaKpOWbnuaJp+i2hei/hyA2NCBLaUIg6ZW/5bqm6ZmQ5Yi2IiwgIm1haW50ZW5hbmNlX3JlcGx5X3Rvb19sYXJnZSIpCiAgICBpZiBub3QgcmF3LmVuZHN3aXRoKGIiXG4iKToKICAgICAgICByYWlzZSBmYWlsdXJlKCLnu7TmiqTlm57miaflnKjnu5PmnZ/liY3mlq3lvIDvvIjmlLbliLAgJWQg5a2X6IqC77yJIiAlIGxlbihyYXcpLCAibWFpbnRlbmFuY2VfcmVwbHlfdHJ1bmNhdGVkIikKICAgIHRyeTogcmVzdWx0ID0ganNvbi5sb2FkcyhyYXcpCiAgICBleGNlcHQgKFZhbHVlRXJyb3IsIFVuaWNvZGVFcnJvcik6CiAgICAgICAgcmFpc2UgZmFpbHVyZSgi57u05oqk5Zue5omn5LiN5piv5pyJ5pWIIEpTT04iLCAibWFpbnRlbmFuY2VfcmVwbHlfanNvbiIpIGZyb20gTm9uZQogICAgaWYgbm90IGlzaW5zdGFuY2UocmVzdWx0LCBkaWN0KToKICAgICAgICByYWlzZSBmYWlsdXJlKCLnu7TmiqTlm57miafkuI3mmK/lr7nosaEiLCAibWFpbnRlbmFuY2VfcmVwbHlfdHlwZSIpCiAgICByZXR1cm4gcmVzdWx0CgoKZGVmIHNlcnZlX3Nlc3Npb24oc2Vzc2lvbiwgc2VydmVyKToKICAgICIiIk9uZSBVQVJUIG93bmVyOyBub25ibG9ja2luZyBib3VuZGVkIGNsaWVudHMgY2Fubm90IGRlbGF5IHRoZSBzYW1wbGVyLgoKICAgIFN1YnNjcmliZXJzIGRvIG5vdCByZW5ldyB0aGUgbGVhc2UuIE9ubHkgYXV0aGVudGljYXRlZCBjb250cm9sL3N0YXR1cyBjYWxscwogICAgZG8gc287IGEgZm9yZ290dGVuIFNTSCBzdHJlYW0gdGhlcmVmb3JlIHN0aWxsIGV4cGlyZXMgYW5kIHJlbGVhc2VzIHRoZSBidXMuCiAgICAiIiIKICAgIGNsaWVudHMgPSB7fQogICAgaWYgc2Vzc2lvbi5tb2RlIGluICgnaGFyZHdhcmUtdGVzdCcsJ251bWJlcmluZycpOnNlc3Npb24uc2VydmljZV9wcm9iZT1TZXJ2aWNlUHJvYmUobGFtYmRhOnNlc3Npb24uc2VydmljZV9jaGVjaygpKQogICAgZGVmIGRyb3AoY29ubmVjdGlvbik6CiAgICAgICAgY2xpZW50cy5wb3AoY29ubmVjdGlvbiwgTm9uZSkKICAgICAgICBjb25uZWN0aW9uLmNsb3NlKCkKICAgIGRlZiBlbmNvZGVkKHZhbHVlKToKICAgICAgICByZXR1cm4gKGpzb24uZHVtcHModmFsdWUsIGVuc3VyZV9hc2NpaT1GYWxzZSwgYWxsb3dfbmFuPUZhbHNlKSsiXG4iKS5lbmNvZGUoKQogICAgZGVmIHF1ZXVlX3JlcGx5KHJvdywgdmFsdWUpOgogICAgICAgIHJvd1sib3V0cHV0Il0gPSBlbmNvZGVkKHZhbHVlKQogICAgICAgIHJvd1siY2xvc2luZyJdID0gVHJ1ZQogICAgICAgIHJvd1sicmVwbHlfZGVhZGxpbmUiXSA9IHNlc3Npb24uY2xvY2soKStSRVBMWV9GTFVTSF9TRUNPTkRTCiAgICBkZWYgYWNjb3VudF9idXN5KHN0YXJ0ZWQsIG93bmVyPU5vbmUpOgogICAgICAgIGVsYXBzZWQgPSBtYXgoMC4wLCBzZXNzaW9uLmNsb2NrKCktc3RhcnRlZCkKICAgICAgICBmb3IgY29ubmVjdGlvbiwgcGVuZGluZyBpbiBjbGllbnRzLml0ZW1zKCk6CiAgICAgICAgICAgIGlmIGNvbm5lY3Rpb24gaXMgb3duZXIgb3IgcGVuZGluZ1sic3Vic2NyaWJlZCJdOiBjb250aW51ZQogICAgICAgICAgICBpZiBwZW5kaW5nWyJjbG9zaW5nIl06IHBlbmRpbmdbInJlcGx5X2RlYWRsaW5lIl0gKz0gZWxhcHNlZAogICAgICAgICAgICBlbHNlOiBwZW5kaW5nWyJyZWNlaXZlX2RlYWRsaW5lIl0gKz0gZWxhcHNlZAogICAgdHJ5OgogICAgICAgIHdoaWxlIFRydWU6CiAgICAgICAgICAgIGlmIG5vdCBzZXNzaW9uLmVuZGVkOgogICAgICAgICAgICAgICAgc3RhcnRlZCA9IHNlc3Npb24uY2xvY2soKQogICAgICAgICAgICAgICAgdHJ5OiBzZXNzaW9uLnRpY2soKQogICAgICAgICAgICAgICAgZmluYWxseTogYWNjb3VudF9idXN5KHN0YXJ0ZWQpCiAgICAgICAgICAgIGlmIHNlc3Npb24uZW5kZWQ6CiAgICAgICAgICAgICAgICBmb3IgY29ubmVjdGlvbiwgcm93IGluIGxpc3QoY2xpZW50cy5pdGVtcygpKToKICAgICAgICAgICAgICAgICAgICBpZiByb3dbInN1YnNjcmliZWQiXToKICAgICAgICAgICAgICAgICAgICAgICAgZHJvcChjb25uZWN0aW9uKQogICAgICAgICAgICAgICAgICAgIGVsaWYgbm90IHJvd1siY2xvc2luZyJdOgogICAgICAgICAgICAgICAgICAgICAgICBxdWV1ZV9yZXBseShyb3csIHsiZXJyb3IiOnNlc3Npb24uZXJyb3Igb3IgIue7tOaKpOS8muivneW3sue7k+adn++8jOivt+mHjeaWsOi/m+WFpSIsCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAiY29kZSI6NDA5LCAicmVhc29uX2NvZGUiOnNlc3Npb24uZW5kX3JlYXNvbiBvciAic2Vzc2lvbl9lbmRlZCJ9KQogICAgICAgICAgICAgICAgaWYgbm90IGNsaWVudHM6IGJyZWFrCiAgICAgICAgICAgIG5vdyA9IHNlc3Npb24uY2xvY2soKQogICAgICAgICAgICBmb3IgY29ubmVjdGlvbiwgcm93IGluIGxpc3QoY2xpZW50cy5pdGVtcygpKToKICAgICAgICAgICAgICAgIGlmIHJvd1siY2xvc2luZyJdOgogICAgICAgICAgICAgICAgICAgIGlmIG5vdyA+PSByb3dbInJlcGx5X2RlYWRsaW5lIl06IGRyb3AoY29ubmVjdGlvbikKICAgICAgICAgICAgICAgICAgICBjb250aW51ZQogICAgICAgICAgICAgICAgaWYgcm93WyJzdWJzY3JpYmVkIl0gYW5kIG5vdy1yb3dbImFjY2VwdGVkIl0gPiBJTVVfU1RSRUFNX0xJRkVUSU1FOgogICAgICAgICAgICAgICAgICAgIGRyb3AoY29ubmVjdGlvbik7IGNvbnRpbnVlCiAgICAgICAgICAgICAgICBpZiByb3dbInN1YnNjcmliZWQiXToKICAgICAgICAgICAgICAgICAgICBpZiBub3Qgc2Vzc2lvbi5pbXVfcnVubmluZyBvciBzZXNzaW9uLmVuZGVkOgogICAgICAgICAgICAgICAgICAgICAgICBkcm9wKGNvbm5lY3Rpb24pOyBjb250aW51ZQogICAgICAgICAgICAgICAgICAgIGVsaWYgbm90IHJvd1sib3V0cHV0Il0gYW5kIG5vdyA+PSByb3dbImVtaXR0ZWQiXToKICAgICAgICAgICAgICAgICAgICAgICAgc2FtcGxlX2lkID0gc2Vzc2lvbi5pbXUuZ2V0KCJzYW1wbGVfaWQiKQogICAgICAgICAgICAgICAgICAgICAgICBpZiBzYW1wbGVfaWQgIT0gcm93WyJzYW1wbGVfaWQiXToKICAgICAgICAgICAgICAgICAgICAgICAgICAgIGlmIHJvd1sic2FtcGxlX2lkIl0gaXMgbm90IE5vbmU6CiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgcm93WyJjb2FsZXNjZWQiXSArPSBtYXgoMCwgc2FtcGxlX2lkLXJvd1sic2FtcGxlX2lkIl0tMSkKICAgICAgICAgICAgICAgICAgICAgICAgICAgIHJvd1sic2FtcGxlX2lkIl0gPSBzYW1wbGVfaWQKICAgICAgICAgICAgICAgICAgICAgICAgICAgIGR1ZSA9IHJvd1siZW1pdHRlZCJdIG9yIG5vdwogICAgICAgICAgICAgICAgICAgICAgICAgICAgcm93WyJlbWl0dGVkIl0gPSBkdWUrKGludChtYXgoMCxub3ctZHVlKS9JTVVfU1RSRUFNX1NFQ09ORFMpKzEpKklNVV9TVFJFQU1fU0VDT05EUwogICAgICAgICAgICAgICAgICAgICAgICAgICAgcm93WyJvdXRwdXQiXSA9IGVuY29kZWQoeyJraW5kIjoiaW11IiwgKipzZXNzaW9uLmltdV9zbmFwc2hvdChUcnVlKSwKICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAic3RyZWFtX2NvYWxlc2NlZF9mcmFtZXMiOnJvd1siY29hbGVzY2VkIl19KQogICAgICAgICAgICAgICAgICAgIGlmIHJvd1sib3V0cHV0Il0gYW5kIG5vdy1yb3dbImxhc3Rfc2VudCJdID4gLjY6CiAgICAgICAgICAgICAgICAgICAgICAgIGRyb3AoY29ubmVjdGlvbikKICAgICAgICAgICAgICAgIGVsaWYgbm93ID49IHJvd1sicmVjZWl2ZV9kZWFkbGluZSJdOgogICAgICAgICAgICAgICAgICAgIHF1ZXVlX3JlcGx5KHJvdywgeyJlcnJvciI6Iue7tOaKpOivt+axguacquWcqCAyIOenkuWGheWujOaVtOmAgei+vu+8jOacquaJp+ihjOaTjeS9nCIsCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgImNvZGUiOjQwOCwgInJlYXNvbl9jb2RlIjoibWFpbnRlbmFuY2VfcmVxdWVzdF90aW1lb3V0In0pCiAgICAgICAgICAgIHRpbWVvdXQgPSAwLjAgaWYgZ2V0YXR0cihzZXNzaW9uLCJzY2FuX3J1bm5pbmciLEZhbHNlKSBlbHNlIC4wMgogICAgICAgICAgICBpZiBzZXNzaW9uLmltdV9ydW5uaW5nIGFuZCBzZXNzaW9uLmltdV90aWNrIGlzIG5vdCBOb25lOgogICAgICAgICAgICAgICAgdGltZW91dCA9IG1heCgwLjAsIG1pbih0aW1lb3V0LCBzZXNzaW9uLmltdV90aWNrLXNlc3Npb24uY2xvY2soKSkpCiAgICAgICAgICAgIGlmIChub3Qgc2Vzc2lvbi5lbmRlZCBhbmQgc2Vzc2lvbi5tb2RlPT0nbnVtYmVyaW5nJyBhbmQgc2Vzc2lvbi5zY2FuX3Byb2dyZXNzLmdldCgnY29tcGxldGVkJykgaXMgVHJ1ZQogICAgICAgICAgICAgICAgICAgIGFuZCBzZXNzaW9uLnNjYW5fcHJvZ3Jlc3MuZ2V0KCdyZXF1aXJlc19yZXNjYW4nKSBpcyBGYWxzZSk6CiAgICAgICAgICAgICAgICB0aW1lb3V0PW1heCgwLjAsbWluKHRpbWVvdXQsc2Vzc2lvbi5wb3NpdGlvbl9kdWUtc2Vzc2lvbi5jbG9jaygpKSkKICAgICAgICAgICAgcmVhZGVycyA9IChbXSBpZiBzZXNzaW9uLmVuZGVkIGVsc2UgW3NlcnZlcl0pK1tjIGZvciBjLHIgaW4gY2xpZW50cy5pdGVtcygpIGlmIG5vdCByWyJjbG9zaW5nIl1dCiAgICAgICAgICAgIHJlYWRhYmxlLCB3cml0YWJsZSwgXyA9IHNlbGVjdC5zZWxlY3QocmVhZGVycywKICAgICAgICAgICAgICAgIFtjIGZvciBjLHIgaW4gY2xpZW50cy5pdGVtcygpIGlmIHJbIm91dHB1dCJdXSwgW10sIHRpbWVvdXQpCiAgICAgICAgICAgIGlmIHNlcnZlciBpbiByZWFkYWJsZToKICAgICAgICAgICAgICAgIGZvciBfIGluIHJhbmdlKDgpOgogICAgICAgICAgICAgICAgICAgIHRyeTogY29ubmVjdGlvbiwgXyA9IHNlcnZlci5hY2NlcHQoKQogICAgICAgICAgICAgICAgICAgIGV4Y2VwdCBCbG9ja2luZ0lPRXJyb3I6IGJyZWFrCiAgICAgICAgICAgICAgICAgICAgaWYgbGVuKGNsaWVudHMpID49IDE2OgogICAgICAgICAgICAgICAgICAgICAgICBjb25uZWN0aW9uLmNsb3NlKCk7IGNvbnRpbnVlCiAgICAgICAgICAgICAgICAgICAgY29ubmVjdGlvbi5zZXRibG9ja2luZyhGYWxzZSkKICAgICAgICAgICAgICAgICAgICBjbGllbnRzW2Nvbm5lY3Rpb25dID0geyJpbnB1dCI6Ynl0ZWFycmF5KCksICJvdXRwdXQiOmIiIiwgInN1YnNjcmliZWQiOkZhbHNlLAogICAgICAgICAgICAgICAgICAgICAgICAiYWNjZXB0ZWQiOnNlc3Npb24uY2xvY2soKSwgImVtaXR0ZWQiOjAuMCwgInNhbXBsZV9pZCI6Tm9uZSwKICAgICAgICAgICAgICAgICAgICAgICAgImNvYWxlc2NlZCI6MCwgImxhc3Rfc2VudCI6c2Vzc2lvbi5jbG9jaygpLCAiY2xvc2luZyI6RmFsc2UsCiAgICAgICAgICAgICAgICAgICAgICAgICJyZXBseV9kZWFkbGluZSI6Tm9uZSwKICAgICAgICAgICAgICAgICAgICAgICAgInJlY2VpdmVfZGVhZGxpbmUiOnNlc3Npb24uY2xvY2soKStSRVFVRVNUX1JFQ0VJVkVfU0VDT05EU30KICAgICAgICAgICAgZm9yIGNvbm5lY3Rpb24gaW4gcmVhZGFibGU6CiAgICAgICAgICAgICAgICBpZiBjb25uZWN0aW9uIGlzIHNlcnZlciBvciBjb25uZWN0aW9uIG5vdCBpbiBjbGllbnRzOiBjb250aW51ZQogICAgICAgICAgICAgICAgcm93ID0gY2xpZW50c1tjb25uZWN0aW9uXQogICAgICAgICAgICAgICAgdHJ5OgogICAgICAgICAgICAgICAgICAgIHJhdyA9IGNvbm5lY3Rpb24ucmVjdig4MTkzKQogICAgICAgICAgICAgICAgICAgIGlmIG5vdCByYXc6IGRyb3AoY29ubmVjdGlvbik7IGNvbnRpbnVlCiAgICAgICAgICAgICAgICAgICAgaWYgcm93WyJzdWJzY3JpYmVkIl06IHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuiuoumYhei/nuaOpeWPquWFgeiuuOivu+WPliIsIDQwMCkKICAgICAgICAgICAgICAgICAgICByb3dbImlucHV0Il0uZXh0ZW5kKHJhdykKICAgICAgICAgICAgICAgICAgICBpZiBsZW4ocm93WyJpbnB1dCJdKSA+IDgxOTI6IHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIue7tOaKpOivt+axgui/h+mVvyIsIDQwMCkKICAgICAgICAgICAgICAgICAgICBpZiBiIlxuIiBub3QgaW4gcm93WyJpbnB1dCJdOiBjb250aW51ZQogICAgICAgICAgICAgICAgICAgIHJlcXVlc3QgPSBqc29uLmxvYWRzKGJ5dGVzKHJvd1siaW5wdXQiXSkuc3BsaXQoYiJcbiIsMSlbMF0pCiAgICAgICAgICAgICAgICAgICAgaWYgbm90IGlzaW5zdGFuY2UocmVxdWVzdCwgZGljdCk6IHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIue7tOaKpOivt+axguW/hemhu+aYr+WvueixoSIsIDQwMCkKICAgICAgICAgICAgICAgICAgICBpZiBzZXNzaW9uLmVuZGVkOgogICAgICAgICAgICAgICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKChzZXNzaW9uLmVycm9yIG9yICLnu7TmiqTkvJror53lt7Lnu5PmnZ8iKSsi77yb5pys5qyh5pON5L2c5pyq5omn6KGM77yM6K+36YeN5paw6L+b5YWlIiwgNDA5LAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIHJlYXNvbl9jb2RlPXNlc3Npb24uZW5kX3JlYXNvbiBvciAic2Vzc2lvbl9lbmRlZCIpCiAgICAgICAgICAgICAgICAgICAgaWYgcmVxdWVzdC5nZXQoImFjdGlvbiIpID09ICJpbXUtc3Vic2NyaWJlIjoKICAgICAgICAgICAgICAgICAgICAgICAgdG9rZW4gPSByZXF1ZXN0LmdldCgidG9rZW4iKQogICAgICAgICAgICAgICAgICAgICAgICBpZiBub3QgaXNpbnN0YW5jZSh0b2tlbixzdHIpIG9yIG5vdCBzZWNyZXRzLmNvbXBhcmVfZGlnZXN0KHRva2VuLHNlc3Npb24udG9rZW4pOgogICAgICAgICAgICAgICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi57u05oqk6K6i6ZiF5omA5pyJ5p2D5peg5pWIIiwgNDA5KQogICAgICAgICAgICAgICAgICAgICAgICBpZiBzZXNzaW9uLm1vZGUgIT0gImhhcmR3YXJlLXRlc3QiIG9yIG5vdCBzZXNzaW9uLmltdV9ydW5uaW5nOgogICAgICAgICAgICAgICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi6K+35YWI5byA5aeL5b2T5YmN57u05oqk5Lya6K+d55qEIElNVSDmtYvor5UiLCA0MDkpCiAgICAgICAgICAgICAgICAgICAgICAgIHJvd1sic3Vic2NyaWJlZCJdID0gVHJ1ZQogICAgICAgICAgICAgICAgICAgIGVsc2U6CiAgICAgICAgICAgICAgICAgICAgICAgIHN0YXJ0ZWQgPSBzZXNzaW9uLmNsb2NrKCkKICAgICAgICAgICAgICAgICAgICAgICAgdHJ5OiBhbnN3ZXIgPSBzZXNzaW9uLmhhbmRsZShyZXF1ZXN0KQogICAgICAgICAgICAgICAgICAgICAgICBmaW5hbGx5OiBhY2NvdW50X2J1c3koc3RhcnRlZCwgY29ubmVjdGlvbikKICAgICAgICAgICAgICAgICAgICAgICAgcXVldWVfcmVwbHkocm93LCBhbnN3ZXIpCiAgICAgICAgICAgICAgICBleGNlcHQgKEJsb2NraW5nSU9FcnJvciwgSW50ZXJydXB0ZWRFcnJvcik6IHBhc3MKICAgICAgICAgICAgICAgIGV4Y2VwdCBFeGNlcHRpb24gYXMgcHJvYmxlbToKICAgICAgICAgICAgICAgICAgICBxdWV1ZV9yZXBseShyb3csIHsiZXJyb3IiOnN0cihwcm9ibGVtKSwgImNvZGUiOmdldGF0dHIocHJvYmxlbSwiY29kZSIsNTAzKSwKICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAqKmdldGF0dHIocHJvYmxlbSwiZGV0YWlsIix7fSl9KQogICAgICAgICAgICBmb3IgY29ubmVjdGlvbiBpbiB3cml0YWJsZToKICAgICAgICAgICAgICAgIGlmIGNvbm5lY3Rpb24gbm90IGluIGNsaWVudHM6IGNvbnRpbnVlCiAgICAgICAgICAgICAgICByb3cgPSBjbGllbnRzW2Nvbm5lY3Rpb25dCiAgICAgICAgICAgICAgICB0cnk6CiAgICAgICAgICAgICAgICAgICAgc2VudCA9IGNvbm5lY3Rpb24uc2VuZChyb3dbIm91dHB1dCJdKQogICAgICAgICAgICAgICAgICAgIHJvd1sib3V0cHV0Il0gPSByb3dbIm91dHB1dCJdW3NlbnQ6XQogICAgICAgICAgICAgICAgICAgIGlmIHNlbnQ6IHJvd1sibGFzdF9zZW50Il0gPSBzZXNzaW9uLmNsb2NrKCkKICAgICAgICAgICAgICAgICAgICBpZiBub3Qgcm93WyJvdXRwdXQiXSBhbmQgcm93WyJjbG9zaW5nIl06IGRyb3AoY29ubmVjdGlvbikKICAgICAgICAgICAgICAgIGV4Y2VwdCAoQmxvY2tpbmdJT0Vycm9yLCBJbnRlcnJ1cHRlZEVycm9yKTogcGFzcwogICAgICAgICAgICAgICAgZXhjZXB0IE9TRXJyb3I6IGRyb3AoY29ubmVjdGlvbikKICAgIGZpbmFsbHk6CiAgICAgICAgZm9yIGNvbm5lY3Rpb24gaW4gbGlzdChjbGllbnRzKTogZHJvcChjb25uZWN0aW9uKQogICAgICAgIGlmIHNlc3Npb24uc2VydmljZV9wcm9iZSBpcyBub3QgTm9uZToKICAgICAgICAgICAgc2Vzc2lvbi5zZXJ2aWNlX3Byb2JlLmNsb3NlKCk7c2Vzc2lvbi5zZXJ2aWNlX3Byb2JlPU5vbmUKCgpkZWYgc3RyZWFtX2ltdShyZXF1ZXN0LCBwYXRoPVNPQ0tFVF9QQVRILCBlbWl0PU5vbmUpOgogICAgIiIiT25lIGZpbml0ZSBwcml2aWxlZ2VkIGhlbHBlciBwZXIgc3RyZWFtLCBuZXZlciBvbmUgcHJvY2VzcyBwZXIgc2FtcGxlLiIiIgogICAgZW1pdCA9IGVtaXQgb3IgKGxhbWJkYSB2YWx1ZTogcHJpbnQoanNvbi5kdW1wcyh2YWx1ZSxlbnN1cmVfYXNjaWk9RmFsc2UsYWxsb3dfbmFuPUZhbHNlKSxmbHVzaD1UcnVlKSkKICAgIHRva2VuID0gcmVxdWVzdC5nZXQoInRva2VuIikKICAgIGlmIG5vdCBpc2luc3RhbmNlKHRva2VuLHN0cikgb3IgbGVuKHRva2VuKSAhPSA2NCBvciBhbnkoYyBub3QgaW4gIjAxMjM0NTY3ODlhYmNkZWYiIGZvciBjIGluIHRva2VuKToKICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLnu7TmiqTorqLpmIXmoIfor4bml6DmlYgiLCA0MDApCiAgICBzdGFydGVkID0gdGltZS5tb25vdG9uaWMoKQogICAgd2l0aCBzb2NrZXQuc29ja2V0KHNvY2tldC5BRl9VTklYLCBzb2NrZXQuU09DS19TVFJFQU0pIGFzIGNvbm5lY3Rpb246CiAgICAgICAgY29ubmVjdGlvbi5zZXR0aW1lb3V0KDIpCiAgICAgICAgY29ubmVjdGlvbi5jb25uZWN0KHBhdGgpCiAgICAgICAgY29ubmVjdGlvbi5zZW5kYWxsKChqc29uLmR1bXBzKHsiYWN0aW9uIjoiaW11LXN1YnNjcmliZSIsInRva2VuIjp0b2tlbn0pKyJcbiIpLmVuY29kZSgpKQogICAgICAgIHdpdGggY29ubmVjdGlvbi5tYWtlZmlsZSgicmIiKSBhcyByZWFkZXI6CiAgICAgICAgICAgIHdoaWxlIFRydWU6CiAgICAgICAgICAgICAgICByYXcgPSByZWFkZXIucmVhZGxpbmUoMTYzODUpCiAgICAgICAgICAgICAgICBpZiBub3QgcmF3OiBicmVhawogICAgICAgICAgICAgICAgaWYgbGVuKHJhdyk+MTYzODQgb3Igbm90IHJhdy5lbmRzd2l0aChiIlxuIik6CiAgICAgICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigiSU1VIOiuoumYheWbnuaJp+aXoOaViCIsNTAzKQogICAgICAgICAgICAgICAgdmFsdWUgPSBqc29uLmxvYWRzKHJhdykKICAgICAgICAgICAgICAgIGlmIHZhbHVlLmdldCgiZXJyb3IiKTogcmFpc2UgTWFpbnRlbmFuY2VFcnJvcih2YWx1ZVsiZXJyb3IiXSx2YWx1ZS5nZXQoImNvZGUiLDUwMykpCiAgICAgICAgICAgICAgICBlbWl0KHZhbHVlKQogICAgICAgICAgICAgICAgaWYgbm90IHZhbHVlLmdldCgiYWN0aXZlIikgb3Igbm90IHZhbHVlLmdldCgiaW11X3J1bm5pbmciKTogYnJlYWsKICAgIGVtaXQoeyJraW5kIjoiaW11X3N0cmVhbV9lbmQiLCAicmVhc29uIjoibGlmZXRpbWUiIGlmIHRpbWUubW9ub3RvbmljKCktc3RhcnRlZCA+PSBJTVVfU1RSRUFNX0xJRkVUSU1FLTEgZWxzZSAiY2xvc2VkIn0pCiAgICByZXR1cm4geyJzdHJlYW1fY2xvc2VkIjpUcnVlfQoKCmRlZiBkYWVtb25fbWFpbihjb25maWcpOgogICAgbG9jayA9IG9wZW4oTE9DS19QQVRILCAiYSsiKQogICAgYnVzID0gc2Vzc2lvbiA9IHNlcnZlciA9IE5vbmUKICAgIG93bnNfc29ja2V0ID0gRmFsc2UKICAgIHRyeToKICAgICAgICB0cnk6IGZjbnRsLmZsb2NrKGxvY2ssIGZjbnRsLkxPQ0tfRVggfCBmY250bC5MT0NLX05CKQogICAgICAgIGV4Y2VwdCBCbG9ja2luZ0lPRXJyb3I6IHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuWFtuS7luacjeWKoeeuoeeQhuaIlue7tOaKpOaTjeS9nOato+WcqOaJp+ihjCIsIDQwOSkgZnJvbSBOb25lCiAgICAgICAgaWYgcm9ib3RkX3N0YXRlKClbInJvYm90ZF9ydW5uaW5nIl06CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuivt+WFiOWBnOatouacuuWZqOS6uuaAu+e6v+acjeWKoe+8jOWGjei/m+WFpee8luWPt+aIluadv+WNoea1i+ivlSIsIDQwOSkKICAgICAgICB0cnk6IGJ1cyA9IFNlcmlhbEJ1cyhQT1JUKQogICAgICAgIGV4Y2VwdCBPU0Vycm9yIGFzIHByb2JsZW06CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIkhBVCDkuLLlj6PkuI3lj6/ni6zljaDvvIzor7fmo4Dmn6Xlhbbku5bnqIvluo/mmK/lkKbljaDnlKjvvJoiICsgc3RyKHByb2JsZW0pLCA0MDkpIGZyb20gTm9uZQogICAgICAgIHNlc3Npb24gPSBTZXNzaW9uKGNvbmZpZywgYnVzKQogICAgICAgIGlmIFBhdGgoU09DS0VUX1BBVEgpLmV4aXN0cygpOiBvcy51bmxpbmsoU09DS0VUX1BBVEgpCiAgICAgICAgc2VydmVyID0gc29ja2V0LnNvY2tldChzb2NrZXQuQUZfVU5JWCwgc29ja2V0LlNPQ0tfU1RSRUFNKQogICAgICAgIHNlcnZlci5iaW5kKFNPQ0tFVF9QQVRIKQogICAgICAgIG93bnNfc29ja2V0ID0gVHJ1ZQogICAgICAgIG9zLmNobW9kKFNPQ0tFVF9QQVRILCAwbzYwMCkKICAgICAgICBzZXJ2ZXIubGlzdGVuKDgpCiAgICAgICAgc2VydmVyLnNldGJsb2NraW5nKEZhbHNlKQogICAgICAgIGRlZiBzdG9wKF9zaWdudW0sIF9mcmFtZSk6IHNlc3Npb24uZW5kZWQgPSBUcnVlCiAgICAgICAgZm9yIG5hbWUgaW4gKCJTSUdURVJNIiwgIlNJR0lOVCIsICJTSUdIVVAiKToKICAgICAgICAgICAgc2lnbmFsLnNpZ25hbChnZXRhdHRyKHNpZ25hbCwgbmFtZSksIHN0b3ApCiAgICAgICAgc2VydmVfc2Vzc2lvbihzZXNzaW9uLCBzZXJ2ZXIpCgogICAgZmluYWxseToKICAgICAgICBpZiBzZXNzaW9uOiBzZXNzaW9uLmNsb3NlKCkKICAgICAgICBpZiBzZXJ2ZXI6IHNlcnZlci5jbG9zZSgpCiAgICAgICAgaWYgb3duc19zb2NrZXQ6CiAgICAgICAgICAgIHRyeTogb3MudW5saW5rKFNPQ0tFVF9QQVRIKQogICAgICAgICAgICBleGNlcHQgRmlsZU5vdEZvdW5kRXJyb3I6IHBhc3MKICAgICAgICBpZiBidXM6IGJ1cy5jbG9zZSgpCiAgICAgICAgbG9jay5jbG9zZSgpCgoKZGVmIGV4ZWN1dGUocmVxdWVzdCk6CiAgICBpZiBub3QgaXNpbnN0YW5jZShyZXF1ZXN0LCBkaWN0KTogcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi57u05oqk6K+35rGC5b+F6aG75piv5a+56LGhIiwgNDAwKQogICAgYWN0aW9uID0gcmVxdWVzdC5nZXQoImFjdGlvbiIpCiAgICBpZiBhY3Rpb24gbm90IGluICgnYmVnaW4nLCdzdGF0dXMnKToKICAgICAgICB0cnk6cmV0dXJuIHNlbmRfcmVxdWVzdChyZXF1ZXN0LHRpbWVvdXQ9MTIgaWYgYWN0aW9uIGluICgnc2NhbicsJ3dyaXRlJywndmVyaWZ5LWNoYWluJywnY2VudGVyLWNhbGlicmF0ZScpIGVsc2UgNSkKICAgICAgICBleGNlcHQgKEZpbGVOb3RGb3VuZEVycm9yLENvbm5lY3Rpb25SZWZ1c2VkRXJyb3IpOgogICAgICAgICAgICBpZiBhY3Rpb249PSdlbmQnOnJldHVybiB7J2F2YWlsYWJsZSc6VHJ1ZSwnYWN0aXZlJzpGYWxzZSwnbW9kZSc6J2lkbGUnLCdpbXUnOmJsYW5rX2ltdSgpLCdhdWRpbyc6e319CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+e7tOaKpOS8muivneW3sue7k+adn++8jOivt+mHjeaWsOi/m+WFpScsNDA5KSBmcm9tIE5vbmUKICAgIHRyeToKICAgICAgICBhY3RpdmUgPSBzZW5kX3JlcXVlc3QocmVxdWVzdCBpZiBhY3Rpb249PSdzdGF0dXMnIGVsc2UgeyJhY3Rpb24iOiAic3RhdHVzIn0pCiAgICBleGNlcHQgKEZpbGVOb3RGb3VuZEVycm9yLCBDb25uZWN0aW9uUmVmdXNlZEVycm9yKToKICAgICAgICBhY3RpdmUgPSBOb25lCiAgICBpZiBhY3Rpb24gPT0gImJlZ2luIjoKICAgICAgICBpZiBhY3RpdmUgYW5kIGFjdGl2ZS5nZXQoImFjdGl2ZSIpOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLlt7LmnInkuK3mjqfmraPlnKjov5vooYznvJblj7fmiJbmnb/ljaHmtYvor5XvvIzor7flhYjpgIDlh7ror6XkvJror50iLCA0MDkpCiAgICAgICAgaWYgcmVxdWVzdC5nZXQoIm1vZGUiKSBub3QgaW4gKCJudW1iZXJpbmciLCAiaGFyZHdhcmUtdGVzdCIpOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLnu7TmiqTmqKHlvI/ml6DmlYgiLCA0MDApCiAgICAgICAgdG9rZW4gPSByZXF1ZXN0LmdldCgidG9rZW4iLCAiIikKICAgICAgICBpZiBub3QgaXNpbnN0YW5jZSh0b2tlbiwgc3RyKSBvciBsZW4odG9rZW4pICE9IDY0IG9yIGFueShjIG5vdCBpbiAiMDEyMzQ1Njc4OWFiY2RlZiIgZm9yIGMgaW4gdG9rZW4pOgogICAgICAgICAgICByYWlzZSBNYWludGVuYW5jZUVycm9yKCLnu7TmiqTkvJror53moIfor4bml6DmlYgiLCA0MDApCiAgICAgICAgaWYgcm9ib3RkX3N0YXRlKClbInJvYm90ZF9ydW5uaW5nIl06CiAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIuivt+WFiOWBnOatouacuuWZqOS6uuaAu+e6v+acjeWKoe+8jOWGjei/m+WFpee7tOaKpOmhtemdoiIsIDQwOSkKICAgICAgICBwcm9jID0gc3VicHJvY2Vzcy5Qb3Blbihbc3lzLmV4ZWN1dGFibGUsICItdSIsIHN0cihQYXRoKF9fZmlsZV9fKS5yZXNvbHZlKCkpLCAiLS1kYWVtb24iXSwKICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICBzdGRpbj1zdWJwcm9jZXNzLlBJUEUsIHN0ZG91dD1zdWJwcm9jZXNzLkRFVk5VTEwsCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgc3RkZXJyPXN1YnByb2Nlc3MuUElQRSwgc3RhcnRfbmV3X3Nlc3Npb249VHJ1ZSkKICAgICAgICBjb25maWcgPSB7Im1vZGUiOiByZXF1ZXN0WyJtb2RlIl0sICJ0b2tlbiI6IHRva2VufQogICAgICAgIHByb2Muc3RkaW4ud3JpdGUoKGpzb24uZHVtcHMoY29uZmlnKSsiXG4iKS5lbmNvZGUoKSk7IHByb2Muc3RkaW4uY2xvc2UoKQogICAgICAgIGRlYWRsaW5lID0gdGltZS5tb25vdG9uaWMoKSs0CiAgICAgICAgd2hpbGUgdGltZS5tb25vdG9uaWMoKSA8IGRlYWRsaW5lOgogICAgICAgICAgICBpZiBwcm9jLnBvbGwoKSBpcyBub3QgTm9uZToKICAgICAgICAgICAgICAgIHJlYXNvbiA9IHByb2Muc3RkZXJyLnJlYWQoNDA5NikuZGVjb2RlKGVycm9ycz0icmVwbGFjZSIpLnN0cmlwKCkKICAgICAgICAgICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IocmVhc29uIG9yICLnu7TmiqTnqIvluo/mnKrog73lkK/liqgiLCA1MDMpCiAgICAgICAgICAgIHRyeToKICAgICAgICAgICAgICAgIGFuc3dlciA9IHNlbmRfcmVxdWVzdCh7ImFjdGlvbiI6ICJzdGF0dXMiLCAidG9rZW4iOiB0b2tlbn0pCiAgICAgICAgICAgICAgICBpZiBhbnN3ZXIuZ2V0KCJhY3RpdmUiKSBhbmQgYW5zd2VyLmdldCgib3duZWQiKToKICAgICAgICAgICAgICAgICAgICBwcm9jLnN0ZGVyci5jbG9zZSgpCiAgICAgICAgICAgICAgICAgICAgcmV0dXJuIGFuc3dlcgogICAgICAgICAgICAgICAgcmFpc2UgTWFpbnRlbmFuY2VFcnJvcigi5Y+m5LiA5Liq57u05oqk5Lya6K+d5YWI5Y+W5b6X5LqG5Liy5Y+jIiwgNDA5KQogICAgICAgICAgICBleGNlcHQgKEZpbGVOb3RGb3VuZEVycm9yLCBDb25uZWN0aW9uUmVmdXNlZEVycm9yKTogdGltZS5zbGVlcCguMDI1KQogICAgICAgIHByb2MudGVybWluYXRlKCkKICAgICAgICB0cnk6IHByb2Mud2FpdCh0aW1lb3V0PTIpCiAgICAgICAgZXhjZXB0IHN1YnByb2Nlc3MuVGltZW91dEV4cGlyZWQ6IHByb2Mua2lsbCgpOyBwcm9jLndhaXQoKQogICAgICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIue7tOaKpOeoi+W6j+WQr+WKqOi2heaXtu+8m+ayoeacieW8gOWni+a1i+ivlSIsIDUwMykKICAgIGlmIGFjdGl2ZTpyZXR1cm4gYWN0aXZlCiAgICBpZiBhY3Rpb24gPT0gImVuZCI6CiAgICAgICAgcmV0dXJuIHsiYXZhaWxhYmxlIjogVHJ1ZSwgImFjdGl2ZSI6IEZhbHNlLCAibW9kZSI6ICJpZGxlIiwgImltdSI6IGJsYW5rX2ltdSgpLCAiYXVkaW8iOiB7fX0KICAgIGlmIGFjdGlvbiA9PSAic3RhdHVzIjoKICAgICAgICBzdGF0ZSA9IHJvYm90ZF9zdGF0ZSgpCiAgICAgICAgcmV0dXJuIHsiYXZhaWxhYmxlIjogVHJ1ZSwgImFjdGl2ZSI6IEZhbHNlLCAib3duZWQiOiBGYWxzZSwgIm1vZGUiOiAiaWRsZSIsICoqc3RhdGUsCiAgICAgICAgICAgICAgICAic2VyaWFsX2F2YWlsYWJsZSI6IG5vdCBzdGF0ZVsicm9ib3RkX3J1bm5pbmciXSBhbmQgc2VyaWFsX2F2YWlsYWJsZSgpLAogICAgICAgICAgICAgICAgImltdSI6IGJsYW5rX2ltdSgpLCAiYXVkaW8iOiB7fX0KICAgIHJhaXNlIE1haW50ZW5hbmNlRXJyb3IoIue7tOaKpOS8muivneW3sue7k+adn++8jOivt+mHjeaWsOi/m+WFpSIsIDQwOSkKCgpkZWYgY2xpZW50X3N0cmVhbSgpOgogICAgIiIiT25lIHByaXZpbGVnZWQgcGlwZSByZWxheTsgdGhlIGV4aXN0aW5nIGRhZW1vbiBhbG9uZSBvd25zIHRoZSBVQVJULiIiIgogICAgcHJpbnQoanNvbi5kdW1wcyh7J21haW50ZW5hbmNlX2NsaWVudF9yZWFkeSc6MX0pLGZsdXNoPVRydWUpCiAgICBmb3IgcmF3IGluIGl0ZXIobGFtYmRhOnN5cy5zdGRpbi5idWZmZXIucmVhZGxpbmUoODE5MyksYicnKToKICAgICAgICBpZGVudD1Ob25lCiAgICAgICAgdHJ5OgogICAgICAgICAgICBpZiBsZW4ocmF3KT44MTkyIG9yIG5vdCByYXcuZW5kc3dpdGgoYidcbicpOnJhaXNlIE1haW50ZW5hbmNlRXJyb3IoJ+e7tOaKpOivt+axguW4p+aXoOaViCcsNDAwKQogICAgICAgICAgICBmcmFtZT1qc29uLmxvYWRzKHJhdyk7aWRlbnQ9ZnJhbWVbJ2lkJ107cmVxdWVzdD1mcmFtZVsncmVxdWVzdCddCiAgICAgICAgICAgIGlmIHR5cGUoaWRlbnQpIGlzIG5vdCBpbnQgb3IgaWRlbnQ8PTAgb3Igc2V0KGZyYW1lKSE9eydpZCcsJ3JlcXVlc3QnfTpyYWlzZSBNYWludGVuYW5jZUVycm9yKCfnu7TmiqTor7fmsYLnvJblj7fml6DmlYgnLDQwMCkKICAgICAgICAgICAgdHJ5OmFuc3dlcj1leGVjdXRlKHJlcXVlc3QpCiAgICAgICAgICAgIGV4Y2VwdCBFeGNlcHRpb24gYXMgZToKICAgICAgICAgICAgICAgIGFuc3dlcj17J2Vycm9yJzpzdHIoZSksJ2NvZGUnOmdldGF0dHIoZSwnY29kZScsNTAzKSwqKmdldGF0dHIoZSwnZGV0YWlsJyx7fSl9CiAgICAgICAgICAgICAgICBpZiBhbnN3ZXJbJ2NvZGUnXT09NDA5IGFuZCByZXF1ZXN0LmdldCgnYWN0aW9uJyk9PSdjZW50ZXItY2FsaWJyYXRlJzoKICAgICAgICAgICAgICAgICAgICB0cnk6YW5zd2VyWydfcG9zaXRpb25fZmFpbHVyZV9zdGF0ZSddPWV4ZWN1dGUoeydhY3Rpb24nOidzdGF0dXMnLCd0b2tlbic6cmVxdWVzdC5nZXQoJ3Rva2VuJyl9KQogICAgICAgICAgICAgICAgICAgIGV4Y2VwdCBFeGNlcHRpb246cGFzcwogICAgICAgICAgICBhbnN3ZXJbJ19wb3NpdGlvbl9iYXJyaWVyX25zJ109dGltZS5tb25vdG9uaWNfbnMoKQogICAgICAgIGV4Y2VwdCBFeGNlcHRpb24gYXMgZTphbnN3ZXI9eydlcnJvcic6c3RyKGUpLCdjb2RlJzo0MDB9CiAgICAgICAgcHJpbnQoanNvbi5kdW1wcyh7J2lkJzppZGVudCwncmVzdWx0JzphbnN3ZXJ9LGVuc3VyZV9hc2NpaT1GYWxzZSxhbGxvd19uYW49RmFsc2UpLGZsdXNoPVRydWUpCgoKZGVmIG1haW4oKToKICAgIGlmICctLWNsaWVudC1zdHJlYW0nIGluIHN5cy5hcmd2OmNsaWVudF9zdHJlYW0oKTtyZXR1cm4KICAgIHJlcXVlc3QgPSBqc29uLmxvYWRzKHN5cy5zdGRpbi5idWZmZXIucmVhZGxpbmUoODE5MykpCiAgICBpZiAiLS1kYWVtb24iIGluIHN5cy5hcmd2OgogICAgICAgIGRhZW1vbl9tYWluKHJlcXVlc3QpCiAgICBlbGlmICItLWltdS1zdHJlYW0iIGluIHN5cy5hcmd2OgogICAgICAgIHByaW50KGpzb24uZHVtcHMoc3RyZWFtX2ltdShyZXF1ZXN0KSxlbnN1cmVfYXNjaWk9RmFsc2UpLGZsdXNoPVRydWUpCiAgICBlbHNlOgogICAgICAgIHByaW50KGpzb24uZHVtcHMoZXhlY3V0ZShyZXF1ZXN0KSwgZW5zdXJlX2FzY2lpPUZhbHNlLCBhbGxvd19uYW49RmFsc2UpLCBmbHVzaD1UcnVlKQoKCmlmIF9fbmFtZV9fID09ICJfX21haW5fXyI6CiAgICB0cnk6IG1haW4oKQogICAgZXhjZXB0IEV4Y2VwdGlvbiBhcyBleGM6CiAgICAgICAgYW5zd2VyID0geyJlcnJvciI6IHN0cihleGMpLCAiY29kZSI6IGdldGF0dHIoZXhjLCAiY29kZSIsIDUwMyksICoqZ2V0YXR0cihleGMsICJkZXRhaWwiLCB7fSl9CiAgICAgICAgaWYgIi0tZGFlbW9uIiBpbiBzeXMuYXJndjoKICAgICAgICAgICAgcHJpbnQoc3RyKGV4YyksIGZpbGU9c3lzLnN0ZGVyciwgZmx1c2g9VHJ1ZSkKICAgICAgICAgICAgc3lzLmV4aXQoMSkKICAgICAgICBwcmludChqc29uLmR1bXBzKGFuc3dlciwgZW5zdXJlX2FzY2lpPUZhbHNlKSwgZmx1c2g9VHJ1ZSkK
"""####),
        .init(name: "board_audio.py", size: 15604, sha256: "dd2b7298c57f30ebfb9ad50945b3a49e3e41d5dc569fd79482686065a7e93419", base64: ####"""
IiIiRmluaXRlLCBsb2NhbCBIQVQgYXVkaW8gY2hlY2tzOyBQQ00gc3RheXMgaW4gbWVtb3J5IGFuZCBubyByb2JvdCBtb3Rpb24gaXMgdXNlZC4KClRoZSBtYWludGVuYW5jZSB3b3JrZXIgb3ducyB0aGUgY3Jvc3MtY2xpZW50IGxlYXNlIGFuZCBtdXN0IGNhbGwgYGBjbG9zZWBgIHdoZW4KaXRzIGxlYXNlIGVuZHMuIFRoaXMgbW9kdWxlIHJldXNlcyB0aGUgcHJvZHVjdGlvbiBIQVQgY2FwdHVyZSBmb3JtYXQgYW5kIG1ldGVyLgpQbGF5YmFjayByZWFkcyB0aGUgYWxyZWFkeSBpbnN0YWxsZWQgbmF0aXZlIGNoaXJwLCBuZXZlciB0aGUgbW91dGgtY291cGxlZCBBSQpzcGVha2VyLiBUZXN0cyBydW4gb24gYSBQQyBieSBpbmplY3RpbmcgcHJvY2Vzcy9kZXZpY2UgZml4dHVyZXMuCiIiIgppbXBvcnQgY29weQppbXBvcnQgb3MKZnJvbSBwYXRobGliIGltcG9ydCBQYXRoCmltcG9ydCByZQppbXBvcnQgc2h1dGlsCmltcG9ydCBzdWJwcm9jZXNzCmltcG9ydCBzeXMKaW1wb3J0IHRocmVhZGluZwppbXBvcnQgdGltZQppbXBvcnQgdG9tbGxpYgppbXBvcnQgd2F2ZQoKZnJvbSBhaV9hdWRpb19tZXRlciBpbXBvcnQgQXVkaW9NZXRlcgpmcm9tIGFpX2hhdF9hdWRpbyBpbXBvcnQgQXVkaW9FcnJvciwgTmF0aXZlTWljcm9waG9uZSwgaGF0X2RldmljZQoKCklOU1RBTEwgPSBQYXRoKCcvb3B0L3JvYm90L2ZlZXRlY2gtZnQ1LXI1JykKQ09ORklHID0gUGF0aCgnL2V0Yy9yb2JvdC9mZWV0ZWNoLWZ0NS9yb2JvdGQudG9tbCcpCkZSRVNIX1NFQ09ORFMgPSAuNgpNQVhfTUlDUk9QSE9ORV9TRUNPTkRTID0gMTIwCgoKZGVmIGR1Y2tfYXNzZXQoY29uZmlnPUNPTkZJRywgaW5zdGFsbD1JTlNUQUxMKToKICAgICIiIlByZWZlciBhIDLigJM0IHNlY29uZCBpbnN0YWxsZWQgZHVjayBjYWxsOyBuZXZlciBsb29wIG9yIHN0cmV0Y2ggUENNLiIiIgogICAgdHJ5OgogICAgICAgIGF1ZGlvID0gdG9tbGxpYi5sb2FkcyhQYXRoKGNvbmZpZykucmVhZF90ZXh0KCkpLmdldCgnYXVkaW8nLCB7fSkKICAgICAgICBjb25maWd1cmVkID0gYXVkaW8uZ2V0KCdiYW5rJykKICAgICAgICBpZiBjb25maWd1cmVkIGlzIG5vdCBOb25lIGFuZCAobm90IGlzaW5zdGFuY2UoY29uZmlndXJlZCwgc3RyKSBvciBub3QgY29uZmlndXJlZCk6CiAgICAgICAgICAgIHJhaXNlIEF1ZGlvRXJyb3IoJ+W3suWuieijhem4reWPq+mfs+W6k+i3r+W+hOaXoOaViCcpCiAgICBleGNlcHQgKE9TRXJyb3IsIFZhbHVlRXJyb3IpOgogICAgICAgIGNvbmZpZ3VyZWQgPSBOb25lCiAgICBiYW5rID0gUGF0aChjb25maWd1cmVkKSBpZiBjb25maWd1cmVkIGVsc2UgUGF0aChpbnN0YWxsKSAvICd2b2ljZS1iYW5rJwogICAgY2hvaWNlcyA9IFsocHJpb3JpdHksIGFzc2V0KSBmb3IgcHJpb3JpdHksIChmb2xkZXIsIHBhdHRlcm4pIGluIGVudW1lcmF0ZSgKICAgICAgICAoKCd3aGVlZScsICcqLndhdicpLCAoJ2NoaXJwJywgJ2NoaXJwXyoud2F2JyksICgnZXhjaXRlZCcsICcqLndhdicpKSkKICAgICAgICBmb3IgYXNzZXQgaW4gc29ydGVkKChiYW5rIC8gZm9sZGVyKS5nbG9iKHBhdHRlcm4pKVs6MzJdXQogICAgaWYgbm90IGNob2ljZXM6CiAgICAgICAgcmFpc2UgQXVkaW9FcnJvcign6bit5Y+r6Z+z5bqT5pyq5bCx57uq77yM6K+35YWI5a6J6KOF77yP5L+u5aSN5pys54mI6YWN5aWX5Zu65Lu255qE6Z+z6aKR6YWN572uJykKICAgIHZhbGlkLCBlcnJvcnMgPSBbXSwgW10KICAgIGZvciBwcmlvcml0eSwgYXNzZXQgaW4gY2hvaWNlczoKICAgICAgICB0cnk6CiAgICAgICAgICAgIGlmIGFzc2V0LnN0YXQoKS5zdF9zaXplID4gNCAqIDEwMjQgKiAxMDI0OgogICAgICAgICAgICAgICAgcmFpc2UgQXVkaW9FcnJvcign5bey5a6J6KOF6bit5Y+rIFdBViDlpKflsI/lvILluLjvvIzor7fkv67lpI3phY3lpZfpn7PlupMnKQogICAgICAgICAgICB3aXRoIHdhdmUub3BlbihzdHIoYXNzZXQpLCAncmInKSBhcyBzb3VyY2U6CiAgICAgICAgICAgICAgICBkdXJhdGlvbiA9IHNvdXJjZS5nZXRuZnJhbWVzKCkgLyBzb3VyY2UuZ2V0ZnJhbWVyYXRlKCkKICAgICAgICAgICAgICAgIGlmIChzb3VyY2UuZ2V0Y29tcHR5cGUoKSAhPSAnTk9ORScgb3Igc291cmNlLmdldHNhbXB3aWR0aCgpICE9IDIKICAgICAgICAgICAgICAgICAgICAgICAgb3Igc291cmNlLmdldG5jaGFubmVscygpIG5vdCBpbiAoMSwgMikgb3Igbm90IDAgPCBkdXJhdGlvbiA8PSAxMCk6CiAgICAgICAgICAgICAgICAgICAgcmFpc2UgQXVkaW9FcnJvcign5bey5a6J6KOF6bit5Y+rIFdBViDmoLzlvI/ml6DmlYjvvIzor7fkv67lpI3phY3lpZfpn7PlupMnKQogICAgICAgICAgICB2YWxpZC5hcHBlbmQoKHByaW9yaXR5LCBhc3NldCwgZHVyYXRpb24pKQogICAgICAgIGV4Y2VwdCAoT1NFcnJvciwgd2F2ZS5FcnJvciwgWmVyb0RpdmlzaW9uRXJyb3IsIEF1ZGlvRXJyb3IpIGFzIGV4YzoKICAgICAgICAgICAgZXJyb3JzLmFwcGVuZChzdHIoZXhjKSkKICAgIGlmIG5vdCB2YWxpZDoKICAgICAgICByYWlzZSBBdWRpb0Vycm9yKCfml6Dms5Xor7vlj5blt7Llronoo4XpuK3lj6sgV0FW77yaJyArIGVycm9yc1swXSkKICAgIGNvbWZvcnRhYmxlID0gW3JvdyBmb3Igcm93IGluIHZhbGlkIGlmIDIgPD0gcm93WzJdIDw9IDRdCiAgICBpZiBjb21mb3J0YWJsZToKICAgICAgICBfLCBhc3NldCwgZHVyYXRpb24gPSBtaW4oY29tZm9ydGFibGUsIGtleT1sYW1iZGEgcm93OiAocm93WzBdLCBhYnMocm93WzJdLTMpLCByb3dbMV0ubmFtZSkpCiAgICBlbHNlOgogICAgICAgIHNob3J0ID0gW3JvdyBmb3Igcm93IGluIHZhbGlkIGlmIHJvd1syXSA8PSA0XQogICAgICAgIF8sIGFzc2V0LCBkdXJhdGlvbiA9IG1heChzaG9ydCwga2V5PWxhbWJkYSByb3c6IHJvd1syXSkgaWYgc2hvcnQgZWxzZSBtaW4odmFsaWQsIGtleT1sYW1iZGEgcm93OiByb3dbMl0pCiAgICByZXR1cm4gYXNzZXQsIGR1cmF0aW9uCgoKZGVmIGR1Y2tfZW52ZWxvcGUoYXNzZXQpOgogICAgIiIiQm91bmRlZCBQQ00gZmlsZSBsZXZlbHMgZm9yIHBsYXliYWNrIGRpc3BsYXksIG5vdCBhY291c3RpYyBmZWVkYmFjay4iIiIKICAgIHdpdGggd2F2ZS5vcGVuKHN0cihhc3NldCksICdyYicpIGFzIHNvdXJjZToKICAgICAgICByYXRlLCBjb3VudCA9IHNvdXJjZS5nZXRmcmFtZXJhdGUoKSwgc291cmNlLmdldG5mcmFtZXMoKQogICAgICAgIGlmIChzb3VyY2UuZ2V0Y29tcHR5cGUoKSAhPSAnTk9ORScgb3Igc291cmNlLmdldHNhbXB3aWR0aCgpICE9IDIKICAgICAgICAgICAgICAgIG9yIHNvdXJjZS5nZXRuY2hhbm5lbHMoKSBub3QgaW4gKDEsIDIpIG9yIHJhdGUgPD0gMCBvciBub3QgMCA8IGNvdW50IC8gcmF0ZSA8PSAxMAogICAgICAgICAgICAgICAgb3IgY291bnQgKiBzb3VyY2UuZ2V0bmNoYW5uZWxzKCkgKiAyID4gNCAqIDEwMjQgKiAxMDI0KToKICAgICAgICAgICAgcmFpc2UgQXVkaW9FcnJvcign5bey5a6J6KOF6bit5Y+rIFdBViDmoLzlvI/ml6DmlYgnKQogICAgICAgIGZyYW1lcyA9IG1heCgxLCByYXRlIC8vIDIwKQogICAgICAgIGxldmVscyA9IFtdCiAgICAgICAgZm9yIF8gaW4gcmFuZ2UoMjAxKToKICAgICAgICAgICAgcGNtID0gc291cmNlLnJlYWRmcmFtZXMoZnJhbWVzKQogICAgICAgICAgICBpZiBub3QgcGNtOgogICAgICAgICAgICAgICAgYnJlYWsKICAgICAgICAgICAgbGV2ZWxzLmFwcGVuZChBdWRpb01ldGVyKCkudXBkYXRlKHBjbSlbJ2RiZnMnXSkKICAgICAgICBpZiBzb3VyY2UudGVsbCgpICE9IGNvdW50OgogICAgICAgICAgICByYWlzZSBBdWRpb0Vycm9yKCfpuK3lj6vnlLXlubPmlbDmja7plb/luqblvILluLgnKQogICAgICAgIHJldHVybiBsZXZlbHMsIGZyYW1lcyAqIDEwMDAgLyByYXRlLCBjb3VudCAqIDEwMDAgLyByYXRlCgoKZGVmIGF1ZGlvX293bmVycyhkZXZpY2UsIGNhcHR1cmUsICosIHByb2Nfcm9vdD1QYXRoKCcvcHJvYycpLCBkZXZpY2Vfcm9vdD1QYXRoKCcvZGV2L3NuZCcpLAogICAgICAgICAgICAgICAgIHJ1bm5lcj1zdWJwcm9jZXNzLnJ1biwgd2hpY2g9c2h1dGlsLndoaWNoKToKICAgICIiIlJlcG9ydCBhY3R1YWwgUENNIHVzZXJzLCBub3QgYW4gaWRsZSBtZWRpYWQgc2VydmljZSdzIEFjdGl2ZVN0YXRlLgoKICAgIEFMU0EgZXhjbHVzaXZlIG9wZW5zIHJlbWFpbiBhdXRob3JpdGF0aXZlIGlmIGZ1c2VyL3Byb2MgbWV0YWRhdGEgaXMgYWJzZW50LgogICAgTmV2ZXIgc2lnbmFsIHRoZSByZXBvcnRlZCBwcm9jZXNzZXMgb3IgaW5zcGVjdCB0aGVpciBlbnZpcm9ubWVudC9hcmd1bWVudHMuCiAgICAiIiIKICAgIGV4ZWN1dGFibGUgPSB3aGljaCgnZnVzZXInKQogICAgaWYgbm90IGV4ZWN1dGFibGU6CiAgICAgICAgcmV0dXJuIFtdCiAgICBjYXJkID0gZGV2aWNlLnBhcnRpdGlvbignOicpWzJdCiAgICB0cnk6CiAgICAgICAgbmFtZSA9IChwcm9jX3Jvb3QgLyAnYXNvdW5kJyAvIGNhcmQpLnJlc29sdmUoc3RyaWN0PVRydWUpLm5hbWUKICAgIGV4Y2VwdCBPU0Vycm9yOgogICAgICAgIHJldHVybiBbXQogICAgaWYgbm90IHJlLmZ1bGxtYXRjaChyJ2NhcmRcZCsnLCBuYW1lKToKICAgICAgICByZXR1cm4gW10KICAgIG5vZGVzID0gc29ydGVkKGRldmljZV9yb290Lmdsb2IoJ3BjbUMnICsgbmFtZVs0Ol0gKyAnRConICsgKCdjJyBpZiBjYXB0dXJlIGVsc2UgJ3AnKSkpCiAgICBpZiBub3Qgbm9kZXM6CiAgICAgICAgcmV0dXJuIFtdCiAgICByZXN1bHQgPSBydW5uZXIoW2V4ZWN1dGFibGUsICptYXAoc3RyLCBub2RlcyldLCBjYXB0dXJlX291dHB1dD1UcnVlLCB0ZXh0PVRydWUsCiAgICAgICAgICAgICAgICAgICAgdGltZW91dD0yLCBlcnJvcnM9J3JlcGxhY2UnKQogICAgaWYgcmVzdWx0LnJldHVybmNvZGUgbm90IGluICgwLCAxKToKICAgICAgICByYWlzZSBBdWRpb0Vycm9yKCfml6Dms5Xmo4Dmn6UgSEFUIOmfs+mikeWNoOeUqO+8micgKyByZXN1bHQuc3RkZXJyLnN0cmlwKClbLTMwMDpdKQogICAgb3duZXJzID0gW10KICAgIGZvciB0b2tlbiBpbiByZXN1bHQuc3Rkb3V0LnNwbGl0KCk6CiAgICAgICAgaWYgbm90IHRva2VuLmlzZGlnaXQoKSBvciBpbnQodG9rZW4pID09IG9zLmdldHBpZCgpOgogICAgICAgICAgICBjb250aW51ZQogICAgICAgIHRyeToKICAgICAgICAgICAgbGFiZWwgPSAocHJvY19yb290IC8gdG9rZW4gLyAnY29tbScpLnJlYWRfdGV4dCgpLnN0cmlwKClbOjgwXQogICAgICAgIGV4Y2VwdCBPU0Vycm9yOgogICAgICAgICAgICBsYWJlbCA9ICfov5vnqIsnCiAgICAgICAgb3duZXJzLmFwcGVuZCh7J3BpZCc6IGludCh0b2tlbiksICduYW1lJzogbGFiZWx9KQogICAgcmV0dXJuIG93bmVycwoKCmNsYXNzIEJvYXJkQXVkaW86CiAgICBkZWYgX19pbml0X18oc2VsZiwgKiwgY2xvY2s9dGltZS5tb25vdG9uaWMsIG1pY3JvcGhvbmVfZmFjdG9yeT1OYXRpdmVNaWNyb3Bob25lLAogICAgICAgICAgICAgICAgIHBvcGVuPXN1YnByb2Nlc3MuUG9wZW4sIHdoaWNoPXNodXRpbC53aGljaCwgb3duZXJzPWF1ZGlvX293bmVycywKICAgICAgICAgICAgICAgICBkZXZpY2U9Tm9uZSwgY29uZmlnPUNPTkZJRywgaW5zdGFsbD1JTlNUQUxMKToKICAgICAgICBzZWxmLmNsb2NrLCBzZWxmLm1pY3JvcGhvbmVfZmFjdG9yeSA9IGNsb2NrLCBtaWNyb3Bob25lX2ZhY3RvcnkKICAgICAgICBzZWxmLnBvcGVuLCBzZWxmLndoaWNoLCBzZWxmLm93bmVycyA9IHBvcGVuLCB3aGljaCwgb3duZXJzCiAgICAgICAgc2VsZi5kZXZpY2UgPSBkZXZpY2UKICAgICAgICBzZWxmLmNvbmZpZywgc2VsZi5pbnN0YWxsID0gY29uZmlnLCBpbnN0YWxsCiAgICAgICAgc2VsZi5sb2NrID0gdGhyZWFkaW5nLlJMb2NrKCkKICAgICAgICBzZWxmLmNsb3NlZCA9IEZhbHNlCiAgICAgICAgc2VsZi5taWNfc3RvcCA9IHRocmVhZGluZy5FdmVudCgpCiAgICAgICAgc2VsZi5taWNfdGhyZWFkID0gTm9uZQogICAgICAgIHNlbGYubWljID0gTm9uZQogICAgICAgIHNlbGYuc3BlYWtlcl90aHJlYWQgPSBOb25lCiAgICAgICAgc2VsZi5zcGVha2VyID0gTm9uZQogICAgICAgIHNlbGYucGxheWJhY2tfc3RhcnRlZCA9IE5vbmUKICAgICAgICBzZWxmLnBsYXliYWNrX3NlcXVlbmNlID0gMAogICAgICAgIHNlbGYubWljcm9waG9uZSA9IHNlbGYuX2VtcHR5X21pY3JvcGhvbmUoKQogICAgICAgIHNlbGYucGxheWJhY2sgPSB7J3N0YXRlJzogJ2lkbGUnLCAnYXNzZXQnOiBOb25lLCAnZXJyb3InOiAnJywKICAgICAgICAgICAgICAgICAgICAgICAgICdtZXNzYWdlJzogJ+eCueWHu+aSreaUvum4reWPq++8jOeUqOiAs+acteehruiupOaJrOWjsOWZqOWHuuWjsCd9CgogICAgQHN0YXRpY21ldGhvZAogICAgZGVmIF9lbXB0eV9taWNyb3Bob25lKHN0YXRlPSdpZGxlJywgbWVzc2FnZT0n54K55Ye75byA5aeL5rWL6K+V77yM5a+5552A6bqm5YWL6aOO6K+06K+dJyk6CiAgICAgICAgcmV0dXJuIHsnc3RhdGUnOiBzdGF0ZSwgJ2ZyZXNoJzogRmFsc2UsICdkYmZzJzogTm9uZSwgJ3Jtcyc6IE5vbmUsCiAgICAgICAgICAgICAgICAncGVhayc6IE5vbmUsICdzYW1wbGVzJzogMCwgJ2NhcHR1cmVkX3NlY29uZHMnOiAwLiwKICAgICAgICAgICAgICAgICd1cGRhdGVkX2F0JzogTm9uZSwgJ2Vycm9yJzogJycsICdtZXNzYWdlJzogbWVzc2FnZX0KCiAgICBkZWYgX2RldmljZShzZWxmLCBjYXB0dXJlKToKICAgICAgICBpZiBzZWxmLmNsb3NlZDoKICAgICAgICAgICAgcmFpc2UgQXVkaW9FcnJvcign6Z+z6aKR5rWL6K+V5Lya6K+d5bey5YWz6ZetJykKICAgICAgICBpZiBub3Qgc3lzLnBsYXRmb3JtLnN0YXJ0c3dpdGgoJ2xpbnV4Jyk6CiAgICAgICAgICAgIHJhaXNlIEF1ZGlvRXJyb3IoJ0hBVCDpn7PpopHmtYvor5Xlj6rog73lnKggWkVSTyDkuIrov5DooYwnKQogICAgICAgIGRldmljZSA9IHNlbGYuZGV2aWNlIG9yIGhhdF9kZXZpY2UoKQogICAgICAgIGlmIG5vdCBpc2luc3RhbmNlKGRldmljZSwgc3RyKSBvciBub3QgcmUuZnVsbG1hdGNoKHIncGx1Z2h3OltBLVphLXowLTlfLV0rJywgZGV2aWNlKToKICAgICAgICAgICAgcmFpc2UgQXVkaW9FcnJvcignSEFUIOWjsOWNoemFjee9ruaXoOaViCcpCiAgICAgICAgb3duZXJzID0gc2VsZi5vd25lcnMoZGV2aWNlLCBjYXB0dXJlKQogICAgICAgIGlmIG93bmVyczoKICAgICAgICAgICAgbmFtZXMgPSAn44CBJy5qb2luKGYie2VudHJ5WyduYW1lJ11977yIe2VudHJ5WydwaWQnXX3vvIkiIGZvciBlbnRyeSBpbiBvd25lcnMpCiAgICAgICAgICAgIHJhaXNlIEF1ZGlvRXJyb3IoJ0hBVCDlo7DljaHmraPlnKjooqvlhbbku5bpn7PpopHnqIvluo/ljaDnlKjvvJonICsgbmFtZXMgKyAn77yb6K+35YWI5YGc5q2i5a+55bqUIEFJ77yP5pGE5YOP5aS06Z+z6aKRJykKICAgICAgICByZXR1cm4gZGV2aWNlCgogICAgZGVmIHN0YXJ0X21pY3JvcGhvbmUoc2VsZik6CiAgICAgICAgd2l0aCBzZWxmLmxvY2s6CiAgICAgICAgICAgIGlmIHNlbGYubWljX3RocmVhZCBhbmQgc2VsZi5taWNfdGhyZWFkLmlzX2FsaXZlKCk6CiAgICAgICAgICAgICAgICByZXR1cm4gc2VsZi5zdGF0dXMoKQogICAgICAgICAgICB0cnk6CiAgICAgICAgICAgICAgICBkZXZpY2UgPSBzZWxmLl9kZXZpY2UoVHJ1ZSkKICAgICAgICAgICAgICAgIGlmIG5vdCBzZWxmLndoaWNoKCdhcmVjb3JkJyk6CiAgICAgICAgICAgICAgICAgICAgcmFpc2UgQXVkaW9FcnJvcignWkVSTyDnvLrlsJEgYXJlY29yZO+8jOivt+S9v+eUqOW3sumFjee9riBIQVQg6Z+z6aKR55qE57O757uf6ZWc5YOPJykKICAgICAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbiBhcyBleGM6CiAgICAgICAgICAgICAgICBzZWxmLm1pY3JvcGhvbmUgPSBzZWxmLl9lbXB0eV9taWNyb3Bob25lKCdlcnJvcicpCiAgICAgICAgICAgICAgICBzZWxmLm1pY3JvcGhvbmUudXBkYXRlKGVycm9yPXN0cihleGMpLCBtZXNzYWdlPXN0cihleGMpKQogICAgICAgICAgICAgICAgcmFpc2UKICAgICAgICAgICAgc2VsZi5taWNfc3RvcCA9IHRocmVhZGluZy5FdmVudCgpCiAgICAgICAgICAgIHNlbGYubWljcm9waG9uZSA9IHNlbGYuX2VtcHR5X21pY3JvcGhvbmUoJ3N0YXJ0aW5nJywgJ+ato+WcqOetieW+hSBIQVQg6bqm5YWL6aOO55yf5a6eIFBDTScpCiAgICAgICAgICAgIHNlbGYubWljX3RocmVhZCA9IHRocmVhZGluZy5UaHJlYWQodGFyZ2V0PXNlbGYuX2NhcHR1cmUsIGFyZ3M9KGRldmljZSwgc2VsZi5taWNfc3RvcCksCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgbmFtZT0nSEFULU1pY3JvcGhvbmUtVGVzdCcsIGRhZW1vbj1UcnVlKQogICAgICAgICAgICBzZWxmLm1pY190aHJlYWQuc3RhcnQoKQogICAgICAgICAgICByZXR1cm4gc2VsZi5zdGF0dXMoKQoKICAgIGRlZiBfY2FwdHVyZShzZWxmLCBkZXZpY2UsIHN0b3ApOgogICAgICAgIG1ldGVyID0gQXVkaW9NZXRlcihjbG9jaz1zZWxmLmNsb2NrKQogICAgICAgIHN0YXJ0ZWQgPSBzZWxmLmNsb2NrKCkKICAgICAgICBjb3VudCA9IDAKICAgICAgICB0cnk6CiAgICAgICAgICAgIHdpdGggc2VsZi5taWNyb3Bob25lX2ZhY3RvcnkoZGV2aWNlLCBzdG9wX2V2ZW50PXN0b3ApIGFzIG1pY3JvcGhvbmU6CiAgICAgICAgICAgICAgICB3aXRoIHNlbGYubG9jazoKICAgICAgICAgICAgICAgICAgICBzZWxmLm1pYyA9IG1pY3JvcGhvbmUKICAgICAgICAgICAgICAgIHdoaWxlIG5vdCBzdG9wLmlzX3NldCgpIGFuZCBzZWxmLmNsb2NrKCkgLSBzdGFydGVkIDwgTUFYX01JQ1JPUEhPTkVfU0VDT05EUzoKICAgICAgICAgICAgICAgICAgICBwY20gPSBtaWNyb3Bob25lLnJlYWQoKQogICAgICAgICAgICAgICAgICAgIGlmIG5vdCBwY206CiAgICAgICAgICAgICAgICAgICAgICAgIGlmIHN0b3AuaXNfc2V0KCk6CiAgICAgICAgICAgICAgICAgICAgICAgICAgICBicmVhawogICAgICAgICAgICAgICAgICAgICAgICByYWlzZSBBdWRpb0Vycm9yKCdIQVQg6bqm5YWL6aOO5pyq6L+U5Zue5pyJ5pWIIFBDTScpCiAgICAgICAgICAgICAgICAgICAgaWYgbGVuKHBjbSkgJSAyOgogICAgICAgICAgICAgICAgICAgICAgICByYWlzZSBBdWRpb0Vycm9yKCdIQVQg6bqm5YWL6aOO6L+U5Zue5pyq5a+56b2Q55qEIFBDTTE2JykKICAgICAgICAgICAgICAgICAgICBjb3VudCArPSBsZW4ocGNtKSAvLyAyCiAgICAgICAgICAgICAgICAgICAgbGV2ZWwgPSBtZXRlci51cGRhdGUocGNtKQogICAgICAgICAgICAgICAgICAgIGlmIGxldmVsOgogICAgICAgICAgICAgICAgICAgICAgICB3aXRoIHNlbGYubG9jazoKICAgICAgICAgICAgICAgICAgICAgICAgICAgIGlmIHN0b3AuaXNfc2V0KCk6CiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgYnJlYWsKICAgICAgICAgICAgICAgICAgICAgICAgICAgIHNlbGYubWljcm9waG9uZS51cGRhdGUoc3RhdGU9J3J1bm5pbmcnLCBmcmVzaD1UcnVlLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIGRiZnM9bGV2ZWxbJ2RiZnMnXSwgcm1zPWxldmVsWydybXMnXSwgcGVhaz1sZXZlbFsncGVhayddLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIHNhbXBsZXM9Y291bnQsIGNhcHR1cmVkX3NlY29uZHM9cm91bmQoY291bnQgLyAxNjAwMCwgMiksCiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgdXBkYXRlZF9hdD1zZWxmLmNsb2NrKCksIGVycm9yPScnLCBtZXNzYWdlPSfmraPlnKjmjqXmlLbnnJ/lrp7puqblhYvpo47ovpPlhaXvvJvor7Tor53ml7bop4Llr5/nlLXlubPlj5jljJYnKQogICAgICAgICAgICAgICAgaWYgbm90IHN0b3AuaXNfc2V0KCk6CiAgICAgICAgICAgICAgICAgICAgd2l0aCBzZWxmLmxvY2s6CiAgICAgICAgICAgICAgICAgICAgICAgIHNlbGYubWljcm9waG9uZSA9IHNlbGYuX2VtcHR5X21pY3JvcGhvbmUoJ2NvbXBsZXRlZCcsICfmnKzmrKHpuqblhYvpo47mtYvor5Xlt7Lnu5PmnZ/vvIzlj6/ph43mlrDlvIDlp4snKQogICAgICAgIGV4Y2VwdCBFeGNlcHRpb24gYXMgZXhjOgogICAgICAgICAgICBpZiBub3Qgc3RvcC5pc19zZXQoKToKICAgICAgICAgICAgICAgIHdpdGggc2VsZi5sb2NrOgogICAgICAgICAgICAgICAgICAgIHNlbGYubWljcm9waG9uZSA9IHNlbGYuX2VtcHR5X21pY3JvcGhvbmUoJ2Vycm9yJykKICAgICAgICAgICAgICAgICAgICBzZWxmLm1pY3JvcGhvbmUudXBkYXRlKGVycm9yPXN0cihleGMpLCBtZXNzYWdlPXN0cihleGMpKQogICAgICAgIGZpbmFsbHk6CiAgICAgICAgICAgIHdpdGggc2VsZi5sb2NrOgogICAgICAgICAgICAgICAgc2VsZi5taWMgPSBOb25lCgogICAgZGVmIHN0b3BfbWljcm9waG9uZShzZWxmKToKICAgICAgICB3aXRoIHNlbGYubG9jazoKICAgICAgICAgICAgc2VsZi5taWNfc3RvcC5zZXQoKQogICAgICAgICAgICB0aHJlYWQgPSBzZWxmLm1pY190aHJlYWQKICAgICAgICBpZiB0aHJlYWQgYW5kIHRocmVhZCBpcyBub3QgdGhyZWFkaW5nLmN1cnJlbnRfdGhyZWFkKCk6CiAgICAgICAgICAgIHRocmVhZC5qb2luKDEpCiAgICAgICAgd2l0aCBzZWxmLmxvY2s6CiAgICAgICAgICAgICMgTmF0aXZlTWljcm9waG9uZSBwb2xscyB0aGUgc3RvcCBldmVudCBhdCA1MCBtcy4gRm9yY2UtY2xvc2Ugb25seQogICAgICAgICAgICAjIG91ciBvd24gb2JqZWN0IGlmIGEgYnJva2VuIGNhcHR1cmUgc3RyZWFtIGRpZCBub3QgZXhpdCBwcm9tcHRseS4KICAgICAgICAgICAgaWYgdGhyZWFkIGFuZCB0aHJlYWQuaXNfYWxpdmUoKSBhbmQgc2VsZi5taWM6CiAgICAgICAgICAgICAgICBzZWxmLm1pYy5jbG9zZSgpCiAgICAgICAgICAgIHNlbGYubWljcm9waG9uZSA9IHNlbGYuX2VtcHR5X21pY3JvcGhvbmUoJ2lkbGUnLCAn6bqm5YWL6aOO5rWL6K+V5bey5YGc5q2i77yM5b2V6Z+z6L+b56iL5bey6YeK5pS+JykKICAgICAgICAgICAgcmV0dXJuIHNlbGYuc3RhdHVzKCkKCiAgICBkZWYgcGxheV9kdWNrKHNlbGYpOgogICAgICAgIHdpdGggc2VsZi5sb2NrOgogICAgICAgICAgICBpZiBzZWxmLnNwZWFrZXIgaXMgbm90IE5vbmUgYW5kIHNlbGYuc3BlYWtlci5wb2xsKCkgaXMgTm9uZToKICAgICAgICAgICAgICAgIHJldHVybiBzZWxmLnN0YXR1cygpCiAgICAgICAgICAgIHRyeToKICAgICAgICAgICAgICAgIGRldmljZSA9IHNlbGYuX2RldmljZShGYWxzZSkKICAgICAgICAgICAgICAgIGV4ZWN1dGFibGUgPSBzZWxmLndoaWNoKCdhcGxheScpCiAgICAgICAgICAgICAgICBpZiBub3QgZXhlY3V0YWJsZToKICAgICAgICAgICAgICAgICAgICByYWlzZSBBdWRpb0Vycm9yKCdaRVJPIOe8uuWwkSBhcGxhee+8jOivt+S9v+eUqOW3sumFjee9riBIQVQg6Z+z6aKR55qE57O757uf6ZWc5YOPJykKICAgICAgICAgICAgICAgIGFzc2V0LCBkdXJhdGlvbiA9IGR1Y2tfYXNzZXQoc2VsZi5jb25maWcsIHNlbGYuaW5zdGFsbCkKICAgICAgICAgICAgICAgIGxldmVscywgcGVyaW9kX21zLCBkdXJhdGlvbl9tcyA9IGR1Y2tfZW52ZWxvcGUoYXNzZXQpCiAgICAgICAgICAgICAgICBwcm9jID0gc2VsZi5wb3BlbihbZXhlY3V0YWJsZSwgJy1xJywgJy1EJywgZGV2aWNlLCAnLXQnLCAnd2F2Jywgc3RyKGFzc2V0KV0sCiAgICAgICAgICAgICAgICAgICAgc3RkaW49c3VicHJvY2Vzcy5ERVZOVUxMLCBzdGRvdXQ9c3VicHJvY2Vzcy5ERVZOVUxMLAogICAgICAgICAgICAgICAgICAgIHN0ZGVycj1zdWJwcm9jZXNzLlBJUEUsIGJ1ZnNpemU9MCkKICAgICAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbiBhcyBleGM6CiAgICAgICAgICAgICAgICBzZWxmLnBsYXliYWNrLnVwZGF0ZShzdGF0ZT0nZXJyb3InLCBhc3NldD1Ob25lLCBlcnJvcj1zdHIoZXhjKSwgbWVzc2FnZT1zdHIoZXhjKSkKICAgICAgICAgICAgICAgIHJhaXNlCiAgICAgICAgICAgIHNlbGYuc3BlYWtlciA9IHByb2MKICAgICAgICAgICAgc2VsZi5wbGF5YmFja19zdGFydGVkID0gc2VsZi5jbG9jaygpCiAgICAgICAgICAgIHNlbGYucGxheWJhY2tfc2VxdWVuY2UgKz0gMQogICAgICAgICAgICBzZWxmLnBsYXliYWNrLnVwZGF0ZShzdGF0ZT0ncGxheWluZycsIGFzc2V0PWFzc2V0Lm5hbWUsIGVycm9yPScnLAogICAgICAgICAgICAgICAgZW52ZWxvcGVfZGJmcz1sZXZlbHMsIGVudmVsb3BlX3BlcmlvZF9tcz1wZXJpb2RfbXMsCiAgICAgICAgICAgICAgICBkdXJhdGlvbl9tcz1kdXJhdGlvbl9tcywgc291cmNlPSdwbGF5YmFjay1maWxlJywgcGxheWJhY2tfc2VxdWVuY2U9c2VsZi5wbGF5YmFja19zZXF1ZW5jZSwKICAgICAgICAgICAgICAgIG1lc3NhZ2U9ZifmraPlnKjmkq3mlL7mnKzmnLrpuK3lj6vvvIh7ZHVyYXRpb246LjFmfSDnp5LvvInvvJvlkKzliLDlo7Dpn7PlkI7lj6/noa7orqTmiazlo7Dlmajlh7rlo7AnKQogICAgICAgICAgICBzZWxmLnNwZWFrZXJfdGhyZWFkID0gdGhyZWFkaW5nLlRocmVhZCh0YXJnZXQ9c2VsZi5fcGxheWJhY2tfZG9uZSwgYXJncz0ocHJvYywgZHVyYXRpb24pLAogICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICBuYW1lPSdIQVQtRHVjay1UZXN0JywgZGFlbW9uPVRydWUpCiAgICAgICAgICAgIHNlbGYuc3BlYWtlcl90aHJlYWQuc3RhcnQoKQogICAgICAgICAgICByZXR1cm4gc2VsZi5zdGF0dXMoKQoKICAgIGRlZiBfcGxheWJhY2tfZG9uZShzZWxmLCBwcm9jLCBkdXJhdGlvbik6CiAgICAgICAgZXJyb3IgPSAnJwogICAgICAgIHRyeToKICAgICAgICAgICAgXywgc3RkZXJyID0gcHJvYy5jb21tdW5pY2F0ZSh0aW1lb3V0PWR1cmF0aW9uICsgMykKICAgICAgICAgICAgaWYgcHJvYy5yZXR1cm5jb2RlOgogICAgICAgICAgICAgICAgZGV0YWlsID0gKHN0ZGVyciBvciBiJycpLmRlY29kZShlcnJvcnM9J3JlcGxhY2UnKS5zdHJpcCgpWy0xNTAwOl0KICAgICAgICAgICAgICAgIGVycm9yID0gJ0hBVCDpuK3lj6vmkq3mlL7lpLHotKUnICsgKCfvvJonICsgZGV0YWlsIGlmIGRldGFpbCBlbHNlICcnKQogICAgICAgIGV4Y2VwdCBzdWJwcm9jZXNzLlRpbWVvdXRFeHBpcmVkOgogICAgICAgICAgICBzZWxmLl90ZXJtaW5hdGUocHJvYykKICAgICAgICAgICAgZXJyb3IgPSAn6bit5Y+r5pKt5pS+562J5b6F6LaF5pe277yM5bey5YGc5q2i5pys5qyh5pKt5pS+6L+b56iLJwogICAgICAgIGV4Y2VwdCAoT1NFcnJvciwgVmFsdWVFcnJvcikgYXMgZXhjOgogICAgICAgICAgICBlcnJvciA9ICdIQVQg6bit5Y+r5pKt5pS+5aSx6LSl77yaJyArIHN0cihleGMpCiAgICAgICAgZmluYWxseToKICAgICAgICAgICAgaWYgcHJvYy5zdGRlcnI6CiAgICAgICAgICAgICAgICBwcm9jLnN0ZGVyci5jbG9zZSgpCiAgICAgICAgICAgIHdpdGggc2VsZi5sb2NrOgogICAgICAgICAgICAgICAgaWYgc2VsZi5zcGVha2VyIGlzIHByb2M6CiAgICAgICAgICAgICAgICAgICAgc2VsZi5zcGVha2VyID0gTm9uZQogICAgICAgICAgICAgICAgICAgIHNlbGYucGxheWJhY2sudXBkYXRlKHN0YXRlPSdlcnJvcicgaWYgZXJyb3IgZWxzZSAnY29tcGxldGVkJywgZXJyb3I9ZXJyb3IsCiAgICAgICAgICAgICAgICAgICAgICAgIG1lc3NhZ2U9ZXJyb3Igb3IgJ+m4reWPq+aSreaUvuWujOaIkO+8m+aYr+WQpuWHuuWjsOivt+S7peWunumZheWQrOWIsOeahOWjsOmfs+S4uuWHhicpCgogICAgQHN0YXRpY21ldGhvZAogICAgZGVmIF90ZXJtaW5hdGUocHJvYyk6CiAgICAgICAgaWYgcHJvYy5wb2xsKCkgaXMgTm9uZToKICAgICAgICAgICAgcHJvYy50ZXJtaW5hdGUoKQogICAgICAgICAgICB0cnk6CiAgICAgICAgICAgICAgICBwcm9jLndhaXQodGltZW91dD0uNSkKICAgICAgICAgICAgZXhjZXB0IHN1YnByb2Nlc3MuVGltZW91dEV4cGlyZWQ6CiAgICAgICAgICAgICAgICBwcm9jLmtpbGwoKQogICAgICAgICAgICAgICAgcHJvYy53YWl0KHRpbWVvdXQ9LjUpCgogICAgZGVmIHN0b3Bfc3BlYWtlcihzZWxmKToKICAgICAgICB3aXRoIHNlbGYubG9jazoKICAgICAgICAgICAgcHJvYywgc2VsZi5zcGVha2VyID0gc2VsZi5zcGVha2VyLCBOb25lCiAgICAgICAgICAgIHRocmVhZCA9IHNlbGYuc3BlYWtlcl90aHJlYWQKICAgICAgICBpZiBwcm9jIGlzIG5vdCBOb25lOgogICAgICAgICAgICBzZWxmLl90ZXJtaW5hdGUocHJvYykKICAgICAgICBpZiB0aHJlYWQgYW5kIHRocmVhZCBpcyBub3QgdGhyZWFkaW5nLmN1cnJlbnRfdGhyZWFkKCk6CiAgICAgICAgICAgIHRocmVhZC5qb2luKDEpCiAgICAgICAgd2l0aCBzZWxmLmxvY2s6CiAgICAgICAgICAgIHNlbGYucGxheWJhY2sudXBkYXRlKHN0YXRlPSdpZGxlJywgZXJyb3I9JycsIG1lc3NhZ2U9J+m4reWPq+aSreaUvuW3suWBnOatoicpCiAgICAgICAgICAgIHJldHVybiBzZWxmLnN0YXR1cygpCgogICAgZGVmIHN0YXR1cyhzZWxmKToKICAgICAgICB3aXRoIHNlbGYubG9jazoKICAgICAgICAgICAgbWljcm9waG9uZSA9IGNvcHkuZGVlcGNvcHkoc2VsZi5taWNyb3Bob25lKQogICAgICAgICAgICBhdCA9IG1pY3JvcGhvbmVbJ3VwZGF0ZWRfYXQnXQogICAgICAgICAgICBpZiBtaWNyb3Bob25lWydzdGF0ZSddID09ICdydW5uaW5nJyBhbmQgKGF0IGlzIE5vbmUgb3Igc2VsZi5jbG9jaygpIC0gYXQgPiBGUkVTSF9TRUNPTkRTKToKICAgICAgICAgICAgICAgIG1pY3JvcGhvbmUudXBkYXRlKHN0YXRlPSd3YWl0aW5nJywgZnJlc2g9RmFsc2UsIGRiZnM9Tm9uZSwgcm1zPU5vbmUsIHBlYWs9Tm9uZSwKICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIG1lc3NhZ2U9J+etieW+heaWsOeahOm6puWFi+mjjiBQQ03vvIzml6fnlLXlubPlt7LmuIXnqbonKQogICAgICAgICAgICBzcGVha2VyID0gZGljdChzZWxmLnBsYXliYWNrKQogICAgICAgICAgICBwbGF5aW5nID0gc3BlYWtlclsnc3RhdGUnXSA9PSAncGxheWluZycgYW5kIHNlbGYucGxheWJhY2tfc3RhcnRlZCBpcyBub3QgTm9uZQogICAgICAgICAgICBzcGVha2VyWydlbGFwc2VkX21zJ10gPSBtYXgoMC4sIChzZWxmLmNsb2NrKCkgLSBzZWxmLnBsYXliYWNrX3N0YXJ0ZWQpICogMTAwMCkgaWYgcGxheWluZyBlbHNlIDAuCiAgICAgICAgICAgIGlmIHNwZWFrZXJbJ3N0YXRlJ10gPT0gJ2NvbXBsZXRlZCc6CiAgICAgICAgICAgICAgICAjIEEgc2hvcnQgY2hpcnAgbWF5IGZpbmlzaCBiZWZvcmUgaXRzIGZpcnN0IHN0YXR1cyByZXBseSBhcnJpdmVzLgogICAgICAgICAgICAgICAgIyBLZWVwIHRoaXMgb25lIG1lYXN1cmVkIGZpbGUgZW52ZWxvcGUsIGlkZW50aWZpZWQgYnkgaXRzIHBsYXkKICAgICAgICAgICAgICAgICMgc2VxdWVuY2UsIHNvIHRoZSBwYWdlIGNhbiBkaXNwbGF5IHRoZSBjb21wbGV0ZWQgcGVhayBvbmNlLgogICAgICAgICAgICAgICAgc3BlYWtlclsnZWxhcHNlZF9tcyddID0gc3BlYWtlci5nZXQoJ2R1cmF0aW9uX21zJywgMC4pCiAgICAgICAgICAgIGVsaWYgbm90IHBsYXlpbmc6CiAgICAgICAgICAgICAgICBzcGVha2VyWydlbnZlbG9wZV9kYmZzJ10gPSBbXQogICAgICAgICAgICByZXR1cm4geydtaWNyb3Bob25lJzogbWljcm9waG9uZSwgJ3NwZWFrZXInOiBzcGVha2VyfQoKICAgIGRlZiBjbG9zZShzZWxmKToKICAgICAgICB3aXRoIHNlbGYubG9jazoKICAgICAgICAgICAgc2VsZi5jbG9zZWQgPSBUcnVlCiAgICAgICAgc2VsZi5zdG9wX21pY3JvcGhvbmUoKQogICAgICAgIHNlbGYuc3RvcF9zcGVha2VyKCkKCg==
"""####),
        .init(name: "ai_hat_audio.py", size: 8801, sha256: "acce67267ef7f6d15d0112bcb4b8775e5e25f990c4f2ca8fcd8d8a1d6c324fd3", base64: ####"""
IiIiWmVyby9IQVQgQUxTQSBQQ00gc3RyZWFtcy4gSW1wb3J0ZWQgb24gUENzIHdpdGhvdXQgb3BlbmluZyBhbnkgbG9jYWwgZGV2aWNlLiIiIgppbXBvcnQgb3MKZnJvbSBwYXRobGliIGltcG9ydCBQYXRoCmltcG9ydCByZQppbXBvcnQgc2VsZWN0CmltcG9ydCBzaHV0aWwKaW1wb3J0IHN1YnByb2Nlc3MKaW1wb3J0IHN5cwppbXBvcnQgdGhyZWFkaW5nCmltcG9ydCB0aW1lCmltcG9ydCBqc29uCgoKY2xhc3MgQXVkaW9FcnJvcihSdW50aW1lRXJyb3IpOgogICAgcGFzcwoKCmRlZiBoYXRfZGV2aWNlKHNldHVwPVBhdGgoJy9vcHQvcm9ib3QvZmVldGVjaC1mdDUtcjUvdm9pY2UtZGV2aWNlLmpzb24nKSk6CiAgICB0cnk6CiAgICAgICAgY2FyZD1qc29uLmxvYWRzKHNldHVwLnJlYWRfdGV4dCgpKVsnY2FyZCddCiAgICBleGNlcHQgKE9TRXJyb3IsIFZhbHVlRXJyb3IsIEtleUVycm9yKToKICAgICAgICBjYXJkPSdhaWMzMTA0JwogICAgaWYgbm90IGlzaW5zdGFuY2UoY2FyZCxzdHIpIG9yIG5vdCByZS5mdWxsbWF0Y2gocidbQS1aYS16MC05Xy1dKycsY2FyZCk6CiAgICAgICAgcmFpc2UgQXVkaW9FcnJvcignSEFUIOWjsOWNoemFjee9ruaXoOaViCcpCiAgICByZXR1cm4gJ3BsdWdodzonK2NhcmQKCgpjbGFzcyBfQUxTQToKICAgIGRlZiBfX2luaXRfXyhzZWxmLCBkZXZpY2UsIHN0b3BfZXZlbnQsIGNhcHR1cmUpOgogICAgICAgIHNlbGYuZGV2aWNlPWRldmljZSBvciBoYXRfZGV2aWNlKCkKICAgICAgICBpZiBub3QgaXNpbnN0YW5jZShzZWxmLmRldmljZSxzdHIpIG9yIG5vdCByZS5mdWxsbWF0Y2gocidwbHVnaHc6W0EtWmEtejAtOV8tXSsnLHNlbGYuZGV2aWNlKToKICAgICAgICAgICAgcmFpc2UgQXVkaW9FcnJvcign5Y+q5YWB6K645L2/55SoIEhBVCDphY3nva7nmoQgQUxTQSDlo7DljaEnKQogICAgICAgIHNlbGYuc3RvcD1zdG9wX2V2ZW50IGlmIHN0b3BfZXZlbnQgaXMgbm90IE5vbmUgZWxzZSB0aHJlYWRpbmcuRXZlbnQoKQogICAgICAgIHNlbGYuY2FwdHVyZT1jYXB0dXJlCiAgICAgICAgc2VsZi5wcm9jPU5vbmUKICAgICAgICBzZWxmLmVycm9ycz1bXQogICAgICAgIHNlbGYuZXJyb3JfdGhyZWFkPU5vbmUKICAgICAgICBzZWxmLnBsYXliYWNrX3VudGlsPTAuMAoKICAgIGRlZiBfX2VudGVyX18oc2VsZik6CiAgICAgICAgaWYgbm90IHN5cy5wbGF0Zm9ybS5zdGFydHN3aXRoKCdsaW51eCcpOgogICAgICAgICAgICByYWlzZSBBdWRpb0Vycm9yKCdIQVQg5b2V5pS+6Z+z5Y+q6IO95ZyoIFplcm8g5LiK6L+Q6KGMJykKICAgICAgICBpZiBzZWxmLmNhcHR1cmU6CiAgICAgICAgICAgIHNlbGYuX29wZW4oKQogICAgICAgIHJldHVybiBzZWxmCgogICAgZGVmIF9vcGVuKHNlbGYpOgogICAgICAgIGlmIHNlbGYuc3RvcC5pc19zZXQoKToKICAgICAgICAgICAgcmV0dXJuCiAgICAgICAgZXhlY3V0YWJsZT1zaHV0aWwud2hpY2goJ2FyZWNvcmQnIGlmIHNlbGYuY2FwdHVyZSBlbHNlICdhcGxheScpCiAgICAgICAgaWYgbm90IGV4ZWN1dGFibGU6CiAgICAgICAgICAgIHJhaXNlIEF1ZGlvRXJyb3IoJ1plcm8g57y65bCR57O757ufIEFMU0Eg6Z+z6aKR5ZG95Luk77yM6K+35L2/55So5bey6YWN572uIEhBVCDpn7PpopHnmoTns7vnu5/plZzlg4/jgIInKQogICAgICAgIGFyZ3Y9W2V4ZWN1dGFibGUsJy1xJywnLUQnLHNlbGYuZGV2aWNlLCctdCcsJ3JhdycsJy1mJywnUzE2X0xFJywKICAgICAgICAgICAgICAnLWMnLCcxJywnLXInLCcxNjAwMCcgaWYgc2VsZi5jYXB0dXJlIGVsc2UgJzI0MDAwJywKICAgICAgICAgICAgICAnLS1idWZmZXItdGltZT0xMjAwMDAnLCctLXBlcmlvZC10aW1lPTIwMDAwJ10KICAgICAgICBzZWxmLmVycm9ycz1bXQogICAgICAgIHNlbGYucGxheWJhY2tfdW50aWw9dGltZS5tb25vdG9uaWMoKQogICAgICAgIHNlbGYucHJvYz1zdWJwcm9jZXNzLlBvcGVuKGFyZ3YsIHN0ZGluPXN1YnByb2Nlc3MuREVWTlVMTCBpZiBzZWxmLmNhcHR1cmUgZWxzZSBzdWJwcm9jZXNzLlBJUEUsCiAgICAgICAgICAgIHN0ZG91dD1zdWJwcm9jZXNzLlBJUEUgaWYgc2VsZi5jYXB0dXJlIGVsc2Ugc3VicHJvY2Vzcy5ERVZOVUxMLAogICAgICAgICAgICBzdGRlcnI9c3VicHJvY2Vzcy5QSVBFLGJ1ZnNpemU9MCkKICAgICAgICBwcm9jPXNlbGYucHJvYwogICAgICAgIGRlZiBkcmFpbigpOgogICAgICAgICAgICB0cnk6CiAgICAgICAgICAgICAgICBmb3IgbGluZSBpbiBwcm9jLnN0ZGVycjoKICAgICAgICAgICAgICAgICAgICBzZWxmLmVycm9ycy5hcHBlbmQobGluZS5kZWNvZGUoZXJyb3JzPSdyZXBsYWNlJykuc3RyaXAoKVs6NDAwXSkKICAgICAgICAgICAgICAgICAgICBkZWwgc2VsZi5lcnJvcnNbOi04XQogICAgICAgICAgICBleGNlcHQgKE9TRXJyb3IsVmFsdWVFcnJvcik6cGFzcwogICAgICAgIHNlbGYuZXJyb3JfdGhyZWFkPXRocmVhZGluZy5UaHJlYWQodGFyZ2V0PWRyYWluLGRhZW1vbj1UcnVlKQogICAgICAgIHNlbGYuZXJyb3JfdGhyZWFkLnN0YXJ0KCkKICAgICAgICBvcy5zZXRfYmxvY2tpbmcoKHByb2Muc3Rkb3V0IGlmIHNlbGYuY2FwdHVyZSBlbHNlIHByb2Muc3RkaW4pLmZpbGVubygpLEZhbHNlKQoKICAgIGRlZiBfZXJyb3Ioc2VsZiwgZGV0YWlsKToKICAgICAgICBpZiBzZWxmLmVycm9yX3RocmVhZDpzZWxmLmVycm9yX3RocmVhZC5qb2luKC4wNSkKICAgICAgICB0YWlsPSfvvJsnLmpvaW4oc2VsZi5lcnJvcnNbLTM6XSkKICAgICAgICBhZHZpY2U9J+OAgkhBVCDlo7DljaHmraPooqvlhbbku5bpn7PpopHnqIvluo/ljaDnlKjjgIInIGlmICdEZXZpY2Ugb3IgcmVzb3VyY2UgYnVzeScgaW4gdGFpbCBlbHNlICcnCiAgICAgICAgcmFpc2UgQXVkaW9FcnJvcihkZXRhaWwrKCfvvJonK3RhaWwgaWYgdGFpbCBlbHNlICcnKSthZHZpY2UpCgogICAgZGVmIF9fZXhpdF9fKHNlbGYsKmFyZ3MpOgogICAgICAgIHNlbGYuY2xvc2UoKQoKICAgIGRlZiBjbG9zZShzZWxmLCBkcmFpbj1GYWxzZSwgY2FuY2VsX2V2ZW50PU5vbmUpOgogICAgICAgIHByb2Msc2VsZi5wcm9jPXNlbGYucHJvYyxOb25lCiAgICAgICAgaWYgbm90IHByb2M6cmV0dXJuIFRydWUKICAgICAgICBjYW5jZWxsZWQ9bGFtYmRhOnNlbGYuc3RvcC5pc19zZXQoKSBvciBib29sKGNhbmNlbF9ldmVudCBhbmQgY2FuY2VsX2V2ZW50LmlzX3NldCgpKQogICAgICAgIHdhc19jYW5jZWxsZWQ9Y2FuY2VsbGVkKCkKICAgICAgICB0aW1lZF9vdXQ9RmFsc2UKICAgICAgICBpZiBkcmFpbiBhbmQgbm90IHNlbGYuY2FwdHVyZSBhbmQgcHJvYy5zdGRpbjoKICAgICAgICAgICAgcHJvYy5zdGRpbi5jbG9zZSgpCiAgICAgICAgICAgICMgRU9GIGxldHMgYXBsYXkgcGxheSBpdHMgcGlwZS9kZXZpY2UgYnVmZmVycyBvdXQgbmF0dXJhbGx5LiBBIGZpeGVkCiAgICAgICAgICAgICMgb25lLXNlY29uZCB3YWl0IGNhbiBraWxsIGF1ZGlibGUgdGFpbCBhdWRpbyBhbmQgbWFudWZhY3R1cmUgRUlOVFIuCiAgICAgICAgICAgIGRlYWRsaW5lPW1heCh0aW1lLm1vbm90b25pYygpKzMsc2VsZi5wbGF5YmFja191bnRpbCsxKQogICAgICAgICAgICB3aGlsZSBwcm9jLnBvbGwoKSBpcyBOb25lOgogICAgICAgICAgICAgICAgaWYgd2FzX2NhbmNlbGxlZCBvciBjYW5jZWxsZWQoKToKICAgICAgICAgICAgICAgICAgICB3YXNfY2FuY2VsbGVkPVRydWUKICAgICAgICAgICAgICAgICAgICBicmVhawogICAgICAgICAgICAgICAgcmVtYWluaW5nPWRlYWRsaW5lLXRpbWUubW9ub3RvbmljKCkKICAgICAgICAgICAgICAgIGlmIHJlbWFpbmluZzw9MDoKICAgICAgICAgICAgICAgICAgICB0aW1lZF9vdXQ9VHJ1ZQogICAgICAgICAgICAgICAgICAgIGJyZWFrCiAgICAgICAgICAgICAgICB0cnk6cHJvYy53YWl0KHRpbWVvdXQ9bWluKC4wNSxyZW1haW5pbmcpKQogICAgICAgICAgICAgICAgZXhjZXB0IHN1YnByb2Nlc3MuVGltZW91dEV4cGlyZWQ6cGFzcwogICAgICAgIHdhc19jYW5jZWxsZWQ9d2FzX2NhbmNlbGxlZCBvciBjYW5jZWxsZWQoKQogICAgICAgIGlmIHByb2MucG9sbCgpIGlzIE5vbmU6CiAgICAgICAgICAgIHByb2MudGVybWluYXRlKCkKICAgICAgICAgICAgdHJ5OnByb2Mud2FpdCh0aW1lb3V0PS41KQogICAgICAgICAgICBleGNlcHQgc3VicHJvY2Vzcy5UaW1lb3V0RXhwaXJlZDpwcm9jLmtpbGwoKTtwcm9jLndhaXQodGltZW91dD0uNSkKICAgICAgICBmb3Igc3RyZWFtIGluIChwcm9jLnN0ZGluLHByb2Muc3Rkb3V0KToKICAgICAgICAgICAgaWYgc3RyZWFtOgogICAgICAgICAgICAgICAgdHJ5OnN0cmVhbS5jbG9zZSgpCiAgICAgICAgICAgICAgICBleGNlcHQgKE9TRXJyb3IsVmFsdWVFcnJvcik6cGFzcwogICAgICAgIGlmIHNlbGYuZXJyb3JfdGhyZWFkOnNlbGYuZXJyb3JfdGhyZWFkLmpvaW4oLjUpCiAgICAgICAgaWYgcHJvYy5zdGRlcnI6cHJvYy5zdGRlcnIuY2xvc2UoKQogICAgICAgIGlmIGRyYWluIGFuZCBub3Qgd2FzX2NhbmNlbGxlZDoKICAgICAgICAgICAgaWYgdGltZWRfb3V0OnNlbGYuX2Vycm9yKCfnrYnlvoUgSEFUIOaSreaUvue7k+adn+i2heaXtu+8jOW3sumHiuaUvuacrOasoeaSreaUvui/m+eoiycpCiAgICAgICAgICAgIGlmIHByb2MucmV0dXJuY29kZTpzZWxmLl9lcnJvcignSEFUIOaJrOWjsOWZqOaSreaUvuWksei0pScpCiAgICAgICAgcmV0dXJuIG5vdCB3YXNfY2FuY2VsbGVkIGFuZCBub3QgdGltZWRfb3V0CgoKY2xhc3MgTmF0aXZlTWljcm9waG9uZShfQUxTQSk6CiAgICBkZWYgX19pbml0X18oc2VsZiwgZGV2aWNlPU5vbmUsIHN0b3BfZXZlbnQ9Tm9uZSk6CiAgICAgICAgc3VwZXIoKS5fX2luaXRfXyhkZXZpY2Usc3RvcF9ldmVudCxUcnVlKQoKICAgIGRlZiBkaXNjYXJkX3BlbmRpbmcoc2VsZik6CiAgICAgICAgIiIiRHJvcCBidWZmZXJlZCBvbGQgY2FwdHVyZSBvbmNlIHdoZW4gcmVzdW1pbmcgYWZ0ZXIgbG9jYWwgcGxheWJhY2suIiIiCiAgICAgICAgcHJvYz1zZWxmLnByb2M7ZGlzY2FyZGVkPTAKICAgICAgICBpZiBub3QgcHJvYyBvciBzZWxmLnN0b3AuaXNfc2V0KCk6cmV0dXJuIGRpc2NhcmRlZAogICAgICAgIGZvciBfIGluIHJhbmdlKDE2KToKICAgICAgICAgICAgaWYgc2VsZi5zdG9wLmlzX3NldCgpIG9yIG5vdCBzZWxlY3Quc2VsZWN0KFtwcm9jLnN0ZG91dF0sW10sW10sMClbMF06YnJlYWsKICAgICAgICAgICAgcmF3PW9zLnJlYWQocHJvYy5zdGRvdXQuZmlsZW5vKCksNjU1MzYpCiAgICAgICAgICAgIGlmIG5vdCByYXc6YnJlYWsKICAgICAgICAgICAgZGlzY2FyZGVkKz1sZW4ocmF3KQogICAgICAgIHJldHVybiBkaXNjYXJkZWQKCiAgICBkZWYgcmVhZChzZWxmKToKICAgICAgICBwYWNrZXQ9Ynl0ZWFycmF5KCk7ZGVhZGxpbmU9dGltZS5tb25vdG9uaWMoKSszCiAgICAgICAgd2hpbGUgbm90IHNlbGYuc3RvcC5pc19zZXQoKToKICAgICAgICAgICAgcHJvYz1zZWxmLnByb2MKICAgICAgICAgICAgaWYgbm90IHByb2M6c2VsZi5fZXJyb3IoJ0hBVCDpuqblhYvpo47lt7Lnu4/lhbPpl60nKQogICAgICAgICAgICByZWFkeSxfLF89c2VsZWN0LnNlbGVjdChbcHJvYy5zdGRvdXRdLFtdLFtdLC4wNSkKICAgICAgICAgICAgaWYgcmVhZHk6CiAgICAgICAgICAgICAgICByYXc9b3MucmVhZChwcm9jLnN0ZG91dC5maWxlbm8oKSw2NDAtbGVuKHBhY2tldCkpCiAgICAgICAgICAgICAgICBpZiBub3QgcmF3OnNlbGYuX2Vycm9yKCdIQVQg6bqm5YWL6aOO6Z+z6aKR5rWB5bey57uT5p2fJykKICAgICAgICAgICAgICAgIHBhY2tldC5leHRlbmQocmF3KQogICAgICAgICAgICAgICAgaWYgbGVuKHBhY2tldCk9PTY0MDpyZXR1cm4gYnl0ZXMocGFja2V0KQogICAgICAgICAgICBpZiB0aW1lLm1vbm90b25pYygpPmRlYWRsaW5lOnNlbGYuX2Vycm9yKCdIQVQg6bqm5YWL6aOOIDMg56eS5pyq6L+U5Zue6Z+z6aKRJykKICAgICAgICByZXR1cm4gYicnCgoKY2xhc3MgTmF0aXZlU3BlYWtlcihfQUxTQSk6CiAgICBkZWYgX19pbml0X18oc2VsZiwgZGV2aWNlPU5vbmUsIHN0b3BfZXZlbnQ9Tm9uZSwgY2FuY2VsX2V2ZW50PU5vbmUpOgogICAgICAgIHN1cGVyKCkuX19pbml0X18oZGV2aWNlLHN0b3BfZXZlbnQsRmFsc2UpCiAgICAgICAgc2VsZi5jYW5jZWxfZXZlbnQ9Y2FuY2VsX2V2ZW50CiAgICAgICAgc2VsZi5wY21fb2JzZXJ2ZXI9Tm9uZQogICAgICAgIHNlbGYuX21vdXRoX2xlYXNlPU5vbmUKICAgICAgICBzZWxmLl9tb3V0aF9zdGFydGluZz1GYWxzZQogICAgICAgIHNlbGYuX21vdXRoX2RyYWluaW5nPUZhbHNlCgogICAgZGVmIF9jYW5jZWxsZWQoc2VsZik6CiAgICAgICAgcmV0dXJuIHNlbGYuc3RvcC5pc19zZXQoKSBvciBib29sKHNlbGYuY2FuY2VsX2V2ZW50IGFuZCBzZWxmLmNhbmNlbF9ldmVudC5pc19zZXQoKSkKCiAgICBkZWYgX21vdXRoX3BsYXlpbmcoc2VsZik6CiAgICAgICAgcmV0dXJuIChzZWxmLl9tb3V0aF9zdGFydGluZyBvciBzZWxmLl9tb3V0aF9kcmFpbmluZyBvcgogICAgICAgICAgICAgICAgYm9vbChzZWxmLnByb2MgYW5kIHNlbGYucHJvYy5wb2xsKCkgaXMgTm9uZSBhbmQgdGltZS5tb25vdG9uaWMoKTxzZWxmLnBsYXliYWNrX3VudGlsKy4xNSkpCgogICAgZGVmIGNsb3NlKHNlbGYsZHJhaW49RmFsc2UsY2FuY2VsX2V2ZW50PU5vbmUpOgogICAgICAgIHNlbGYuX21vdXRoX2RyYWluaW5nPWJvb2woZHJhaW4pCiAgICAgICAgdHJ5OnJldHVybiBzdXBlcigpLmNsb3NlKGRyYWluPWRyYWluLGNhbmNlbF9ldmVudD1jYW5jZWxfZXZlbnQpCiAgICAgICAgZmluYWxseToKICAgICAgICAgICAgc2VsZi5fbW91dGhfZHJhaW5pbmc9RmFsc2UKICAgICAgICAgICAgbGVhc2U9Z2V0YXR0cihzZWxmLCdfbW91dGhfbGVhc2UnLE5vbmUpCiAgICAgICAgICAgIHNlbGYuX21vdXRoX2xlYXNlPU5vbmUKICAgICAgICAgICAgaWYgbGVhc2U6bGVhc2UuY2xvc2UoKQoKICAgIGRlZiB3cml0ZShzZWxmLCBkYXRhKToKICAgICAgICBpZiBsZW4oZGF0YSklMjpyYWlzZSBBdWRpb0Vycm9yKCdIQVQg5pS25Yiw5pyq5a+56b2Q55qEIFBDTTE2IOmfs+mikScpCiAgICAgICAgaWYgbm90IGRhdGEgb3Igc2VsZi5fY2FuY2VsbGVkKCk6cmV0dXJuIEZhbHNlCiAgICAgICAgc2VsZi5fbW91dGhfc3RhcnRpbmc9VHJ1ZQogICAgICAgIHRyeToKICAgICAgICAgICAgZnJvbSBhaV9tb3V0aF9sZWFzZSBpbXBvcnQgTW91dGhMZWFzZQogICAgICAgICAgICBpZiBzZWxmLl9tb3V0aF9sZWFzZSBpcyBOb25lOgogICAgICAgICAgICAgICAgc2VsZi5fbW91dGhfbGVhc2U9TW91dGhMZWFzZShzZWxmLl9tb3V0aF9wbGF5aW5nLHNlbGYuX2NhbmNlbGxlZCkKICAgICAgICAgICAgc2VsZi5fbW91dGhfbGVhc2UuYWNxdWlyZSgpCiAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbjoKICAgICAgICAgICAgc2VsZi5jbG9zZSgpCiAgICAgICAgICAgIHJhaXNlCiAgICAgICAgZmluYWxseTpzZWxmLl9tb3V0aF9zdGFydGluZz1GYWxzZQogICAgICAgIGlmIG5vdCBzZWxmLnByb2M6c2VsZi5fb3BlbigpCiAgICAgICAgdmlldz1tZW1vcnl2aWV3KGRhdGEpO2RlYWRsaW5lPXRpbWUubW9ub3RvbmljKCkrMwogICAgICAgIHdoaWxlIHZpZXcgYW5kIG5vdCBzZWxmLl9jYW5jZWxsZWQoKToKICAgICAgICAgICAgcHJvYz1zZWxmLnByb2MKICAgICAgICAgICAgaWYgcHJvYy5wb2xsKCkgaXMgbm90IE5vbmU6c2VsZi5fZXJyb3IoJ0hBVCDmiazlo7Dlmajmkq3mlL7ov5vnqIvlt7Lnu5PmnZ8nKQogICAgICAgICAgICBfLHJlYWR5LF89c2VsZWN0LnNlbGVjdChbXSxbcHJvYy5zdGRpbl0sW10sLjA1KQogICAgICAgICAgICBpZiByZWFkeToKICAgICAgICAgICAgICAgIHRyeTpjb3VudD1vcy53cml0ZShwcm9jLnN0ZGluLmZpbGVubygpLHZpZXdbOjQwOTZdKQogICAgICAgICAgICAgICAgZXhjZXB0IChCbG9ja2luZ0lPRXJyb3IsSW50ZXJydXB0ZWRFcnJvcik6Y29udGludWUKICAgICAgICAgICAgICAgIGV4Y2VwdCBCcm9rZW5QaXBlRXJyb3I6c2VsZi5fZXJyb3IoJ0hBVCDmiazlo7Dlmajml6Dms5XlhpnlhaXpn7PpopEnKQogICAgICAgICAgICAgICAgc3RhcnRzPW1heChzZWxmLnBsYXliYWNrX3VudGlsLHRpbWUubW9ub3RvbmljKCkpCiAgICAgICAgICAgICAgICBzZWxmLnBsYXliYWNrX3VudGlsPXN0YXJ0cytjb3VudC80ODAwMAogICAgICAgICAgICAgICAgIyBOb3RpZmljYXRpb24gaXMgbm9uYmxvY2tpbmcgYW5kIGNhbm5vdCBicmVhayBhdWRpbyBvbiBmYWlsdXJlLgogICAgICAgICAgICAgICAgIyBJdHMgdGltZXN0YW1wIGZvbGxvd3MgYWNjZXB0ZWQgUENNIGJ5dGVzLCBub3QgY2xvdWQgdGV4dCB0aW1pbmcuCiAgICAgICAgICAgICAgICBpZiBzZWxmLnBjbV9vYnNlcnZlcjoKICAgICAgICAgICAgICAgICAgICB0cnk6c2VsZi5wY21fb2JzZXJ2ZXIoYnl0ZXModmlld1s6Y291bnRdKSxzdGFydHMsY291bnQvNDgwMDApCiAgICAgICAgICAgICAgICAgICAgZXhjZXB0IEV4Y2VwdGlvbjpwYXNzCiAgICAgICAgICAgICAgICB2aWV3PXZpZXdbY291bnQ6XQogICAgICAgICAgICAgICAgZGVhZGxpbmU9dGltZS5tb25vdG9uaWMoKSszCiAgICAgICAgICAgIGlmIHRpbWUubW9ub3RvbmljKCk+ZGVhZGxpbmU6c2VsZi5fZXJyb3IoJ0hBVCDmiazlo7DlmajlhpnlhaXotoXml7YnKQogICAgICAgIGlmIHNlbGYuX2NhbmNlbGxlZCgpOgogICAgICAgICAgICBzZWxmLmNsb3NlKCkKICAgICAgICAgICAgcmV0dXJuIEZhbHNlCiAgICAgICAgcmV0dXJuIFRydWUKCiAgICBkZWYgZmluaXNoKHNlbGYpOgogICAgICAgIHJldHVybiBzZWxmLmNsb3NlKGRyYWluPVRydWUsY2FuY2VsX2V2ZW50PXNlbGYuY2FuY2VsX2V2ZW50KQo=
"""####),
        .init(name: "ai_audio_meter.py", size: 1210, sha256: "531f865eae05396fc98b5cefaa294a93dcccd49b7aaa2154377f6d3d82079ddd", base64: ####"""
IiIiTnVtZXJpYyBsZXZlbCBlbnZlbG9wZSBmcm9tIGFjdHVhbCBQQ00xNjsgbm8gbWljcm9waG9uZSBhY2Nlc3Mgb3IgZGVwZW5kZW5jaWVzLiIiIgppbXBvcnQgbWF0aAppbXBvcnQgc3RydWN0CmltcG9ydCB0aW1lCgoKY2xhc3MgQXVkaW9NZXRlcjoKICAgIGRlZiBfX2luaXRfXyhzZWxmLGNsb2NrPXRpbWUubW9ub3RvbmljKToKICAgICAgICBzZWxmLmNsb2NrPWNsb2NrO3NlbGYubGFzdD1Ob25lCiAgICAgICAgc2VsZi5zYW1wbGVzPTA7c2VsZi5lbmVyZ3k9MDtzZWxmLmxvdz0wO3NlbGYuaGlnaD0wCiAgICAgICAgc2VsZi5wYWNrZXRzPTAKCiAgICBkZWYgdXBkYXRlKHNlbGYscGNtKToKICAgICAgICBpZiBub3QgcGNtIG9yIGxlbihwY20pJTI6cmFpc2UgVmFsdWVFcnJvcignaW52YWxpZCBQQ00xNiBwYWNrZXQnKQogICAgICAgIGZvciAodmFsdWUsKSBpbiBzdHJ1Y3QuaXRlcl91bnBhY2soJzxoJyxwY20pOgogICAgICAgICAgICBzZWxmLmVuZXJneSs9dmFsdWUqdmFsdWU7c2VsZi5zYW1wbGVzKz0xCiAgICAgICAgICAgIHNlbGYubG93PW1pbihzZWxmLmxvdyx2YWx1ZSk7c2VsZi5oaWdoPW1heChzZWxmLmhpZ2gsdmFsdWUpCiAgICAgICAgc2VsZi5wYWNrZXRzKz0xCiAgICAgICAgbm93PXNlbGYuY2xvY2soKQogICAgICAgIGlmIHNlbGYubGFzdCBpcyBub3QgTm9uZSBhbmQgbm93LXNlbGYubGFzdDwuMTpyZXR1cm4gTm9uZQogICAgICAgIHJtcz1tYXRoLnNxcnQoc2VsZi5lbmVyZ3kvc2VsZi5zYW1wbGVzKS8zMjc2OAogICAgICAgIHBlYWs9bWF4KGFicyhzZWxmLmxvdyksYWJzKHNlbGYuaGlnaCkpLzMyNzY4CiAgICAgICAgcmVzdWx0PXsncm1zJzpyb3VuZChybXMsNiksJ3BlYWsnOnJvdW5kKHBlYWssNiksCiAgICAgICAgICAgICAgICAnbWluaW11bSc6cm91bmQoc2VsZi5sb3cvMzI3NjgsNiksJ21heGltdW0nOnJvdW5kKHNlbGYuaGlnaC8zMjc2OCw2KSwKICAgICAgICAgICAgICAgICdkYmZzJzpyb3VuZChtYXgoLTk2LDIwKm1hdGgubG9nMTAobWF4KHJtcywxZS0xMikpKSwxKSwKICAgICAgICAgICAgICAgICdwYWNrZXRzJzpzZWxmLnBhY2tldHMsJ3VwbG9hZGVkX3NlY29uZHMnOnJvdW5kKHNlbGYucGFja2V0cyouMDIsMil9CiAgICAgICAgc2VsZi5sYXN0PW5vdztzZWxmLnNhbXBsZXM9MDtzZWxmLmVuZXJneT0wO3NlbGYubG93PTA7c2VsZi5oaWdoPTAKICAgICAgICByZXR1cm4gcmVzdWx0Cg==
"""####)
    ]
}
