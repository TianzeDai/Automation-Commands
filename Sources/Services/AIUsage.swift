import Foundation

/// 本机 DeepSeek 调用台账。官方 API 没有“按日用量”查询，设置页的今日用量
/// 由应用和各个 Python 脚本在每次调用后追加一行记录后汇总得到。
struct AIUsageSummary {
    var requests = 0
    var promptTokens = 0
    var completionTokens = 0
    var totalTokens = 0
    /// 今日调用按 DeepSeek 官方 token 单价估算的人民币金额。
    var costCNY: Double = 0

    static let empty = AIUsageSummary()

    var isEmpty: Bool { requests == 0 }

    var totalText: String {
        AIUsageFormat.number(totalTokens)
    }

    var costText: String {
        AIUsageFormat.cost(costCNY)
    }
}

enum AIUsageFormat {
    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "zh_CN")
        f.maximumFractionDigits = 0
        return f
    }()

    static func number(_ value: Int) -> String {
        formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func money(_ raw: String, currency: String) -> String {
        let symbol = currency.uppercased() == "USD" ? "$" : "¥"
        guard let value = Double(raw) else { return "\(symbol)\(raw)" }
        return symbol + String(format: "%.2f", value)
    }

    /// 今日消耗固定保留两位小数。
    static func cost(_ value: Double) -> String {
        "¥" + String(format: "%.2f", max(value, 0))
    }
}

/// DeepSeek 官方单价（人民币 / 百万 tokens）。
/// 2026 年价格页：deepseek-flash 与 deepseek-v4-pro 分高峰/空闲两档；
/// 应用使用的 `deepseek-chat` 实际由 deepseek-flash 提供服务。
enum AIUsagePricing {
    struct Rates {
        let cacheHit: Double
        let cacheMiss: Double
        let output: Double
    }

    private static let beijing = TimeZone(identifier: "Asia/Shanghai")!

    static func isPeak(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = beijing
        let weekday = calendar.component(.weekday, from: date) // 1 = 周日
        guard (2...6).contains(weekday) else { return false }
        let hour = calendar.component(.hour, from: date)
        return (9..<12).contains(hour) || (14..<18).contains(hour)
    }

    static func cost(model: String, cacheHitTokens: Int, cacheMissTokens: Int,
                     completionTokens: Int, at date: Date) -> Double {
        let rates = rates(for: model, peak: isPeak(date))
        let amount = Double(cacheHitTokens) * rates.cacheHit
            + Double(cacheMissTokens) * rates.cacheMiss
            + Double(completionTokens) * rates.output
        return amount / 1_000_000
    }

    private static func rates(for model: String, peak: Bool) -> Rates {
        let name = model.lowercased()
        if name.contains("v4-pro") || name.contains("pro") {
            return peak
                ? Rates(cacheHit: 0.30, cacheMiss: 9.0, output: 27.0)
                : Rates(cacheHit: 0.15, cacheMiss: 4.5, output: 13.5)
        }
        return peak
            ? Rates(cacheHit: 0.04, cacheMiss: 2.0, output: 8.0)
            : Rates(cacheHit: 0.02, cacheMiss: 1.0, output: 4.0)
    }
}

enum AIUsageLedger {
    static let keychainService = "com.automationcommands.deepseek"

    static var fileURL: URL {
        URL(fileURLWithPath: AppPaths.dataDirectory + "/ai_usage.jsonl")
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// 调用成功拿到 `usage` 后记录一次；失败或没有 usage 时不写。
    static func record(source: String, model: String, usage: [String: Any]) {
        func intValue(_ key: String) -> Int {
            if let n = usage[key] as? Int { return n }
            if let n = usage[key] as? NSNumber { return n.intValue }
            if let n = usage[key] as? Double { return Int(n) }
            if let s = usage[key] as? String { return Int(s) ?? 0 }
            return 0
        }
        let prompt = intValue("prompt_tokens")
        let completion = intValue("completion_tokens")
        var total = intValue("total_tokens")
        if total <= 0 { total = prompt + completion }
        guard total > 0 else { return }

        let cacheHit = intValue("prompt_cache_hit_tokens")
        let cacheMiss: Int
        if usage["prompt_cache_miss_tokens"] != nil {
            cacheMiss = intValue("prompt_cache_miss_tokens")
        } else {
            cacheMiss = max(prompt - cacheHit, 0)
        }

        let entry: [String: Any] = [
            "at": stamp.string(from: Date()),
            "source": source,
            "model": model,
            "prompt_tokens": prompt,
            "completion_tokens": completion,
            "total_tokens": total,
            "cache_hit_tokens": cacheHit,
            "cache_miss_tokens": cacheMiss
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: entry),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"

        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? line.data(using: .utf8)?.write(to: url, options: .atomic)
        }
    }

    static func today(now: Date = Date(), fileURL: URL = AIUsageLedger.fileURL) -> AIUsageSummary {
        let prefix = day.string(from: now)
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return .empty
        }
        var summary = AIUsageSummary()
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let at = obj["at"] as? String, at.hasPrefix(prefix) else { continue }
            let prompt = intValue(obj["prompt_tokens"])
            let completion = intValue(obj["completion_tokens"])
            let hit = intValue(obj["cache_hit_tokens"])
            let miss = obj["cache_miss_tokens"] != nil
                ? intValue(obj["cache_miss_tokens"])
                : max(prompt - hit, 0)
            let model = obj["model"] as? String ?? "deepseek-chat"
            let date = stamp.date(from: at) ?? now

            summary.requests += 1
            summary.promptTokens += prompt
            summary.completionTokens += completion
            let total = intValue(obj["total_tokens"])
            summary.totalTokens += total > 0 ? total : prompt + completion
            summary.costCNY += AIUsagePricing.cost(model: model,
                                                   cacheHitTokens: hit,
                                                   cacheMissTokens: miss,
                                                   completionTokens: completion,
                                                   at: date)
        }
        return summary
    }

    private static func intValue(_ raw: Any?) -> Int {
        if let n = raw as? Int { return n }
        if let n = raw as? NSNumber { return n.intValue }
        if let n = raw as? Double { return Int(n) }
        if let s = raw as? String { return Int(s) ?? 0 }
        return 0
    }
}

struct AIBalanceEntry: Identifiable {
    let currency: String
    let total: String
    let granted: String
    let toppedUp: String

    var id: String { currency }

    var totalText: String { AIUsageFormat.money(total, currency: currency) }
}

struct AIBalanceSnapshot {
    let available: Bool
    let entries: [AIBalanceEntry]
    let fetchedAt: Date

    /// 优先显示人民币余额；没有 CNY 时退回第一条。
    var primary: AIBalanceEntry? {
        entries.first { $0.currency.uppercased() == "CNY" } ?? entries.first
    }
}
