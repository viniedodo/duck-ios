import Foundation

/// 把字节流切成以 `\n` 结尾的行。超过上限的行视为协议错误，
/// 上限沿用上游 agent.py 的 `MAX_LINE = 262144`。
public struct LineFramer: Sendable {
    public static let defaultMaxLine = 262_144
    public let maxLine: Int
    private var buffer = Data()

    public init(maxLine: Int = LineFramer.defaultMaxLine) {
        self.maxLine = maxLine
    }

    public enum FramingError: Error, Equatable {
        case lineTooLong
    }

    /// 追加数据，返回完整的行（不含 `\n`）。
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let idx = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<idx]
            if line.count > maxLine { throw FramingError.lineTooLong }
            lines.append(Data(line))
            buffer.removeSubrange(buffer.startIndex...idx)
        }
        if buffer.count > maxLine { throw FramingError.lineTooLong }
        return lines
    }

    public var pendingBytes: Int { buffer.count }
}
