import Foundation
import Darwin

/// One ordinary DNS question to the explicitly chosen resolver. Never chase referrals
/// or query additional names. Only answers on the requested CNAME chain are returned.
enum DNSCheck {
    static func run(_ check: ServiceCheck, port: UInt16 = 53) async -> ServiceSample? {
        guard check.valid, check.kind != .http, let permit = DeviceGate.shared.readPermit,
              let connection = ServiceDatagram(host:check.resolver,port:port) else { return nil }
        let id = UInt16.random(in:.min ... .max)
        let data = query(check,id:id)
        let reply = await connection.exchange { _ in data }
        guard DeviceGate.shared.readPermit == permit, !Task.isCancelled else { return nil }
        var result = ServiceSample(check:check)
        guard let reply else { result.failure = .noResponse; return result }
        result.lookupMS = reply.elapsed*1000
        do { result.answers = try answers(reply.data,matching:check,id:id) }
        catch let error as ServiceSample.Failure { result.failure = error }
        catch { result.failure = .malformed }
        return result
    }

    static func query(_ check: ServiceCheck,id: UInt16) -> Data {
        let labels = check.endpoint.split(separator:".").map(String.init)
        var bytes = NetScan.dnsQuery(name:labels,type:check.kind.dnsType)
        bytes[0] = UInt8(id >> 8)
        bytes[1] = UInt8(truncatingIfNeeded:id)
        return Data(bytes)
    }

    static func answers(_ data: Data, matching check: ServiceCheck, id: UInt16) throws -> [DNSAnswer] {
        typealias Failure = ServiceSample.Failure
        guard data.count >= 12, data.count <= 65535 else { throw Failure.malformed }
        let b = Array(data)
        func word(_ offset: Int) -> UInt16 { UInt16(b[offset]) << 8 | UInt16(b[offset+1]) }
        guard word(0) == id, word(2) & 0xF800 == 0x8000, word(4) == 1 else { throw Failure.malformed }
        if b[2] & 2 != 0 { throw Failure.truncated }
        if b[3] & 15 != 0 { throw Failure.refused }
        func name(_ offset: inout Int) throws -> String {
            var cursor = offset, next: Int?, labels: [String] = [], visited = Set<Int>()
            var length = 0
            while cursor < b.count && visited.count < 128 && visited.insert(cursor).inserted {
                let count = Int(b[cursor])
                if count == 0 {
                    offset = next ?? (cursor+1)
                    return labels.joined(separator:".").lowercased()
                }
                if count & 192 == 192 {
                    guard cursor+1 < b.count else { throw Failure.malformed }
                    let target = Int(word(cursor) & 0x3fff)
                    guard target >= 12, target < cursor else { throw Failure.malformed }
                    if next == nil { next = cursor+2 }
                    cursor = target
                    continue
                }
                length += count+1
                guard count <= 63, length <= 254, cursor+1+count <= b.count,
                      let label = String(bytes:b[(cursor+1)..<(cursor+1+count)],encoding:.ascii),
                      label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { throw Failure.malformed }
                labels.append(label)
                cursor += 1+count
            }
            throw Failure.malformed
        }
        var i = 12
        guard try name(&i) == check.endpoint.lowercased(), i+4 <= b.count, word(i) == check.kind.dnsType,
              word(i+2) == 1, word(6) <= 512 else { throw Failure.malformed }
        i += 4
        var aliases: [String:String] = [:]
        var records: [(String,DNSAnswer)] = []
        for _ in 0..<Int(word(6)) {
            let owner = try name(&i)
            guard i+10 <= b.count, word(i+2) == 1 else { throw Failure.malformed }
            let type = word(i)
            let ttl = UInt32(word(i+4)) << 16 | UInt32(word(i+6))
            let count = Int(word(i+8))
            i += 10
            guard i+count <= b.count else { throw Failure.malformed }
            let end = i + count
            var value: String?
            if type == 5 {
                let target = try name(&i)
                guard i == end, !target.isEmpty, aliases[owner] == nil else { throw Failure.malformed }
                aliases[owner] = target
                value = target
            } else if type == 1 || type == 28 {
                guard count == (type == 1 ? 4 : 16) else { throw Failure.malformed }
                var buf = [CChar](repeating:0,count:Int(INET6_ADDRSTRLEN))
                let ok = b.withUnsafeBytes { raw in
                    inet_ntop(type == 1 ? AF_INET : AF_INET6,raw.baseAddress!.advanced(by:i),&buf,socklen_t(buf.count)) != nil
                }
                guard ok else { throw Failure.malformed }
                value = buf.withUnsafeBufferPointer { String(cString:$0.baseAddress!) }
            }
            if type == check.kind.dnsType, let value {
                records.append((owner,DNSAnswer(value:value,ttl:ttl > Int32.max ? 0 : ttl)))
            }
            i = end
        }
        var owner = check.endpoint.lowercased()
        if check.kind != .cname {
            var visited = Set<String>()
            while let next = aliases[owner] {
                guard visited.insert(owner).inserted else { throw Failure.malformed }
                owner = next
            }
        }
        return records.compactMap { $0.0 == owner ? $0.1 : nil }
    }
}

extension ServiceSample.Failure: Error {}
