import Foundation
import Testing
@testable import ScannerCore

private let start = Date(timeIntervalSince1970:1000)
private func signal(_ seconds: Double,_ bad: Bool = true) -> AlertSignal {
    AlertSignal(.ping,key:"A",target:"A",at:start.addingTimeInterval(seconds),unhealthy:bad,detail:"Fixture",interval:1)
}

@Test func pendingAndRecoveryAreIndependentOfAcknowledgement() throws {
    var journal = AlertJournal()
    var rule = AlertRule()
    rule.delay = 3
    rule.recovery = 2
    try journal.set(rule,for:.ping)
    let sent0 = journal.observe(signal(0))
    #expect(!sent0)
    #expect(journal.events.first?.state == .pending)
    let sent1 = journal.observe(signal(2))
    #expect(!sent1)
    let sent2 = journal.observe(signal(3))
    #expect(sent2)
    #expect(journal.outstanding == 1)
    let id = try #require(journal.events.first?.id)
    journal.acknowledge(id,note:"Investigating",at:start.addingTimeInterval(4))
    #expect(journal.events[0].state == .processing)
    #expect(journal.outstanding == 0)
    journal.close(id,note:"",at:start.addingTimeInterval(4))
    #expect(journal.events[0].state == .processing)
    let sent3 = journal.observe(signal(5,false))
    #expect(!sent3)
    #expect(journal.events[0].state == .recovering)
    let sent4 = journal.observe(signal(6))
    #expect(!sent4)
    #expect(journal.events[0].state == .processing)
    journal.observe(signal(7,false))
    journal.observe(signal(18,false),discontinuity:true)
    #expect(journal.events[0].state == .recovering)
    journal.observe(signal(19,false))
    #expect(journal.events[0].state == .recovered)
    journal.close(id,note:"Done",at:start.addingTimeInterval(20))
    #expect(journal.events[0].history.last?.detail == "Done")
    #expect(journal.events[0].state == .closed)
    journal.observe(signal(30))
    #expect(journal.events.count == 2)
    #expect(journal.events[0].id != id)
}

@Test func notificationsAreDeduplicatedAcrossReloadAndSnooze() throws {
    var journal = AlertJournal()
    let sent5 = journal.observe(signal(0),maintenance:true)
    #expect(!sent5)
    #expect(journal.events[0].silence == .maintenance)
    let sent6 = journal.observe(signal(1),upstreamDown:true)
    #expect(!sent6)
    #expect(journal.events[0].silence == .upstream)
    let sent7 = journal.observe(signal(2))
    #expect(sent7)
    journal = try JSONDecoder().decode(AlertJournal.self,from:JSONEncoder().encode(journal))
    let sent8 = journal.observe(signal(4))
    #expect(!sent8)
    let id = journal.events[0].id
    journal.snooze(id,until:start.addingTimeInterval(20),at:start.addingTimeInterval(6))
    let sent9 = journal.observe(signal(10))
    #expect(!sent9)
    let sent10 = journal.observe(signal(20))
    #expect(sent10)
    let sent11 = journal.observe(signal(21))
    #expect(!sent11)
    #expect(journal.events.count == 1)
    #expect(journal.events[0].history.contains { $0.silence == .maintenance })
}

@Test func criticalAlertsNeverInheritUpstreamSuppression() throws {
    var journal = AlertJournal()
    var critical = AlertRule()
    critical.severity = .critical
    try journal.set(critical,for:.ping)
    let sent12 = journal.observe(signal(1),upstreamDown:true)
    #expect(sent12)
    #expect(journal.events[0].silence == .none)
    critical.delay = -1
    #expect(throws:(any Error).self) { try journal.set(critical,for:.ping) }
}

@Test func disconnectedSamplesRestartPendingDelay() throws {
    var journal = AlertJournal()
    var rule = AlertRule()
    rule.delay = 60
    try journal.set(rule,for:.ping)
    journal.observe(signal(0))
    journal.observe(signal(1,false))
    #expect(journal.events[0].state == .closed)
    journal.observe(signal(10))
    journal.observe(signal(180),discontinuity:true)
    #expect(journal.events[0].state == .pending)
    let sent13 = journal.observe(signal(240))
    #expect(sent13)
}
