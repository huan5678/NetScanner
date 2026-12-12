import Foundation
import Testing
@testable import ScannerCore

@Test func tracerouteParsesSystemOutput() {
    let out = """
    traceroute to 1.1.1.1 (1.1.1.1), 6 hops max, 40 byte packets
     1  192.168.2.1  17.789 ms
     2  59.124.28.254  6.062 ms
     3  10.0.0.9  2.1 ms !H
     4  *
     5  220.128.1.125  3.891 ms
    traceroute: sendto: No route to host
    """
    #expect(Traceroute.parse(out) == [
        .init(n: 1, ip: "192.168.2.1", ms: 17.789),
        .init(n: 2, ip: "59.124.28.254", ms: 6.062),
        .init(n: 3, ip: "10.0.0.9", ms: 2.1),
        .init(n: 4, ip: nil, ms: nil),
        .init(n: 5, ip: "220.128.1.125", ms: 3.891),
    ])
    #expect(Traceroute.arguments(target: "10.20.5.40", wait: 1, maxHops: 30) == ["-n", "-q", "1", "-w", "1", "-m", "30", "10.20.5.40"])
}

@Test func traceHistoryStatsAndSlowHop() {
    var h = TraceHistory()
    let round = { (fw: Double?, lostTail: Bool) -> [Traceroute.Hop] in [
        .init(n: 1, ip: "192.168.1.1", ms: 1),
        .init(n: 2, ip: fw == nil ? nil : "10.10.0.1", ms: fw),
        .init(n: 3, ip: nil, ms: nil),                                        // 從不回應
        .init(n: 4, ip: lostTail ? nil : "10.20.5.40", ms: lostTail ? nil : (fw ?? 30) + 2),
    ] }
    h.record(round(30, false))
    h.record(round(40, false))
    h.record(round(nil, true))
    h.record(round(50, false))
    h.record([])                                                               // 空的一輪不記
    #expect(h.rounds.count == 4)

    let s = h.stats()
    #expect(s.map(\.n) == [1, 2, 3, 4])
    #expect(s[0].loss == 0 && s[0].avg == 1)
    #expect(s[1].loss == 0.25 && s[1].avg == 40 && s[1].best == 30 && s[1].worst == 50 && s[1].median == 40)
    #expect(s[1].ip == "10.10.0.1")
    #expect(s[2].silent && s[2].ip == nil && s[2].loss == 1)
    #expect(s[3].samples == [32, 42, nil, 52])
    #expect(TraceHistory.slowHop(s) == 2)
    #expect(TraceHistory.slowHop(s, threshold: 100) == nil)

    // 路徑變短：最後一輪只有 2 跳，就只列 2 跳；較早輪次的第 1、2 跳照算
    h.record([.init(n: 1, ip: "192.168.1.1", ms: 1), .init(n: 2, ip: "10.10.0.1", ms: 60)])
    #expect(h.stats().map(\.n) == [1, 2])
    #expect(h.stats()[1].samples.count == 5)

    for _ in 0..<(TraceHistory.keep + 3) { h.record(round(30, false)) }
    #expect(h.rounds.count == TraceHistory.keep)
}

@Test func tracerouteRunsAgainstLoopback() async {
    let hops = await Traceroute.run(target: "127.0.0.1", wait: 1, maxHops: 3)
    #expect(hops.first?.ip == "127.0.0.1")
    #expect(hops.first?.ms != nil)
}
