import Foundation

public enum QualityBand: String, Codable, CaseIterable, Sendable {
    case reply, timeout, sleep, pause, inactive, unsampled, legacy

    public var title: String {
        switch self {
        case .reply: String(localized: "有回應")
        case .timeout: String(localized: "逾時")
        case .sleep: String(localized: "Mac 休眠")
        case .pause: String(localized: "已暫停")
        case .inactive: String(localized: "App 未執行")
        case .unsampled: String(localized: "未取樣")
        case .legacy: String(localized: "舊彙整")
        }
    }
}

public struct QualitySegment: Sendable {
    public let start: Date
    public var end: Date
    public let band: QualityBand
    public let interval: Double?
}

public struct WindowResult: Sendable {
    public let range: DateInterval
    public private(set) var segments: [QualitySegment] = []
    public private(set) var count = 0
    public private(set) var replies = 0
    public private(set) var covered = 0.0
    public private(set) var longest = 0.0
    public private(set) var legacyExcluded = false
    public private(set) var unknownOutage = false
    public private(set) var first: Date?
    public private(set) var last: Date?
    private var sum = 0.0
    public var coverage: Double { range.duration > 0 ? min(100, 100 * covered / range.duration) : 0 }
    public var loss: Double? { count > 0 ? Double(count - replies) * 100 / Double(count) : nil }
    public var average: Double? { replies > 0 ? sum / Double(replies) : nil }

    // 半開區間，以送出時間納入樣本。每筆最多涵蓋一個週期，不延伸到停測區段。
    init(_ history: QualityHistory, ip: UInt32, range: DateInterval) {
        self.range = range
        let changes = history.breaks.filter { $0.ip == nil || $0.ip == ip }.sorted { $0.time < $1.time }
        var cursor = range.start
        var index = 0
        var gap = QualityBand.unsampled
        func append(_ band: QualityBand, until end: Date, period: Double? = nil) {
            guard end > cursor else { return }
            if let prev = segments.last, prev.band == band, prev.interval == period {
                segments[segments.count - 1].end = end
            } else {
                segments.append(QualitySegment(start: cursor, end: end, band: band, interval: period))
            }
            cursor = end
        }
        func fill(to end: Date) {
            while index < changes.count && changes[index].time <= end {
                append(gap, until: changes[index].time)
                gap = changes[index].gap ?? .unsampled
                index += 1
            }
            append(gap, until: end)
        }
        for span in history.spans[ip] ?? [] where span.precise != true && span.end >= range.start && span.start < range.end {
            fill(to: max(range.start, span.start))
            if span.start < range.start || span.end >= range.end || span.count == 0 {
                legacyExcluded = true
            } else {
                count += span.count
                replies += span.replies
                sum += span.sum
                covered += span.duration(in: range)
                if span.count != span.replies { unknownOutage = true }
            }
            append(.legacy, until: min(range.end, span.end))
        }
        var previous: (time: Date, period: Double, band: QualityBand)?
        var run = 0.0
        func finish(to next: Date) {
            guard let p = previous else { return }
            let limit = index < changes.count ? min(next, changes[index].time) : next
            let dt = next.timeIntervalSince(p.time)
            // 相鄰的正常排程容許少量系統抖動，跨過漏測的輪次則中斷。
            let adjacent = next < range.end && dt <= p.period * 1.1
            let end = min(limit, adjacent ? next : p.time.addingTimeInterval(p.period))
            let duration = max(0, end.timeIntervalSince(p.time))
            covered += duration
            run = p.band == .timeout ? run + duration : 0
            longest = max(longest, run)
            append(p.band, until: end, period: p.period)
            if end < next || (index < changes.count && changes[index].time <= next) { run = 0 }
        }
        for block in history.blocks?[ip] ?? [] {
            block.visit(from: range.start, to: range.end) { t, rtt in
                finish(to: t)
                fill(to: t)
                gap = .unsampled
                count += 1
                if let rtt { sum += rtt; replies += 1 }
                first = first ?? t
                last = t
                previous = (t, block.interval, rtt == nil ? .timeout : .reply)
            }
        }
        finish(to: range.end)
        fill(to: range.end)
    }

    public func verdict(_ draft: ReportDraft) -> ReportVerdict {
        guard draft.validWindow, !legacyExcluded, count >= draft.minSamples,
              coverage >= draft.minCoverage, let loss else { return .missing }
        if loss > draft.lossLimit || longest > draft.maxOutage || (average ?? 0) > draft.maxLatency { return .fail }
        return unknownOutage || average == nil ? .missing : .pass
    }

    public func reason(_ d: ReportDraft) -> String {
        if legacyExcluded { return String(localized: "舊彙整無法精準切分，已排除。") }
        if count == 0 { return String(localized: "此時段沒有有效樣本。") }
        if count < d.minSamples { return String(localized: "有效樣本不足") }
        if coverage < d.minCoverage { return String(localized: "監測覆蓋率不足") }
        if let loss, loss > d.lossLimit { return String(localized: "掉封包率超標") }
        if longest > d.maxOutage { return String(localized: "連續失聯超標") }
        if let average, average > d.maxLatency { return String(localized: "平均延遲超標") }
        if unknownOutage { return String(localized: "舊彙整缺少連續逾時紀錄。") }
        return verdict(d).title
    }

    public var durationText: String {
        let minutes = covered.truncatingRemainder(dividingBy: 60) == 0 && range.duration.truncatingRemainder(dividingBy: 60) == 0
        let scale = minutes ? 60.0 : 1.0
        return Self.format(covered / scale) + " / " + Self.format(range.duration / scale) + (minutes ? " min" : " s")
    }

    public var values: [String] {
        [String(count), Self.format(coverage) + "%", loss.map { Self.format($0) + "%" } ?? "—",
         average.map { Self.format($0) + " ms" } ?? "—", count == 0 || unknownOutage ? "—" : Self.format(longest) + " s"]
    }

    public static func format(_ x: Double) -> String {
        x.formatted(.number.locale(ReportLanguage.locale).precision(.fractionLength(0...3)))
    }
}

extension ReportDraft {
    public var validWindow: Bool {
        start < end && minSamples > 0 && (0...100).contains(minCoverage) && (0...100).contains(lossLimit) &&
        maxLatency.isFinite && maxLatency >= 0 && maxOutage.isFinite && maxOutage >= 0
    }

    public var window: DateInterval { DateInterval(start: start, end: max(start, end)) }

    public var limits: [String] {
        ["≥ \(minSamples)", "≥ \(WindowResult.format(minCoverage))%", "≤ \(WindowResult.format(lossLimit))%",
         "≤ \(WindowResult.format(maxLatency)) ms", "≤ \(WindowResult.format(maxOutage)) s"]
    }
    public static var metrics: [String] {
        [String(localized: "有效樣本"), String(localized: "監測覆蓋率"), String(localized: "掉封包率"),
         String(localized: "平均延遲"), String(localized: "最長連續失聯")]
    }

    public func windowClock() -> DateFormatter {
        let f = DateFormatter()
        f.locale = ReportLanguage.locale
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss XXX"
        return f
    }
}

extension QualityHistory {
    public func result(for ip: UInt32, in window: DateInterval) -> WindowResult {
        WindowResult(self, ip: ip, range: window)
    }

    public var latestEnd: Date? {
        spans.compactMap { ip, list in
            guard let last = list.last else { return nil }
            let end = last.end.addingTimeInterval(blocks?[ip]?.last?.interval ?? 1)
            return Date(timeIntervalSinceReferenceDate: ceil(end.timeIntervalSinceReferenceDate))
        }.max()
    }
}

extension WindowResult {
    public func records(_ f: DateFormatter) -> [[String]] {
        var rows = [[String]]()
        if let first = self.first, let last = self.last {
            rows.append([String(localized: "採樣時間"), f.string(from: first), f.string(from: last)])
        }
        var period: Double?
        for segment in segments {
            if let iv = segment.interval {
                if iv == period { continue }
                period = iv
                rows.append([String(localized: "取樣間隔"), f.string(from: segment.start), Self.format(iv) + " s"])
            } else {
                rows.append([segment.band.title, f.string(from: segment.start), f.string(from: segment.end)])
            }
        }
        return rows
    }
}
