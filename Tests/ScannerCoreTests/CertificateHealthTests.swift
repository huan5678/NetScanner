import Foundation
import Security
import Testing
@testable import ScannerCore

// Public-only, disposable self-signed test certificate with DNS, wildcard and IP SANs.
private let testDER = "MIIB+zCCAaGgAwIBAgIUbP07NYQa0F9rZUfOS3fCuAQNipowCgYIKoZIzj0EAwIwMjETMBEGA1UEAwwKcWEuaW52YWxpZDEbMBkGA1UECgwSTmV0U2Nhbm5lciBGaXh0dXJlMB4XDTI2MTIyMDE2MTQyMFoXDTI3MDMyMDE2MTQyMFowMjETMBEGA1UEAwwKcWEuaW52YWxpZDEbMBkGA1UECgwSTmV0U2Nhbm5lciBGaXh0dXJlMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEMUNtEvM3Sm5PtEFxP3B+hwdHV5mQ8WdfGYwp0CrFvM9SyJV26gS5tK4T6aFNjIXiGmNGNPbwGm/bqFuBkmJOJ6OBlDCBkTAdBgNVHQ4EFgQUn2V4eO4Bx0VCt1eYEDQrNrvYwcgwDwYDVR0TAQH/BAUwAwEB/zBKBgNVHREEQzBBghF0aW1lLmV4YW1wbGUudGVzdIIUKi5wbGFudC5leGFtcGxlLnRlc3SHBMAAAguHECABDbgAAAAAAAAAAAAAAAEwEwYDVR0lBAwwCgYIKwYBBQUHAwEwCgYIKoZIzj0EAwIDSAAwRQIhAIYbSekOjufF1gRGhqj0M9bQInmA4RTDf9Xg5Ob2hojDAiAl85q4tcJZtQfILONhaX9iKDTZS9kFtflAV0H2QHHsZA=="

@Test func certificateEndpointsRejectCredentialsAndPaths() {
    #expect(HTTPSService("EDGE.example.test:8443")?.id == "https://edge.example.test:8443")
    #expect(HTTPSService("https://[2001:db8::1]/")?.host == "2001:db8::1")
    for url in ["", "http://example.test","https://user@example.test","example.test?q=1","example.test#fragment",
                "example.test/a","*.example.test","224.0.0.1","example.test:0","example.test:99999"] {
        #expect(HTTPSService(url) == nil)
    }
}

@Test func certificateSANTimeAndTrustAreIndependent() throws {
    let data = try #require(Data(base64Encoded:testDER))
    let cert = try #require(SecCertificateCreateWithData(nil,data as CFData))
    let date = Date(timeIntervalSinceReferenceDate:819476060+3600)
    for (host,match) in [("time.example.test",true),("a.plant.example.test",true),("a.b.plant.example.test",false),
                         ("plant.example.test",false),("qa.invalid",false),("192.0.2.11",true),("192.0.2.12",false),("[2001:db8::1]",true)] {
        let service = try #require(HTTPSService(host))
        let observation = try #require(CertificateObservation.inspect([cert],for:service,at:date))
        #expect(observation.issuer == "qa.invalid")
        #expect(observation.nameMatches == match)
        #expect(observation.valid(at:date))
        #expect(!observation.trusted)
        #expect(!observation.valid(at:observation.end))
        #expect(!observation.valid(at:observation.start.addingTimeInterval(-1)))
    }
}

@Test func certificateReminderResumesWithoutDuplicatesAndResetsOnRenewal() throws {
    let site = HTTPSService("edge.example.test")!
    let t = Date()
    var entry = CertificateEntry(service:site)
    func make(_ hash: String) -> CertificateObservation {
        .init(id:UUID(),service:site,time:t,issuer:"QA",fingerprint:hash,start:t.addingTimeInterval(-86400),
              end:t.addingTimeInterval(13*86400),dns:[site.host],ips:[],trusted:true,trustReason:"")
    }
    entry.record(make("a"))
    #expect(entry.update(at:t)?.threshold == 14)
    entry = try JSONDecoder().decode(CertificateEntry.self,from:JSONEncoder().encode(entry))
    entry.record(make("a"))
    #expect(entry.update(at:t) == nil)
    try entry.setThresholds([7,3,14,7])
    #expect(entry.thresholds == [14,7,3])
    #expect(entry.update(at:t.addingTimeInterval(10*86400))?.threshold == 3)
    #expect(entry.update(at:t.addingTimeInterval(13*86400))?.threshold == 0)
    #expect(entry.update(at:t.addingTimeInterval(14*86400)) == nil)
    entry.record(make("b"))
    #expect(entry.update(at:t)?.threshold == 14)
    entry.fail("Missing",at:t)
    #expect(entry.latest?.fingerprint == "b")
    #expect(entry.alerts.count == 4)
    #expect(throws:(any Error).self) { try entry.setThresholds([0,7]) }
}
