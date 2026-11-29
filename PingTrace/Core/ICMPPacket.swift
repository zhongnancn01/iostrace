import Foundation

/// ICMP 响应类型
enum ICMPResponseKind: Equatable, Sendable {
    case echoReply
    case timeExceeded
    case unreachable(code: UInt8)
}

/// 解析后的 ICMP / ICMPv6 响应
struct ICMPResponse: Sendable {
    let kind: ICMPResponseKind
    let identifier: UInt16
    let sequence: UInt16
    /// 负载中携带的会话标记（用于在内核改写 identifier 时依然能匹配）
    let token: UInt32?
    let from: IPAddress
    /// 回包的 TTL（仅 IPv4 且内核返回了 IP 头时可用）
    let replyTTL: Int?
    let size: Int
    /// 差错报文中引用的原始探测包目的地址（用于确认是我们发往目标的探测包）
    var innerDestination: IPAddress? = nil
}

/// ICMP 报文构造与解析。
///
/// iOS 不允许 SOCK_RAW，但允许 `SOCK_DGRAM + IPPROTO_ICMP / IPPROTO_ICMPV6`（非特权 ICMP 套接字）。
/// - IPv4：发送时需要自行计算校验和；接收时 Darwin 会在数据前附带 IPv4 头。
/// - IPv6：校验和由内核计算（需要伪首部）；接收时不含 IPv6 头。
enum ICMPPacket {
    static let echoRequestV4: UInt8 = 8
    static let echoReplyV4: UInt8 = 0
    static let unreachableV4: UInt8 = 3
    static let timeExceededV4: UInt8 = 11

    static let echoRequestV6: UInt8 = 128
    static let echoReplyV6: UInt8 = 129
    static let unreachableV6: UInt8 = 1
    static let timeExceededV6: UInt8 = 3

    static let headerSize = 8

    // MARK: - 构造

    static func echoRequest(family: IPFamily, identifier: UInt16, sequence: UInt16, token: UInt32, payloadSize: Int) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: headerSize)
        packet[0] = family == .v4 ? echoRequestV4 : echoRequestV6
        packet[1] = 0
        packet[4] = UInt8(identifier >> 8)
        packet[5] = UInt8(identifier & 0xFF)
        packet[6] = UInt8(sequence >> 8)
        packet[7] = UInt8(sequence & 0xFF)

        let size = max(payloadSize, 12)
        var payload = [UInt8](repeating: 0, count: size)
        payload[0] = UInt8((token >> 24) & 0xFF)
        payload[1] = UInt8((token >> 16) & 0xFF)
        payload[2] = UInt8((token >> 8) & 0xFF)
        payload[3] = UInt8(token & 0xFF)
        let ts = DispatchTime.now().uptimeNanoseconds
        for i in 0..<8 {
            payload[4 + i] = UInt8((ts >> UInt64(56 - 8 * i)) & 0xFF)
        }
        if size > 12 {
            for i in 12..<size { payload[i] = UInt8(truncatingIfNeeded: i) }
        }
        packet += payload

        if family == .v4 {
            let sum = checksum(packet)
            packet[2] = UInt8(sum >> 8)
            packet[3] = UInt8(sum & 0xFF)
        }
        return packet
    }

    /// RFC 1071 互联网校验和
    static func checksum(_ data: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < data.count {
            sum += (UInt32(data[i]) << 8) | UInt32(data[i + 1])
            i += 2
        }
        if i < data.count { sum += UInt32(data[i]) << 8 }
        while (sum >> 16) != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(truncatingIfNeeded: sum)
    }

    // MARK: - 解析

    static func parse(_ bytes: [UInt8], family: IPFamily, from socketSource: IPAddress) -> ICMPResponse? {
        var offset = 0
        var replyTTL: Int?
        var from = socketSource
        if family == .v4, bytes.count >= 20, (bytes[0] >> 4) == 4 {
            offset = Int(bytes[0] & 0x0F) * 4
            replyTTL = Int(bytes[8])
            // 以 IP 头中的源地址为准：真正发出该 ICMP 报文的节点
            if let headerSource = IPAddress(bytes: Array(bytes[12..<16])) { from = headerSource }
        }
        guard bytes.count >= offset + headerSize else { return nil }
        let type = bytes[offset]
        let code = bytes[offset + 1]

        switch family {
        case .v4:
            switch type {
            case echoReplyV4:
                return ICMPResponse(kind: .echoReply,
                                    identifier: be16(bytes, offset + 4),
                                    sequence: be16(bytes, offset + 6),
                                    token: be32(bytes, offset + 8),
                                    from: from, replyTTL: replyTTL,
                                    size: bytes.count - offset)
            case timeExceededV4, unreachableV4:
                let inner = offset + headerSize
                guard bytes.count >= inner + 20 else { return nil }
                let ihl = Int(bytes[inner] & 0x0F) * 4
                let icmp = inner + ihl
                guard ihl >= 20, bytes[inner + 9] == 1,
                      bytes.count >= icmp + headerSize, bytes[icmp] == echoRequestV4 else { return nil }
                return ICMPResponse(kind: type == timeExceededV4 ? .timeExceeded : .unreachable(code: code),
                                    identifier: be16(bytes, icmp + 4),
                                    sequence: be16(bytes, icmp + 6),
                                    token: be32(bytes, icmp + 8),
                                    from: from, replyTTL: replyTTL,
                                    size: bytes.count - offset,
                                    innerDestination: IPAddress(bytes: Array(bytes[(inner + 16)..<(inner + 20)])))
            default:
                return nil
            }
        case .v6:
            switch type {
            case echoReplyV6:
                return ICMPResponse(kind: .echoReply,
                                    identifier: be16(bytes, offset + 4),
                                    sequence: be16(bytes, offset + 6),
                                    token: be32(bytes, offset + 8),
                                    from: from, replyTTL: nil,
                                    size: bytes.count - offset)
            case timeExceededV6, unreachableV6:
                let inner = offset + headerSize
                guard bytes.count >= inner + 40 else { return nil }
                // 下一个首部必须是 ICMPv6（58），忽略带扩展首部的情况
                guard bytes[inner + 6] == 58 else { return nil }
                let icmp = inner + 40
                guard bytes.count >= icmp + headerSize, bytes[icmp] == echoRequestV6 else { return nil }
                return ICMPResponse(kind: type == timeExceededV6 ? .timeExceeded : .unreachable(code: code),
                                    identifier: be16(bytes, icmp + 4),
                                    sequence: be16(bytes, icmp + 6),
                                    token: be32(bytes, icmp + 8),
                                    from: from, replyTTL: nil,
                                    size: bytes.count - offset,
                                    innerDestination: IPAddress(bytes: Array(bytes[(inner + 24)..<(inner + 40)])))
            default:
                return nil
            }
        }
    }

    /// 诊断用：把收到的原始数据报概括成一行文字
    static func describe(_ bytes: [UInt8], family: IPFamily, socketSource: IPAddress) -> String {
        var offset = 0
        var head = "len=\(bytes.count) sock=\(socketSource.string)"
        if family == .v4, bytes.count >= 20, (bytes[0] >> 4) == 4 {
            offset = Int(bytes[0] & 0x0F) * 4
            let src = IPAddress(bytes: Array(bytes[12..<16]))?.string ?? "?"
            let dst = IPAddress(bytes: Array(bytes[16..<20]))?.string ?? "?"
            head += " ip[src=\(src) dst=\(dst) ttl=\(bytes[8])]"
        } else {
            head += " (无IP头)"
        }
        guard bytes.count >= offset + 8 else { return head + " 过短" }
        head += " type=\(bytes[offset]) code=\(bytes[offset + 1])"
        let type = bytes[offset]
        let isError = family == .v4 ? (type == 3 || type == 11) : (type == 1 || type == 3)
        if isError {
            let inner = offset + 8
            if family == .v4, bytes.count >= inner + 20 {
                let ihl = Int(bytes[inner] & 0x0F) * 4
                let dst = IPAddress(bytes: Array(bytes[(inner + 16)..<(inner + 20)]))?.string ?? "?"
                let icmp = inner + ihl
                head += " inner[dst=\(dst) proto=\(bytes[inner + 9]) ttl=\(bytes[inner + 8])"
                if bytes.count >= icmp + 8 {
                    head += " t=\(bytes[icmp]) id=\(be16(bytes, icmp + 4)) seq=\(be16(bytes, icmp + 6))"
                }
                head += "]"
            } else if family == .v6, bytes.count >= inner + 48 {
                let dst = IPAddress(bytes: Array(bytes[(inner + 24)..<(inner + 40)]))?.string ?? "?"
                let icmp = inner + 40
                head += " inner[dst=\(dst) nh=\(bytes[inner + 6]) t=\(bytes[icmp]) id=\(be16(bytes, icmp + 4)) seq=\(be16(bytes, icmp + 6))]"
            }
        } else {
            head += " id=\(be16(bytes, offset + 4)) seq=\(be16(bytes, offset + 6))"
        }
        return head
    }

    // MARK: - 通用差错报文解析（UDP Traceroute 使用）

    /// ICMP 差错报文（Time Exceeded / Destination Unreachable）中引用的原始数据包信息
    struct ErrorQuote: Sendable {
        let kind: ICMPResponseKind
        let code: UInt8
        let from: IPAddress
        let innerDestination: IPAddress?
        let innerProtocol: UInt8
        /// 原始包 IP 头之后的数据（例如 UDP 头）
        let innerPayload: [UInt8]
    }

    static func parseError(_ bytes: [UInt8], family: IPFamily, from socketSource: IPAddress) -> ErrorQuote? {
        var offset = 0
        var from = socketSource
        if family == .v4, bytes.count >= 20, (bytes[0] >> 4) == 4 {
            offset = Int(bytes[0] & 0x0F) * 4
            if let headerSource = IPAddress(bytes: Array(bytes[12..<16])) { from = headerSource }
        }
        guard bytes.count >= offset + headerSize else { return nil }
        let type = bytes[offset]
        let code = bytes[offset + 1]
        let inner = offset + headerSize

        switch family {
        case .v4:
            guard type == timeExceededV4 || type == unreachableV4, bytes.count >= inner + 20 else { return nil }
            let ihl = Int(bytes[inner] & 0x0F) * 4
            guard ihl >= 20, bytes.count >= inner + ihl else { return nil }
            return ErrorQuote(kind: type == timeExceededV4 ? .timeExceeded : .unreachable(code: code),
                              code: code, from: from,
                              innerDestination: IPAddress(bytes: Array(bytes[(inner + 16)..<(inner + 20)])),
                              innerProtocol: bytes[inner + 9],
                              innerPayload: Array(bytes[(inner + ihl)...]))
        case .v6:
            guard type == timeExceededV6 || type == unreachableV6, bytes.count >= inner + 40 else { return nil }
            return ErrorQuote(kind: type == timeExceededV6 ? .timeExceeded : .unreachable(code: code),
                              code: code, from: from,
                              innerDestination: IPAddress(bytes: Array(bytes[(inner + 24)..<(inner + 40)])),
                              innerProtocol: bytes[inner + 6],
                              innerPayload: Array(bytes[(inner + 40)...]))
        }
    }

    /// 是否为“端口不可达”（UDP 探测到达目标的标志）
    static func isPortUnreachable(code: UInt8, family: IPFamily) -> Bool {
        family == .v4 ? code == 3 : code == 4
    }

    // MARK: - 字节工具

    static func be16(_ b: [UInt8], _ i: Int) -> UInt16 {
        guard i + 1 < b.count else { return 0 }
        return (UInt16(b[i]) << 8) | UInt16(b[i + 1])
    }

    static func be32(_ b: [UInt8], _ i: Int) -> UInt32? {
        guard i + 3 < b.count else { return nil }
        return (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    /// 不可达代码的可读描述（traceroute 风格）
    static func unreachableDescription(code: UInt8, family: IPFamily) -> String {
        switch family {
        case .v4:
            switch code {
            case 0: return "!N 网络不可达"
            case 1: return "!H 主机不可达"
            case 2: return "!P 协议不可达"
            case 3: return "!p 端口不可达"
            case 4: return "!F 需要分片"
            case 9, 10, 13: return "!X 管理禁止"
            default: return "!\(code) 不可达"
            }
        case .v6:
            switch code {
            case 0: return "!N 无路由"
            case 1: return "!X 管理禁止"
            case 3: return "!H 地址不可达"
            case 4: return "!p 端口不可达"
            default: return "!\(code) 不可达"
            }
        }
    }
}
