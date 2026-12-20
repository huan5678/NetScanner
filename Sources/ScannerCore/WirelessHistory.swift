import Foundation

public enum WirelessState: String, Codable, Sendable {
    case connected, disconnected, off, unavailable, unknown
    public var title: String {
        switch self {
        case .connected: String(localized:"已連線")
        case .disconnected: String(localized:"已中斷")
        case .off: String(localized:"Wi-Fi 已關閉")
        case .unavailable: String(localized:"找不到無線網卡")
        case .unknown: String(localized:"無法判定")
        }
    }
}

public struct WirelessReading: Identifiable, Codable, Equatable, Sendable {
    public private(set) var id = UUID()
    public let time: Date
    public let state: WirelessState
    public let adapter: String?
    public let ssid: String?
    public let bssid: String?
    public let rssi: Int?
    public let noise: Int?
    public var snr: Int? {
        guard let rssi, let noise else { return nil }
        return rssi - noise
    }
    public let channel: Int?
    public let width: Int?
    public let rate: Double?
    public var route: String?
    public var pingIP: UInt32?
    public var ping: Double?
    public var pingTime: Date?
    public fileprivate(set) var event: WirelessEvent?
    public fileprivate(set) var routeChanged = false

    public init(time: Date, state: WirelessState, adapter: String? = nil, ssid: String? = nil, bssid: String? = nil,
                rssi: Int? = nil, noise: Int? = nil, channel: Int? = nil, width: Int? = nil, rate: Double? = nil) {
        self.time = time
        self.state = state
        self.adapter = adapter
        let active = state == .connected
        self.ssid = active && ssid?.isEmpty == false ? ssid : nil
        let mac = bssid.flatMap(NetScan.normalizeMAC)
        self.bssid = active && mac != "00:00:00:00:00:00" && mac != "FF:FF:FF:FF:FF:FF" ? mac : nil
        self.rssi = active ? rssi.flatMap { (-127 ... -1).contains($0) ? $0 : nil } : nil
        self.noise = active ? noise.flatMap { (-127 ... -1).contains($0) ? $0 : nil } : nil
        self.channel = active ? channel.flatMap { $0 > 0 ? $0 : nil } : nil
        self.width = active ? width.flatMap { $0 > 0 ? $0 : nil } : nil
        self.rate = active ? rate.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } : nil
    }

    public mutating func align(_ ip: UInt32, sample: PingSample?) {
        guard let sample, time >= sample.t, time.timeIntervalSince(sample.t) <= min(10,max(2,(sample.interval ?? 1)*1.5)) else { return }
        pingTime = sample.t
        pingIP = ip
        ping = sample.rtt
    }
}

public enum WirelessEvent: String, Codable, Sendable {
    case disconnect, reconnect, bssidChange, networkChange, gap
    public var title: String {
        switch self {
        case .disconnect: String(localized:"連線中斷")
        case .reconnect: String(localized:"重新連線")
        case .bssidChange: String(localized:"同網路 BSSID 變更")
        case .networkChange: String(localized:"SSID 變更")
        case .gap: String(localized:"取樣缺口")
        }
    }
}

public struct WirelessHistory: Codable, Sendable {
    public private(set) var readings: [WirelessReading] = []
    public init() {}

    /// Polling sees endpoints, not the precise time or cause of a roam.
    public mutating func append(_ reading: WirelessReading, resumed: Bool = false) {
        var next = reading
        if let last = readings.last {
            guard reading.time > last.time else { return }
            if resumed || reading.time.timeIntervalSince(last.time) > 12 || reading.adapter != last.adapter {
                next.event = .gap
            } else {
                if last.state == .connected && [.off,.disconnected].contains(reading.state) {
                    next.event = .disconnect
                } else if [.off,.disconnected].contains(last.state) && reading.state == .connected {
                    next.event = .reconnect
                } else if last.state == .connected, reading.state == .connected,
                          let before = last.ssid, let after = reading.ssid {
                    if before != after { next.event = .networkChange }
                    else if let a = last.bssid, let b = reading.bssid, a != b { next.event = .bssidChange }
                }
                if let a = last.route, let b = reading.route, a != b { next.routeChanged = true }
            }
        }
        readings.append(next)
        if readings.count > 4320 { readings.removeFirst(readings.count-4320) }
    }
}
