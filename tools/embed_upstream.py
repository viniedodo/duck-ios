#!/usr/bin/env python3
"""把上游 V315 的 gamepad_repair.py 与 manage_stdin.WRAPPER_SOURCE 原样嵌入 Swift（不改一个字节）。

用法：python3 tools/embed_upstream.py <Microduck-Console-Studio-V315 目录>
"""
import hashlib, importlib.util, pathlib, sys

src = pathlib.Path(sys.argv[1])
out = pathlib.Path(__file__).resolve().parent.parent / 'Packages/DuckCore/Sources/DuckCore/Upstream/UpstreamScripts.swift'
repair = (src / 'gamepad_repair.py').read_text(encoding='utf-8')
spec = importlib.util.spec_from_file_location('manage_stdin', src / 'manage_stdin.py')
ms = importlib.util.module_from_spec(spec); spec.loader.exec_module(ms)
wrapper = ms.WRAPPER_SOURCE
D = '####'
for name, text in (('gamepad_repair.py', repair), ('WRAPPER_SOURCE', wrapper)):
    assert '"""' + D not in text and '\\' + D not in text, name
    assert '\r' not in text, name

def lit(text):
    # 多行字符串字面量不含最后一个换行之前的那一个换行，所以总是在末尾补一个空行。
    return D + '"""\n' + text + '\n"""' + D

h = lambda t: hashlib.sha256(t.encode()).hexdigest()
swift = f'''// 自动生成：tools/embed_upstream.py。请勿手改。
// 来源：Microduck Console Studio V315（https://github.com/kissqy/Microduck-kissqy），
// 个人非商业使用许可 1.0，原样再分发，未作修改。见 LICENSE / NOTICE.md。
// gamepad_repair.py sha256 {h(repair)}
// manage_stdin.WRAPPER_SOURCE sha256 {h(wrapper)}

public enum UpstreamScripts {{
    /// V315 `gamepad_repair.py` 全文（手柄连接修复事务，在 Zero 上以 root 运行）。
    public static let gamepadRepair: String = {lit(repair)}

    /// V315 `manage_stdin.WRAPPER_SOURCE`：把 sudo 认证与业务 stdin 分开的固定包装器。
    public static let manageWrapper: String = {lit(wrapper)}

    public static let gamepadRepairSHA256 = "{h(repair)}"
    public static let manageWrapperSHA256 = "{h(wrapper)}"
    /// `manage_stdin.MAGIC`
    public static let manageMagic = "\\u{{0}}MICRODUCK-MANAGE-STDIN-V1\\u{{0}}"
}}
'''
out.write_text(swift, encoding='utf-8')
print(out, h(repair), h(wrapper))
