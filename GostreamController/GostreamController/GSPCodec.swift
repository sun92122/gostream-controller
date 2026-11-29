import Foundation

/// GoStream Protocol (GSP) 混合型態陣列值，支援 Int / Double / String / Bool
nonisolated enum GSPValue: Codable, Equatable, Sendable, CustomStringConvertible {
    case int(Int)
    case double(Double)
    case string(String)
    case bool(Bool)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported GSPValue type"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return Int(v)
        case .bool(let v): return v ? 1 : 0
        case .string(let s): return Int(s)
        }
    }

    var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        case .string(let s): return Double(s)
        case .bool(let v): return v ? 1.0 : 0.0
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let v): return v
        case .int(let v): return String(v)
        case .double(let v): return String(v)
        case .bool(let v): return v ? "true" : "false"
        }
    }

    var description: String {
        switch self {
        case .int(let v): return "\(v)"
        case .double(let v): return String(format: "%.1f", v)
        case .string(let v): return "\"\(v)\""
        case .bool(let v): return v ? "true" : "false"
        }
    }
}

/// GoStream JSON 指令結構
nonisolated struct GSPCommand: Codable, Equatable, Sendable {
    let id: String
    let type: String // "get", "set", "pus"
    let value: [GSPValue]?

    init(id: String, type: String, value: [GSPValue]? = nil) {
        self.id = id
        self.type = type
        self.value = value
    }
}

/// 依據 bitfocus/companion-module-osee-gostream-series (v2.0.0) 實作的二進位封包編解碼器
/// Wire format: [0xEB, 0xA6, 0x00, U16LE(jsonLen + 2), UTF-8 JSON, U16LE(CRC-16 Modbus)]
nonisolated enum GSPCodec {
    static let head1: UInt8 = 0xEB
    static let head2: UInt8 = 0xA6
    static let protoType: UInt8 = 0x00

    static func crc16Modbus(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    static func encode(_ command: GSPCommand) throws -> Data {
        let jsonData = try JSONEncoder().encode(command)
        let lengthField = UInt16(jsonData.count + 2) // JSON + 2 bytes CRC

        var packet = Data(capacity: 5 + jsonData.count + 2)
        packet.append(head1)
        packet.append(head2)
        packet.append(protoType)
        packet.append(UInt8(lengthField & 0xFF))
        packet.append(UInt8((lengthField >> 8) & 0xFF))
        packet.append(jsonData)

        let crc = crc16Modbus(packet)
        packet.append(UInt8(crc & 0xFF))
        packet.append(UInt8((crc >> 8) & 0xFF))
        return packet
    }
}

/// 處理 TCP 串流黏包與拆包重組的位元組緩衝區
nonisolated final class GSPPacketBuffer {
    private var buffer = Data()
    private let decoder = JSONDecoder()

    func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    func feed(_ chunk: Data) -> (commands: [GSPCommand], errors: [String]) {
        buffer.append(chunk)
        var commands: [GSPCommand] = []
        var errors: [String] = []

        while buffer.count >= 7 {
            let b0 = buffer[buffer.startIndex]
            let b1 = buffer[buffer.startIndex + 1]

            if b0 != GSPCodec.head1 || b1 != GSPCodec.head2 {
                if let nextIdx = findHeader(startingAt: 1) {
                    buffer.removeFirst(nextIdx)
                } else {
                    buffer.removeAll(keepingCapacity: true)
                    break
                }
                if buffer.count < 7 { break }
            }

            let proto = buffer[buffer.startIndex + 2]
            let lenLo = UInt16(buffer[buffer.startIndex + 3])
            let lenHi = UInt16(buffer[buffer.startIndex + 4])
            let lengthField = Int(lenLo | (lenHi << 8))

            if lengthField < 2 {
                buffer.removeFirst(2)
                errors.append("封包長度異常 (< 2)")
                continue
            }

            let totalLen = 5 + lengthField
            if buffer.count < totalLen {
                // 等待下一個 TCP chunk
                break
            }

            let rawPacket = Data(buffer.prefix(totalLen))
            buffer.removeFirst(totalLen)

            let payloadForCRC = rawPacket.prefix(totalLen - 2)
            let expectedCRC = GSPCodec.crc16Modbus(payloadForCRC)
            let actualCRCLo = UInt16(rawPacket[totalLen - 2])
            let actualCRCHi = UInt16(rawPacket[totalLen - 1])
            let actualCRC = actualCRCLo | (actualCRCHi << 8)

            if expectedCRC != actualCRC {
                errors.append(String(format: "CRC 校驗失敗 (預期 0x%04X，實收 0x%04X)", expectedCRC, actualCRC))
                continue
            }

            if proto != GSPCodec.protoType {
                errors.append("不支援的協定版本: \(proto)")
                continue
            }

            let jsonSlice = rawPacket.subdata(in: 5..<(totalLen - 2))
            do {
                let cmd = try decoder.decode(GSPCommand.self, from: jsonSlice)
                commands.append(cmd)
            } catch {
                errors.append("JSON 解析失敗: \(error.localizedDescription)")
            }
        }

        return (commands, errors)
    }

    private func findHeader(startingAt offset: Int) -> Int? {
        guard buffer.count >= offset + 2 else { return nil }
        for i in offset..<(buffer.count - 1) {
            if buffer[buffer.startIndex + i] == GSPCodec.head1 &&
               buffer[buffer.startIndex + i + 1] == GSPCodec.head2 {
                return i
            }
        }
        return nil
    }
}
