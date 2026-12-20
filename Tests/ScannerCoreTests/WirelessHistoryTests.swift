import Foundation
import Testing
@testable import ScannerCore

private let wifiTime = Date(timeIntervalSince1970:1_700_000_000)
private func reading(_ t: Int, _ bssid: String? = nil, ssid: String? = "Fixture", state: WirelessState = .connected) -> WirelessReading {
    WirelessReading(time:wifiTime.addingTimeInterval(Double(t)),state:state,adapter:"en0",ssid:ssid,bssid:bssid,
                    rssi:-55,noise:-93,channel:36,width:80,rate:866)
}
private let ap1 = "02:00:00:00:01:02", ap2 = "02:00:00:00:01:03"

@Test func wirelessRoamingNeedsBothIDsAndContinuousSampling() {
    var h = WirelessHistory()
    h.append(reading(0,ap1))
    h.append(reading(5,ap2))
    h.append(reading(10,ap1,ssid:"Other"))
    h.append(reading(15,nil,ssid:"Other"))
    h.append(reading(20,ap2,ssid:"Other"))
    h.append(reading(40,ap1))
    h.append(reading(45,ap2),resumed:true)
    h.append(reading(50,ap1,ssid:nil))
    h.append(reading(51,ap2,ssid:nil))
    #expect(h.readings.map(\.event) == [nil,.bssidChange,.networkChange,nil,nil,.gap,.gap,nil,nil])
    #expect(h.readings.first?.snr == 38)
    var changed = WirelessHistory()
    changed.append(reading(0,nil,ssid:"A"))
    changed.append(reading(5,nil,ssid:"B"))
    #expect(changed.readings.last?.event == .networkChange)
}

@Test func missingAdapterAndInvalidFieldsDoNotInventDisconnects() throws {
    var h = WirelessHistory()
    h.append(reading(0,ap1))
    h.append(reading(5,state:.unavailable))
    h.append(reading(10,ap1))
    h.append(reading(15,state:.off))
    h.append(reading(20,ap2))
    #expect(h.readings.map(\.event) == [nil,nil,nil,.disconnect,.reconnect])
    #expect(h.readings[1].rssi == nil)
    #expect(h.readings[3].ssid == nil)
    let invalid = WirelessReading(time:wifiTime,state:.connected,bssid:"00:00:00:00:00:00",rssi:0,noise:0,channel:0,rate:.nan)
    #expect(invalid.bssid == nil && invalid.snr == nil && invalid.channel == nil && invalid.rate == nil)
    let copy = try JSONDecoder().decode(WirelessHistory.self,from:JSONEncoder().encode(h))
    #expect(copy.readings == h.readings)
}

@Test func wirelessKeepsAlignedPingAndRouteButRejectsStaleOrFuturePing() {
    var a = reading(0), b = reading(5), c = reading(10)
    a.align(1,sample:PingSample(t:wifiTime.addingTimeInterval(1),rtt:3))
    b.align(1,sample:PingSample(t:wifiTime.addingTimeInterval(4),rtt:nil))
    c.align(1,sample:PingSample(t:wifiTime,rtt:5))
    #expect(a.pingTime == nil && b.pingTime != nil && b.ping == nil && c.pingTime == nil)
    a.route = "A"
    b.route = "B"
    var h = WirelessHistory()
    h.append(a)
    h.append(b)
    #expect(h.readings.last?.routeChanged == true)
}
