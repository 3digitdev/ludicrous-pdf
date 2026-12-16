import Foundation

@main struct BrowserSearchTests {
  static func main() {
    precondition(BrowserSearch.url(for: " \n\t ") == nil)
    let url = BrowserSearch.url(for: "  café & C++\n#rules? ")!
    let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
    precondition(parts.scheme == "https" && parts.host == "www.google.com" && parts.path == "/search")
    precondition(parts.queryItems == [URLQueryItem(name: "q", value: "café & C++ #rules?")])
    precondition(url.absoluteString.contains("%2B%2B") && url.absoluteString.contains("%26"))
    let long = URLComponents(url: BrowserSearch.url(for: String(repeating: "a", count: 10000))!, resolvingAgainstBaseURL: false)!
    precondition(long.queryItems!.first!.value!.count == 2048)
    print("PASS browser search escapes Unicode, URL delimiters and plus signs, normalizes whitespace, and bounds query length")
  }
}
