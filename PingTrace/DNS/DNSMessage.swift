import Foundation

enum DNSError: LocalizedError {
    case malformed
    case timeout
    case invalidServer
    case invalidName
    case noRecords
    case rcode(Int)
    case http(Int)
    case socket(Int32)
    case system(String)

    var errorDescription: String? {
        switch self {
        case .malformed: return "DNS 响应格式错误"
        case .timeout: return "DNS 查询超时"
        case .invalidServer: return "DNS 服务器地址无效"
        case .invalidName: return "域名格式无效"
        case .noRecords: return "没有找到可用的 A / AAAA 记录"
        case .rcode(let code):
            switch code {
            case 2: return "DNS 服务器故障（SERVFAIL）"
            case 3: return "域名不存在（NXDOMAIN）"
            case 5: return "DNS 服务器拒绝查询（REFUSED）"
            default: return "DNS 错误码 \(code)"
            }
        case .http(let code): return "DoH 请求失败（HTTP \(code)）"
        case .socket(let code): return "DNS 套接字错误：\(String(cString: strerror(code)))"
        case .system(let message): return "系统解析失败：\(message)"
        }
    }
}

/// 极简 DNS 报文编解码（RFC 1035），用于自定义 UDP DNS 与 DoH（RFC 8484）。
enum DNSMessage {
    static let typeA: UInt16 = 1
    static let typeCNAME: UInt16 = 5
    static let typePTR: UInt16 = 12
    static let typeAAAA: UInt16 = 28

    struct Record: Sendable {
        let name: String
        let type: UInt16
        let ttl: UInt32
        let value: String
    }

    struct Response: Sendable {
        let id: UInt16
        let rcode: Int
        let truncated: Bool
        let answers: [Record]

        var addresses: [IPAddress] {
            answers.compactMap { ($0.type == DNSMessage.typeA || $0.type == DNSMessage.typeAAAA) ? IPAddress($0.value) : nil }
        }
        var cnames: [String] { answers.filter { $0.type == DNSMessage.typeCNAME }.map(\.value) }
    }

    static func query(name: String, type: UInt16, id: UInt16) throws -> [UInt8] {
        var bytes: [UInt8] = [
            UInt8(id >> 8), UInt8(id & 0xFF),
            0x01, 0x00,             // RD = 1
            0x00, 0x01,             // QDCOUNT
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
        let trimmed = name.hasSuffix(".") ? String(name.dropLast()) : name
        guard !trimmed.isEmpty else { throw DNSError.invalidName }
        for label in trimmed.split(separator: ".", omittingEmptySubsequences: false) {
            let utf8 = Array(label.utf8)
            guard !utf8.isEmpty, utf8.count < 64 else { throw DNSError.invalidName }
            bytes.append(UInt8(utf8.count))
            bytes += utf8
        }
        bytes.append(0)
        bytes += [UInt8(type >> 8), UInt8(type & 0xFF), 0x00, 0x01] // QTYPE, QCLASS=IN
        return bytes
    }

    static func parse(_ b: [UInt8]) throws -> Response {
        guard b.count >= 12 else { throw DNSError.malformed }
        let id = be16(b, 0)
        let flags = be16(b, 2)
        let rcode = Int(flags & 0x000F)
        let truncated = (flags & 0x0200) != 0
        let qdCount = Int(be16(b, 4))
        let anCount = Int(be16(b, 6))

        var offset = 12
        for _ in 0..<qdCount {
            _ = try readName(b, at: &offset)
            offset += 4
        }

        var records: [Record] = []
        for _ in 0..<anCount {
            let name = try readName(b, at: &offset)
            guard offset + 10 <= b.count else { throw DNSError.malformed }
            let type = be16(b, offset)
            let ttl = (UInt32(be16(b, offset + 4)) << 16) | UInt32(be16(b, offset + 6))
            let length = Int(be16(b, offset + 8))
            offset += 10
            guard offset + length <= b.count else { throw DNSError.malformed }

            var value: String?
            switch type {
            case typeA where length == 4, typeAAAA where length == 16:
                value = IPAddress(bytes: Array(b[offset..<(offset + length)]))?.string
            case typeCNAME, typePTR:
                var cursor = offset
                value = try readName(b, at: &cursor)
            default:
                value = nil
            }
            if let value { records.append(Record(name: name, type: type, ttl: ttl, value: value)) }
            offset += length
        }
        return Response(id: id, rcode: rcode, truncated: truncated, answers: records)
    }

    /// 读取（可能带压缩指针的）域名
    static func readName(_ b: [UInt8], at start: inout Int) throws -> String {
        var labels: [String] = []
        var offset = start
        var jumped = false
        var jumps = 0
        while true {
            guard offset < b.count else { throw DNSError.malformed }
            let length = Int(b[offset])
            if length == 0 {
                offset += 1
                break
            }
            if (length & 0xC0) == 0xC0 {
                guard offset + 1 < b.count else { throw DNSError.malformed }
                let pointer = ((length & 0x3F) << 8) | Int(b[offset + 1])
                if !jumped { start = offset + 2 }
                jumped = true
                offset = pointer
                jumps += 1
                if jumps > 32 { throw DNSError.malformed }
                continue
            }
            offset += 1
            guard offset + length <= b.count else { throw DNSError.malformed }
            labels.append(String(decoding: b[offset..<(offset + length)], as: UTF8.self))
            offset += length
        }
        if !jumped { start = offset }
        return labels.joined(separator: ".")
    }

    private static func be16(_ b: [UInt8], _ i: Int) -> UInt16 {
        guard i + 1 < b.count else { return 0 }
        return (UInt16(b[i]) << 8) | UInt16(b[i + 1])
    }
}
