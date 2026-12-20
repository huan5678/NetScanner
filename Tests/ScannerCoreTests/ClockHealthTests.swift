import Darwin
import Foundation
import Testing
@testable import ScannerCore

private func ntpSample(_ start: Date, offset: Double, flags: UInt8 = 0x24,
                       stratum: UInt8 = 2, elapsed: Double = 0.022) -> ServiceDatagram.Reply {
    var packet = Data(repeating:0,count:48)
    packet[0] = flags
    packet[1] = stratum
    packet[3] = UInt8(bitPattern:-20)
    for (position,dt) in [(24,0.0),(32,0.010+offset),(40,0.012+offset)] {
        withUnsafeBytes(of:ClockProtocol.stamp(start.addingTimeInterval(dt)).bigEndian) {
            packet.replaceSubrange(position..<(position+8),with:$0)
        }
    }
    return ServiceDatagram.Reply(data:packet,sent:start,received:start.addingTimeInterval(0.022),elapsed:elapsed)
}

@Test func timeProtocolUsesFractionalDelayAndHandlesEra() throws {
    for t in [1_700_000_000.0,2_085_978_495.99,2_200_000_000.0] {
        for offset in [-0.3,0.01,0.099] {
            let sample = ntpSample(Date(timeIntervalSince1970:t),offset:offset)
            let result = ClockProtocol.evaluate(sample,host:"time.example.test",threshold:100)
            let delta = try #require(result.offset)
            let delay = try #require(result.delay)
            #expect(abs(delta - offset*1000) < 0.002)
            #expect(abs(delay - 20) < 0.002)
            #expect(result.verdict == (offset < 0 ? .fail : (offset < 0.05 ? .pass : .uncertain)))
        }
    }
}

@Test func invalidTimeSourcesCannotPass() {
    let date = Date()
    let cases: [(ServiceDatagram.Reply,ClockReading.Status)] = [
        (ntpSample(date,offset:0,flags:0xe4),.unsynchronized),
        (ntpSample(date,offset:0,flags:0x23),.invalid),
        (ntpSample(date,offset:0,stratum:0),.denied),
        (ntpSample(date,offset:0,stratum:16),.unsynchronized),
        (ntpSample(date,offset:0,elapsed:3),.clockStep),
        (.init(data:Data([0]),sent:date,received:date,elapsed:0),.invalid),
        (.init(data:ntpSample(date,offset:0).data,sent:date.addingTimeInterval(-1),received:date,elapsed:1),.invalid)
    ]
    for (packet,expected) in cases {
        let r = ClockProtocol.evaluate(packet,host:"test",threshold:30)
        #expect(r.status == expected)
        #expect(r.verdict == .missing)
        #expect(r.offset == nil)
    }
}

@Test func timeEndpointAndPermitChecks() async {
    for invalid in ["","0.0.0.0","224.1.1.1","ff02::1","10.0.0.1/24","10.0.0.1-2","a b","https://a","a:123","*.test"] {
        #expect(!ServiceHost.valid(invalid))
    }
    for valid in ["127.0.0.1","::1","time.example.test","fe80::1%en0"] { #expect(ServiceHost.valid(valid)) }
    let gate = DeviceGate()
    let permit = gate.readPermit!
    gate.configure(.offline)
    let offline = await ClockProtocol.measure("127.0.0.1",threshold:1,port:12345,gate:gate)
    #expect(offline == nil)
    gate.configure(.readOnly)
    #expect(!gate.ifCurrent(permit) { Issue.record("Old site sent a request") })
}

@Test func ntpLoopbackAndCancel() async throws {
    let fd = socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr = in_addr(s_addr:INADDR_LOOPBACK.bigEndian)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    try withUnsafeMutablePointer(to:&addr) { p in
        try p.withMemoryRebound(to:sockaddr.self,capacity:1) { a in
            try #require(bind(fd,a,length) == 0 && getsockname(fd,a,&length) == 0)
        }
    }
    let port = UInt16(bigEndian:addr.sin_port)
    let fake = Task.detached {
        var timeout = timeval(tv_sec:2,tv_usec:0)
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating:0,count:64), sender = sockaddr(), size = socklen_t(MemoryLayout<sockaddr>.size)
        guard recvfrom(fd,&buffer,64,0,&sender,&size) == 48, buffer[0] == 0x23 else { return false }
        var response = [UInt8](ntpSample(Date(),offset:0.01).data)
        response.replaceSubrange(24..<32,with:buffer[40..<48])
        response.replaceSubrange(40..<48,with:Array(response[32..<40]))
        return sendto(fd,response,48,0,&sender,size) == 48
    }
    let gate = DeviceGate()
    gate.configure(.readOnly)
    let r = await ClockProtocol.measure("127.0.0.1",threshold:100,port:port,gate:gate)
    #expect(await fake.value)
    #expect(r?.status == .synchronized)
    let task = Task { await ClockProtocol.measure("127.0.0.1",threshold:100,port:port,gate:gate) }
    try await Task.sleep(for:.milliseconds(50))
    task.cancel()
    #expect(await task.value == nil)
}
