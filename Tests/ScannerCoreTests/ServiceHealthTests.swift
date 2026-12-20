import Foundation
import Darwin
import Testing
@testable import ScannerCore

private func dnsRule(_ kind: ServiceCheck.Kind = .a) -> ServiceCheck {
    var rule = ServiceCheck()
    rule.kind = kind
    rule.endpoint = "app.example.test"
    rule.resolver = "127.0.0.1"
    rule.expected = "192.0.2.21"
    return rule
}

private func dnsReply(_ rule: ServiceCheck, value: [UInt8]) -> Data {
    var data = DNSCheck.query(rule,id:42)
    data[2] = 0x81
    data[3] = 0x80
    data[7] = 1
    data.append(contentsOf:[0xc0,12,0,UInt8(rule.kind.dnsType),0,1,0,0,0,90,0,UInt8(value.count)])
    data.append(contentsOf:value)
    return data
}

@Test func resolverMatchesQuestionTypeAndTTL() throws {
    var rule = dnsRule()
    let a = dnsReply(rule,value:[192,0,2,21])
    let answers = try DNSCheck.answers(a,matching:rule,id:42)
    #expect(answers == [DNSAnswer(value:rule.expected,ttl:90)])
    var r = ServiceSample(check:rule)
    r.answers = answers
    r.lookupMS = 4
    #expect(r.passed)
    rule.minimumTTL = 91
    var other = ServiceSample(check:rule)
    other.answers = answers
    other.lookupMS = 4
    #expect(!other.passed)
    #expect(throws: (any Error).self) { try DNSCheck.answers(a,matching:rule,id:43) }
    #expect(throws: (any Error).self) { try DNSCheck.answers(a.dropLast(),matching:rule,id:42) }
    var v6 = dnsRule(.aaaa)
    v6.expected = "2001:db8::1"
    let aaaa = dnsReply(v6,value:[0x20,1,0xd,0xb8]+Array(repeating:0,count:11)+[1])
    #expect(try DNSCheck.answers(aaaa,matching:v6,id:42).first?.value == v6.expected)
    let cname = dnsRule(.cname)
    let alias = dnsReply(cname,value:[3,119,119,119,0xc0,16])
    #expect(try DNSCheck.answers(alias,matching:cname,id:42).first?.value == "www.example.test")
}

@Test func serviceFailureReachesMaskedReport() throws {
    let site = Site(id:"A",name:"Site")
    var rule = ServiceCheck()
    rule.endpoint = "https://private.example.test/health"
    var result = ServiceSample(check:rule)
    result.statusCode = 503
    result.firstByteMS = 3
    #expect(!result.passed)
    let evidence = result.evidence(siteID:site.id)
    let input = ReportInput(site:site,snapshots:[],evidence:[evidence],history:.init())
    var draft = input.initial()
    draft.sections = [.diagnostics]
    draft.sources[.diagnostics] = evidence.id
    let report = AcceptanceReport(input,draft)
    #expect(report.checks.first?.verdict == .fail)
    #expect(report.tables.first?.rows.first?.first?.contains("503") == true)
    #expect(!String(describing:report).contains("private.example.test"))
    var ok = result
    ok.statusCode = 200
    #expect(ok.passed)
    #expect(ServiceSample.availability([ok,result]) == 50)
    for bad in ["https://user:pw@example.test","http://example.test/?secret","http://example.test#fragment","ftp://example.test"] {
        rule.endpoint = bad
        #expect(!rule.valid)
    }
}

@Test func serviceLoopbackDoesNotFollowOrStoreRedirectContent() async throws {
    let fd = socket(AF_INET,SOCK_STREAM,IPPROTO_TCP)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_addr = in_addr(s_addr:INADDR_LOOPBACK.bigEndian)
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    try withUnsafeMutablePointer(to:&addr) { p in
        try p.withMemoryRebound(to:sockaddr.self,capacity:1) { a in
            try #require(bind(fd,a,len) == 0 && getsockname(fd,a,&len) == 0)
        }
    }
    try #require(listen(fd,2) == 0)
    let port = UInt16(bigEndian:addr.sin_port)
    let statuses = [200,503,302]
    let server = Task.detached {
        var paths: [String] = []
        for code in statuses {
            var p = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            guard poll(&p,1,3500) == 1 else { break }
            let client = accept(fd,nil,nil)
            guard client >= 0 else { break }
            defer { close(client) }
            var buffer = [UInt8](repeating:0,count:4096)
            var timeout = timeval(tv_sec:2,tv_usec:0)
            setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
            let n = recv(client,&buffer,buffer.count,0)
            guard n > 0 else { break }
            paths.append(String(decoding:buffer.prefix(n),as:UTF8.self))
            let location = code == 302 ? "Location: http://127.0.0.1:\(port)/hidden?PRIVATE-QUERY\r\n" : ""
            let output = "HTTP/1.1 \(code) Result\r\nConnection: close\r\n\(location)Set-Cookie: PRIVATE-COOKIE=1\r\nContent-Length: 12\r\n\r\nPRIVATE-BODY"
            _ = output.withCString { send(client,$0,output.utf8.count,0) }
        }
        return paths
    }
    for code in statuses {
        var setup = ServiceCheck()
        setup.endpoint = "http://127.0.0.1:\(port)/health"
        let result = await HTTPCheck().run(setup)
        #expect(result?.statusCode == code)
        #expect(result?.firstByteMS != nil)
        #expect(result?.passed == (code == 200))
        if code == 302 { #expect(result?.redirectHost == "127.0.0.1") }
        #expect(try !String(decoding:JSONEncoder().encode(result),as:UTF8.self).contains("PRIVATE-"))
    }
    let requests = await server.value
    #expect(requests.count == 3)
    #expect(requests.allSatisfy { $0.hasPrefix("GET /health ") && !$0.contains("PRIVATE-") })
}

@Test func resolverLoopbackReceivesOneQuestion() async throws {
    let fd = socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_addr = in_addr(s_addr:INADDR_LOOPBACK.bigEndian)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    try withUnsafeMutablePointer(to:&addr) { p in
        try p.withMemoryRebound(to:sockaddr.self,capacity:1) { a in
            try #require(bind(fd,a,length) == 0 && getsockname(fd,a,&length) == 0)
        }
    }
    let rule = dnsRule()
    let fake = Task.detached {
        var timeout = timeval(tv_sec:3,tv_usec:0)
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        var b = [UInt8](repeating:0,count:512), peer = sockaddr(), size = socklen_t(MemoryLayout<sockaddr>.size)
        let n = recvfrom(fd,&b,b.count,0,&peer,&size)
        guard n > 12, Data(b[2..<n]) == DNSCheck.query(rule,id:42).dropFirst(2) else { return false }
        var output = Array(dnsReply(rule,value:[192,0,2,21]))
        output[0] = b[0]
        output[1] = b[1]
        return sendto(fd,output,output.count,0,&peer,size) == output.count
    }
    let r = await DNSCheck.run(rule,port:UInt16(bigEndian:addr.sin_port))
    #expect(await fake.value)
    #expect(r?.passed == true)
    #expect(r?.answers.first?.ttl == 90)
}
