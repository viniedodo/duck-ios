import DuckCore
import Foundation

enum AuthMode: String, CaseIterable, Identifiable, Codable {
    case password, deviceKey
    var id: String { rawValue }
    var label: String { self == .password ? "密码" : "本机密钥（Ed25519）" }
}

/// 非敏感设置存 UserDefaults；密码与私钥只在 Keychain。
struct DeviceSettings: Codable, Equatable {
    /// 默认值：任务说明里的家庭网络地址。也可填 radxa-zero3.local 或热点 10.42.0.1。
    var host: String = "192.168.1.189"
    var sshPort: Int = 22
    var username: String = "radxa"
    var authMode: AuthMode = .password
    /// mediad 信令端口（ws://，非 TLS）。上游 console.py `--camera-port` 默认 8443。
    var signallingPort: Int = 8443
    /// mediad 网页/快照端口（GET /frame 返回已摆正的 PNG）。mediad `--web-port` 默认 8080。
    var snapshotPort: Int = 8080
    /// 视频旋转，与上游中控的"旋转"下拉框相同（0/90/180/270，默认 0）。
    var cameraRotation: Int = 0
    var stateHz: Int = 10
    var linearSpeed: Double = 0.15
    var yawRate: Double = 1.0
    var headScale: Double = 1
    var mouthPercent: Double = 100

    var hostKeyID: String { "\(host.lowercased()):\(sshPort)" }
    var passwordAccount: String { "ssh-password:\(username)@\(host.lowercased()):\(sshPort)" }

    var sudoAccount: String { "sudo-password:\(username)@\(host.lowercased()):\(sshPort)" }

    static let deviceKeyAccount = "device-ed25519"

    var padSettings: PadSettings {
        PadSettings(linearSpeed: linearSpeed, yawRate: yawRate, headScale: headScale, mouthPercent: mouthPercent)
    }

    static func load() -> DeviceSettings {
        guard let d = UserDefaults.standard.data(forKey: "deviceSettings"),
              let s = try? JSONDecoder().decode(DeviceSettings.self, from: d) else { return DeviceSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "deviceSettings") }
    }

    /// 主机名或 IPv4 校验（同上游 ssh_connect.normalize_target 的字符集）。
    static func isValidHost(_ h: String) -> Bool {
        let s = h.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.count <= 253 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }), s.first.map({ $0.isLetter || $0.isNumber }) == true else { return false }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            return parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
        }
        return true
    }
}

/// 主机指纹记录（不是秘密），按 host:port 保存。
enum HostKeyStore {
    private static let key = "hostKeyPins"
    static func pinned(_ id: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[id]
    }
    static func pin(_ id: String, fingerprint: String) {
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        d[id] = fingerprint
        UserDefaults.standard.set(d, forKey: key)
    }
    static func forget(_ id: String) {
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        d.removeValue(forKey: id)
        UserDefaults.standard.set(d, forKey: key)
    }
}
