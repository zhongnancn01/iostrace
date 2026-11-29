import Foundation
import SwiftData

/// 历史记录（SwiftData）。完整测量数据以 JSON 快照形式保存。
@Model
final class SessionRecord {
    var id: UUID = UUID()
    var kindRaw: String = SessionKind.ping.rawValue
    var target: String = ""
    var address: String = ""
    var date: Date = Date()
    var summary: String = ""
    var isFavorite: Bool = false
    @Attribute(.externalStorage) var payload: Data = Data()

    init(kind: SessionKind, target: String, address: String, date: Date, summary: String, payload: Data) {
        self.id = UUID()
        self.kindRaw = kind.rawValue
        self.target = target
        self.address = address
        self.date = date
        self.summary = summary
        self.payload = payload
    }

    var kind: SessionKind { SessionKind(rawValue: kindRaw) ?? .ping }

    var pingSnapshot: PingSnapshot? {
        guard kind == .ping else { return nil }
        return try? JSONDecoder.snapshot.decode(PingSnapshot.self, from: payload)
    }

    var traceSnapshot: TraceSnapshot? {
        guard kind == .trace else { return nil }
        return try? JSONDecoder.snapshot.decode(TraceSnapshot.self, from: payload)
    }

    static func make(from snapshot: PingSnapshot) -> SessionRecord? {
        guard let data = try? JSONEncoder.snapshot.encode(snapshot) else { return nil }
        let s = snapshot.stats
        let summary = "\(s.received)/\(s.sent) · 平均 \(Format.ms(s.avgRTT)) ms · 丢包 \(Format.percent(s.loss))"
        return SessionRecord(kind: .ping, target: snapshot.target, address: snapshot.address.string,
                             date: snapshot.startDate, summary: summary, payload: data)
    }

    static func make(from snapshot: TraceSnapshot) -> SessionRecord? {
        guard let data = try? JSONEncoder.snapshot.encode(snapshot) else { return nil }
        let hops = snapshot.hops.last?.ttl ?? 0
        let summary = "\(hops) 跳 · " + (snapshot.reached ? "已到达目标" : "未到达目标")
        return SessionRecord(kind: .trace, target: snapshot.target, address: snapshot.address.string,
                             date: snapshot.startDate, summary: summary, payload: data)
    }
}

extension JSONEncoder {
    static var snapshot: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var snapshot: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
