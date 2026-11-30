#!/usr/bin/env python3
"""测试替身：在本机 Unix socket 上模拟 robotd / tofd 的 JSON-RPC 行协议。
只用于 Linux/macOS 上的端到端测试（SSH → exec 桥 → socket），不接触任何真实机器人。
字段形状取自 duck-ipc-proto/src/lib.rs 与 V315 中控 service_data.py。"""
import json, math, os, socket, sys, threading, time

root = sys.argv[1] if len(sys.argv) > 1 else '/tmp/fake-duck'
os.makedirs(root, exist_ok=True)
log_path = os.path.join(root, 'received.jsonl')
log_lock = threading.Lock()
state = {'homed': False, 'enabled': False, 'vx': 0.0}
IDS = [20, 21, 22, 23, 24, 30, 31, 32, 33, 34, 10, 11, 12, 13, 14]
NAMES = ["left_hip_yaw", "left_hip_roll", "left_hip_pitch", "left_knee", "left_ankle",
         "neck_pitch", "head_pitch", "head_yaw", "head_roll", "mouth",
         "right_hip_yaw", "right_hip_roll", "right_hip_pitch", "right_knee", "right_ankle"]


def record(sock_name, msg):
    with log_lock, open(log_path, 'a') as f:
        f.write(json.dumps({'socket': sock_name, 'msg': msg}) + '\n')


def send(conn, lock, obj):
    with lock:
        conn.sendall((json.dumps(obj) + '\n').encode())


def robot_state(t):
    return {"t": t, "move": {"requested": [state['vx'], 0, 0], "applied": [state['vx'], 0, 0]},
            "head": [0, 0, 0, 0], "policy": "walk" if state['enabled'] else "home",
            "safety": {"fallen": False, "limp": not state['homed'], "gravity": [0.0, 0.17, -9.8], "gain": 30},
            "loop": {"hz": 50.0, "missed": 0}, "joints": [0.01 * i for i in range(15)],
            "targets": [0.0] * 15, "odom": {"position": [0, 0, 0], "yaw": 0.0},
            "imu": {"gyro": [0, 0, 0], "quat": [1, 0, 0, 0]}}


def bus_status():
    joints = [{"id": i, "joint": n, "position_raw": 2048 + k, "position_rad": 0.01 * k, "velocity_rad_s": 0.0,
               "voltage_v": 7.4, "temperature_c": 31 + k % 3, "current_ma": 40.0, "calibrated": True,
               "feedback_fresh": True} for k, (i, n) in enumerate(zip(IDS, NAMES))]
    return {"mode": "motion", "phase": "control", "homed": state['homed'], "policy_enabled": state['enabled'],
            "native": {"joints": joints, "torque_state_confirmed": True, "sample_age_ms": 12}}


def handle_robot(conn):
    lock = threading.Lock()
    reader = conn.makefile('rb')
    subscribed = threading.Event()
    def pump(hz):
        t = 0.0
        while subscribed.is_set():
            try:
                send(conn, lock, {"jsonrpc": "2.0", "method": "robot.state", "params": robot_state(t)})
            except OSError:
                return
            t += 1 / hz
            time.sleep(1 / hz)
    try:
        for raw in reader:
            msg = json.loads(raw)
            record('robotd', msg)
            m, i, p = msg.get('method'), msg.get('id'), msg.get('params') or {}
            if m == 'robot.move':
                state['vx'] = p.get('vx', 0)
            if i is None:
                continue
            if m == 'robot.subscribe':
                send(conn, lock, {"jsonrpc": "2.0", "id": i, "result": {"accepted": True, "walk": "walk.onnx", "skills": ["kick_left"]}})
                subscribed.set()
                threading.Thread(target=pump, args=(p.get('hz', 10),), daemon=True).start()
                continue
            result = {"accepted": True}
            if m == 'robot.health':
                result = {"healthy": True, "battery": {"volts": 7.6, "percent": 81},
                          "motors": {"hottest": "left_knee", "max_c": 41.0, "mean_c": 35.5}, "cpu_temp_c": 52.1,
                          "control_loop": {"target_hz": 50, "achieved_hz": 49.9, "ticks": 100, "missed": 0, "last_tick_age_ms": 3},
                          "bus": {"consecutive_errors": 0, "startup_failures": 0}, "imu": {"ready": True, "stale_blocks": 0, "consecutive_stale_blocks": 0}}
            elif m == 'robot.busStatus':
                result = bus_status()
            elif m == 'robot.skills':
                result = {"skills": [{"name": "kick_left", "path": "/opt/robot/policies/kick.onnx", "duration": 0.5}], "built_in": ["sit_toggle"]}
            elif m == 'robot.policies':
                result = {"mode": "walk", "enabled": state['enabled'], "homed": state['homed'], "sitting": False,
                          "slots": [{"slot": "walk", "path": "/opt/robot/policies/current/walk.onnx", "origin": "release", "overridden": False}],
                          "skills": ["kick_left"]}
            elif m == 'pad.bindings':
                result = {"bindings": [{"button": "lb", "skill": "kick_left", "overridden": False}]}
            elif m == 'robot.init':
                state['homed'] = True
            elif m == 'robot.enable':
                state['enabled'] = (not state['enabled']) if p.get('toggle') else bool(p.get('on'))
            elif m == 'robot.stop':
                state['vx'] = 0.0
            elif m == 'robot.relax':
                state['homed'] = False; state['enabled'] = False
            elif m == 'robot.do' and p.get('skill') == 'refuse_me':
                result = {"accepted": False, "reason": "already holding: sit"}
            elif m not in ('robot.do', 'robot.sound', 'robot.shutdown'):
                send(conn, lock, {"jsonrpc": "2.0", "id": i, "error": {"code": -32601, "message": f"{m} not found"}})
                continue
            send(conn, lock, {"jsonrpc": "2.0", "id": i, "result": result})
    except (OSError, ValueError):
        pass
    finally:
        subscribed.clear()
        conn.close()


def handle_tof(conn):
    lock = threading.Lock()
    reader = conn.makefile('rb')
    try:
        for raw in reader:
            msg = json.loads(raw)
            record('tofd', msg)
            if msg.get('method') == 'tof.stream':
                send(conn, lock, {"jsonrpc": "2.0", "id": msg['id'], "result": {"accepted": True, "sensor": "VL53L8CX", "rows": 8, "cols": 8, "hz": 5}})
                seq = 0
                while True:
                    seq += 1
                    d = [300 + 10 * k for k in range(64)]
                    st = [5] * 64; st[0] = 255
                    send(conn, lock, {"jsonrpc": "2.0", "method": "tof.frame", "params": {"seq": seq, "at_us": seq * 200000, "rows": 8, "cols": 8, "distance_mm": d, "status": st}})
                    time.sleep(0.2)
    except (OSError, ValueError):
        pass
    finally:
        conn.close()


def serve(path, handler):
    if os.path.exists(path):
        os.unlink(path)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.bind(path)
    os.chmod(path, 0o666)
    s.listen(16)
    while True:
        c, _ = s.accept()
        threading.Thread(target=handler, args=(c,), daemon=True).start()


threading.Thread(target=serve, args=(os.path.join(root, 'robotd.sock'), handle_robot), daemon=True).start()
threading.Thread(target=serve, args=(os.path.join(root, 'tof.sock'), handle_tof), daemon=True).start()
print('fake robotd ready', root, flush=True)
while True:
    time.sleep(3600)
