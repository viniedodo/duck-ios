import Foundation

/// 在 Zero 上执行的远端命令。全部是本项目自写的小脚本，只读系统状态或把 stdin/stdout
/// 接到一个 Unix socket；不上传、不改写 Zero 上任何文件，不需要 sudo。
///
/// 上游 PC 中控的做法相同：用 SSH 本地转发（`ssh -L 127.0.0.1:PORT:/run/robotd.sock`）或
/// `ssh … python3 -u -c <源码>` 把字节接到 robotd 的 Unix socket（见 socket_transport.py、
/// input_channel.py）。SwiftNIO SSH 不支持 OpenSSH 的 streamlocal 转发扩展，所以这里统一用
/// exec + python3 小桥（Zero 镜像自带 python3，上游中控也依赖它）。
public enum RemoteCommands {
    public static let robotdSocket = "/run/robotd.sock"
    public static let tofdSocket = "/run/tofd/tof.sock"

    /// POSIX shell 单引号转义。
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    /// 合法的 Unix socket 绝对路径（与上游 socket_transport._path 同样的限制）。
    public static func isValidSocketPath(_ p: String) -> Bool {
        p.hasPrefix("/") && p.utf8.count <= 103 && !p.contains(where: { "\r\n\0:".contains($0) })
    }

    static let bridgeSource = """
    import os,socket,sys,threading
    p=sys.argv[1]
    s=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
    s.settimeout(3)
    try:
        s.connect(p)
    except OSError as e:
        sys.stderr.write("connect %s: %s\\n"%(p,e));sys.stderr.flush();sys.exit(3)
    s.settimeout(None)
    def up():
        try:
            while True:
                b=os.read(0,65536)
                if not b:break
                s.sendall(b)
        except OSError:
            pass
        finally:
            try:s.shutdown(socket.SHUT_WR)
            except OSError:pass
    threading.Thread(target=up,daemon=True).start()
    out=sys.stdout.buffer
    while True:
        try:b=s.recv(65536)
        except OSError:break
        if not b:break
        out.write(b);out.flush()
    """

    /// stdin ↔ Unix socket 字节桥。
    public static func bridge(socketPath: String) throws -> String {
        guard isValidSocketPath(socketPath) else { throw RemoteCommandError.invalidSocketPath(socketPath) }
        return "exec python3 -u -c " + shellQuote(bridgeSource) + " " + shellQuote(socketPath)
    }

    static let systemInfoSource = """
    import json,os,socket,sys,threading,time
    from pathlib import Path
    def bye():
        try:
            while os.read(0,4096):pass
        except OSError:pass
        os._exit(0)
    threading.Thread(target=bye,daemon=True).start()
    def bits(p):
        return sum(int(w,16)<<(64*i) for i,w in enumerate(reversed(p.read_text().split())))
    def pads():
        out=[]
        for n in sorted(Path("/sys/class/input").glob("event*")):
            try:
                d=n/"device";name=(d/"name").read_text().strip()
                k=bits(d/"capabilities/key");a=bits(d/"capabilities/abs")
                if (k&((1<<0x130)|(1<<0x120))) and a&3==3:
                    out.append({"name":name,"event":n.name,"web":name=="Microduck R17 Web Xbox"})
            except (OSError,ValueError):pass
        return out
    def rd(p):
        try:return json.loads(Path(p).read_text())
        except (OSError,ValueError):return None
    last=None
    while True:
        d={"hostname":socket.gethostname(),"at":time.time(),"identities":{}}
        try:d["uptime_s"]=float(Path("/proc/uptime").read_text().split()[0])
        except (OSError,ValueError):pass
        try:
            m={a:int(b.split()[0])*1024 for a,b in (x.split(":",1) for x in Path("/proc/meminfo").read_text().splitlines())}
            d["memory_total"]=m.get("MemTotal");d["memory_available"]=m.get("MemAvailable")
        except (OSError,ValueError):pass
        try:
            c=[int(x) for x in Path("/proc/stat").read_text().splitlines()[0].split()[1:9]]
            cur=(sum(c),c[3]+c[4])
            if last and cur[0]>last[0]:d["cpu_percent"]=100*(1-(cur[1]-last[1])/(cur[0]-last[0]))
            last=cur
        except (OSError,ValueError,IndexError):pass
        try:d["load_average"]=list(os.getloadavg())
        except OSError:pass
        t=[]
        for p in Path("/sys/class/thermal").glob("thermal_zone*/temp"):
            try:t.append(float(p.read_text())/1000)
            except (OSError,ValueError):pass
        d["cpu_temp_c"]=max(t) if t else None
        for s in ("robotd","tofd","mediad","padd","updaterd","configd"):
            v=rd("/run/%s/identity.json"%s)
            if isinstance(v,dict):d["identities"][s]=v
        v=rd("/run/mediad/capture.json")
        if isinstance(v,dict):d["camera_capture"]=v
        d["gamepads"]=pads()
        sys.stdout.write(json.dumps(d,ensure_ascii=False,allow_nan=False)+"\\n");sys.stdout.flush()
        time.sleep(2)
    """

    /// 每 2 秒输出一行只读系统信息；stdin 关闭即退出。
    public static func systemInfo() -> String {
        "exec python3 -u -c " + shellQuote(systemInfoSource)
    }
}

public enum RemoteCommandError: Error, Equatable {
    case invalidSocketPath(String)
}
