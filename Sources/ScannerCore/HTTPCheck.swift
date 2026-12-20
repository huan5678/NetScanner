import Foundation
import Security

/// A single unauthenticated GET. Keep status and timing only. Never follow Location,
/// offer a credential, persist cookies, or load the response body into an application model.
final class HTTPCheck: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var result: ServiceSample?
    private var request: URLSessionDataTask?
    private var completion: CheckedContinuation<ServiceSample?,Never>?
    private var cancelled = false
    private var permit: UUID?

    func run(_ rule: ServiceCheck) async -> ServiceSample? {
        guard rule.valid, let url = rule.url, !Task.isCancelled, let permit = DeviceGate.shared.readPermit else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration:config,delegate:self,delegateQueue:queue)
        defer { session.invalidateAndCancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                queue.addOperation { [self] in
                    guard !cancelled, completion == nil else { c.resume(returning:nil); return }
                    let task = session.dataTask(with:url)
                    result = ServiceSample(check:rule)
                    self.permit = permit
                    request = task
                    completion = c
                    if !DeviceGate.shared.ifCurrent(permit,perform:{ task.resume() }) { finish(nil) }
                }
            }
        } onCancel: { [self] in
            queue.addOperation { [self] in
                cancelled = true
                request?.cancel()
                finish(nil)
            }
        }
    }

    private func finish(_ sample: ServiceSample?) {
        completion?.resume(returning:sample)
        completion = nil
        request = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        result?.statusCode = response.statusCode
        result?.redirectHost = request.url?.host
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let response = response as? HTTPURLResponse { result?.statusCode = response.statusCode }
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust, let url = result?.check.url, let host = url.host,
           let service = HTTPSService("https://\(host):\(url.port ?? 443)") {
            SecTrustSetNetworkFetchAllowed(trust,false)
            let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
            result?.certificate = CertificateObservation.inspect(chain,for:service,at:Date())
            completionHandler(.performDefaultHandling,nil)
        } else { completionHandler(.cancelAuthenticationChallenge,nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let response = challenge.failureResponse as? HTTPURLResponse { result?.statusCode = response.statusCode }
        urlSession(session,didReceive:challenge,completionHandler:completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let m = metrics.transactionMetrics.first else { return }
        func ms(_ start: Date?,_ end: Date?) -> Double? {
            guard let start, let end, end >= start else { return nil }
            return end.timeIntervalSince(start)*1000
        }
        result?.lookupMS = ms(m.domainLookupStartDate,m.domainLookupEndDate)
        result?.connectMS = ms(m.connectStartDate,m.secureConnectionStartDate ?? m.connectEndDate)
        result?.tlsMS = ms(m.secureConnectionStartDate,m.secureConnectionEndDate)
        result?.firstByteMS = ms(m.fetchStartDate,m.responseStartDate)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard permit == DeviceGate.shared.readPermit, !cancelled else { finish(nil); return }
        if result?.statusCode == nil {
            switch (error as? URLError)?.code {
            case .serverCertificateHasBadDate,.serverCertificateNotYetValid,.serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot,.secureConnectionFailed:
                result?.failure = .trust
            default: result?.failure = .noResponse
            }
        }
        finish(result)
    }
}
