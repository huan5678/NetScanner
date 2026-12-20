import CoreLocation
import CoreWLAN
import ScannerCore
import SwiftUI

@MainActor @Observable final class WirelessWatch: NSObject, CLLocationManagerDelegate {
    private let store: SiteRecord<WirelessHistory>
    private let siteID: String
    private(set) var history: WirelessHistory
    private(set) var running = false
    private(set) var includeNames = false
    private(set) var denied = false
    var pingIP: UInt32?
    private var location: CLLocationManager?
    private var pending = false
    private var token = UUID()
    private var task: Task<Void,Never>?
    private var buffered = 0
    var error: String { store.error }
    var blocked: Bool { store.blocked }

    init(base: URL, siteID: String) {
        self.siteID = siteID
        let file = SiteRecord(base:base,siteID:siteID,name:"wireless",initial:WirelessHistory())
        store = file
        history = file.value
        super.init()
    }

    func setNames(_ enabled: Bool) {
        pending = enabled
        includeNames = false
        guard enabled else { return }
        #if !QA
        if location == nil {
            location = CLLocationManager()
            location?.delegate = self
        }
        if location?.authorizationStatus == .notDetermined { location?.requestWhenInUseAuthorization() }
        refreshPermission()
        #endif
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in self?.refreshPermission() }
    }

    private func refreshPermission() {
        guard let status = location?.authorizationStatus else { return }
        denied = status == .denied || status == .restricted
        includeNames = pending && status == .authorizedAlways
    }

    func start(quality: QualityModel) {
        guard !running, !blocked, quality.online, quality.site.id == siteID else { return }
        running = true
        let generation = token
        task = Task { [weak self,weak quality] in
            var resumed = true
            while let self, let quality, quality.online, generation == self.token, !Task.isCancelled {
                let names = self.includeNames
                let current = await Task.detached(priority:.utility) { Self.capture(names:names) }.value
                guard generation == self.token, quality.online, !Task.isCancelled else { return }
                if self.includeNames == names {
                    self.record(current,quality:quality,resumed:resumed)
                    resumed = false
                }
                do { try await Task.sleep(for:.seconds(5)) } catch { return }
            }
            if self?.token == generation { self?.stop() }
        }
    }

    func stop() {
        task?.cancel()
        token = UUID()
        task = nil
        running = false
        flush()
    }

    func clear() {
        stop()
        if store.change({ $0 = WirelessHistory() }) { history = store.value }
    }

    func flush() {
        guard buffered > 0 else { return }
        if store.change({ $0 = history }) { buffered = 0 }
    }

    private func record(_ sample: WirelessReading, quality: QualityModel, resumed: Bool) {
        var next = sample
        next.route = Monitoring.shared.routes.network?.key.replacingOccurrences(of:"|",with:" · ")
        if let ip = pingIP, quality.targets.contains(ip), !quality.paused {
            next.align(ip,sample:quality.samples[ip]?.last)
        }
        history.append(next,resumed:resumed)
        buffered += 1
        if buffered >= 12 || history.readings.last?.event != nil || history.readings.count == 1 { flush() }
        guard let adapter = next.adapter, next.state != .unknown, next.state != .unavailable else { return }
        quality.alertCenter.receive(AlertSignal(.wifi,key:adapter,target:"Wi-Fi · " + adapter,at:next.time,
            unhealthy:next.state != .connected,detail:next.state.title,interval:5))
    }

    /// Read only the current interface. Never start a Wi-Fi scan or request location coordinates.
    nonisolated static func capture(names: Bool) -> WirelessReading {
        let time = Date()
        guard let interface = CWWiFiClient.shared().interface() else { return .init(time:time,state:.unavailable) }
        let device = interface.interfaceName
        guard interface.powerOn() else { return .init(time:time,state:.off,adapter:device) }
        let channel = interface.wlanChannel()
        let rssi = interface.rssiValue()
        let noise = interface.noiseMeasurement()
        let rate = interface.transmitRate()
        let ssid = names ? interface.ssid() : nil
        let bssid = names ? interface.bssid() : nil
        let connected = ssid != nil || bssid != nil || rssi < 0 || rate > 0
        let state: WirelessState = connected ? .connected :
            (interface.interfaceMode().rawValue == 0 && channel == nil ? .disconnected : .unknown)
        let widths = [1:20,2:40,3:80,4:160]
        return .init(time:time,state:state,adapter:device,ssid:ssid,bssid:bssid,rssi:rssi,noise:noise,
                     channel:channel?.channelNumber,width:channel.flatMap { widths[$0.channelWidth.rawValue] },rate:rate)
    }

    #if QA
    func demo(_ scenario: Int) {
        history = WirelessHistory()
        let start = Date().addingTimeInterval(-145)
        denied = scenario == 1
        includeNames = scenario == 0
        for i in 0..<30 {
            let t = start.addingTimeInterval(Double(i*5))
            let lost = (12...14).contains(i)
            var sample = WirelessReading(time:t,state:scenario == 2 ? .unavailable : lost ? .disconnected : .connected,
                adapter:scenario == 2 ? nil : "en0",ssid:includeNames ? "Plant QA" : nil,
                bssid:includeNames ? (i < 26 ? "02:11:22:33:44:01" : "02:11:22:33:44:02") : nil,
                rssi:-59+Int(14*sin(Double(i)*0.43)),noise:-91,channel:i < 26 ? 36 : 44,width:80,rate:866.7)
            if scenario != 2 {
                sample.route = i < 15 ? "en0 · 192.0.2.1" : "en0 · 192.0.2.2"
                sample.align(IPv4.parse("192.0.2.1")!,sample:PingSample(t:t,rtt:lost ? nil : 2.4))
            }
            history.append(sample)
        }
    }
    #endif
}
