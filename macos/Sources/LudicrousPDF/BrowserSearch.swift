import Foundation

enum BrowserSearch {
  static func url(for text: String) -> URL? {
    let query = String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(2048))
    guard !query.isEmpty else { return nil }
    var components = URLComponents(string: "https://www.google.com/search")!
    components.queryItems = [URLQueryItem(name: "q", value: query)]
    // A literal plus must remain distinct from a form-encoded space.
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return components.url
  }
}
