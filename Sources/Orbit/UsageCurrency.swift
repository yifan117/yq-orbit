import Foundation

// RBA observations are units of each currency for one Australian dollar.
// Apply one dated comparison rate to every period, including lifetime.
struct UsageExchange: Codable, Equatable {
  let date: String
  let perAUD: [String: Double]
  static let snapshot = UsageExchange(date: "2026-12-18", perAUD: [
    "AUD": 1, "USD": 0.6466, "CNY": 4.3361, "JPY": 104.13, "EUR": 0.6026,
    "KRW": 868.84, "INR": 59.66, "SGD": 0.8412, "NZD": 1.2072, "GBP": 0.5055,
    "THB": 22.09, "MYR": 2.7012, "IDR": 11916, "TWD": 21.43, "VND": 16848,
    "HKD": 5.0652, "PHP": 41.46, "CAD": 0.9325, "CHF": 0.5602, "PGK": 2.9218,
  ])
  static let codes = ["AUD", "USD"] + snapshot.perAUD.keys.filter { !["AUD", "USD"].contains($0) }.sorted()
  static let endpoint = URL(string: "https://www.rba.gov.au/rss/rss-cb-exchange-rates.xml")!

  func multiplier(_ code: String) -> Double {
    (perAUD[code] ?? 1) / (perAUD["USD"] ?? 0.6466)
  }

  func money(_ usd: Double, currency: String, precision: Int? = nil) -> String {
    let amount = usd * multiplier(currency)
    let digits = precision ?? (["JPY", "KRW", "VND", "IDR"].contains(currency) ? 0 : 2)
    let style = FloatingPointFormatStyle<Double>.Currency(code: currency, locale: Locale(identifier: "en_US"))
      .precision(.fractionLength(digits))
    return amount.formatted(style)
  }

  static func parse(_ data: Data) throws -> Self {
    guard data.count < 512_000, let xml = String(data: data, encoding: .utf8) else { throw URLError(.cannotParseResponse) }
    var values: [String: Double] = ["AUD": 1]
    var stamp: String?
    for part in xml.components(separatedBy: "<cb:exchangeRate ").dropFirst() {
      func field(_ key: String) -> String? {
        guard let start = part.range(of: "<cb:\(key)>")?.upperBound,
          let end = part[start...].range(of: "</cb:\(key)>")?.lowerBound else { return nil }
        return String(part[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      guard field("baseCurrency") == "AUD", let code = field("targetCurrency"),
        code != "AUD", snapshot.perAUD[code] != nil, let raw = field("value"),
        let price = Double(raw), (0.00001...1_000_000).contains(price),
        let date = field("period"), date.count == 10, date >= snapshot.date else { continue }
      guard stamp == nil || stamp == date else { throw URLError(.cannotParseResponse) }
      stamp = date
      values[code] = price
    }
    guard let stamp, values.count == codes.count else { throw URLError(.cannotParseResponse) }
    return Self(date: stamp, perAUD: values)
  }

  static func refresh() async throws -> Self {
    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    request.httpShouldHandleCookies = false
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host == endpoint.host
    else { throw URLError(.badServerResponse) }
    return try parse(data)
  }
}
