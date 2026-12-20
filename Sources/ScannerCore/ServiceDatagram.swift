import Foundation
import Network

public enum ServiceHost {
    /// One literal address or DNS name. No URLs, subnets, wildcards or numeric shorthand.
    public static func valid(_ name: String) -> Bool {
        if let address = DeviceAddress(name) { return address.singleTarget }
        guard name.utf8.count <= 253, name.contains(where: { $0.isLetter }) else { return false }
        let labels = name.split(separator:".",omittingEmptySubsequences:false)
        return labels.allSatisfy { part in
            (1...63).contains(part.count) && part.first != "-" && part.last != "-"
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}

/// One request and one response to a user-specified service. All mutable state is confined
/// to the connection queue, including timeout, cancellation and completion.
final class ServiceDatagram: @unchecked Sendable {
    struct Reply: Sendable {
        let data: Data
        let sent: Date
        let received: Date
        let elapsed: Double
    }
    private let queue = DispatchQueue(label:"NetScanner.ServiceDatagram")
    private let gate: DeviceGate
    private let connection: NWConnection
    private var continuation: CheckedContinuation<Reply?,Never>?
    private var cancelled = false
    private var sent = false

    init?(host: String, port: UInt16, gate: DeviceGate = .shared) {
        guard ServiceHost.valid(host), let port = NWEndpoint.Port(rawValue:port), port.rawValue > 0 else { return nil }
        self.gate = gate
        connection = NWConnection(host:NWEndpoint.Host(host),port:port,using:.udp)
    }

    func exchange(_ payload: @Sendable @escaping (Date) -> Data) async -> Reply? {
        guard !Task.isCancelled, let permit = gate.readPermit else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                queue.async { [self] in
                    guard !cancelled, continuation == nil else { c.resume(returning:nil); return }
                    continuation = c
                    connection.stateUpdateHandler = { [weak self] status in
                        guard let self else { return }
                        switch status {
                        case .ready: transmit(permit, payload)
                        case .failed, .cancelled: finish(nil)
                        default: break
                        }
                    }
                    guard gate.ifCurrent(permit,perform:{ connection.start(queue:queue) }) else { finish(nil); return }
                    queue.asyncAfter(deadline:.now()+4) { [weak self] in self?.finish(nil) }
                }
            }
        } onCancel: { [self] in queue.async { self.finish(nil) } }
    }

    private func transmit(_ permit: UUID, _ payload: (Date) -> Data) {
        guard !sent, !cancelled else { return }
        sent = true
        let now = Date()
        let start = ProcessInfo.processInfo.systemUptime
        let data = payload(now)
        guard gate.ifCurrent(permit,perform:{
            connection.send(content:data, completion:.contentProcessed { [weak self] error in
                if error != nil { self?.finish(nil) }
            })
        }) else { finish(nil); return }
        connection.receiveMessage { [weak self] data,_,complete,error in
            let received = Date()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard let self, self.gate.readPermit == permit, let data, complete, error == nil else {
                self?.finish(nil)
                return
            }
            self.finish(Reply(data:data,sent:now,received:received,elapsed:elapsed))
        }
    }

    private func finish(_ reply: Reply?) {
        cancelled = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation?.resume(returning:reply)
        continuation = nil
    }
}
