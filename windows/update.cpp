#include "update.h"
#include "engine.h"
#include <objbase.h>
#include <winhttp.h>
#include <wincrypt.h>
#include <bcrypt.h>
#include <monocypher-ed25519.h>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <algorithm>
#include <cmath>
#include <chrono>
#include <stdexcept>

namespace updates {
using std::wstring;
namespace fs = std::filesystem;
using namespace winrt::Windows::Data::Json;
namespace {
constexpr size_t maxSetup = 128 * 1024 * 1024;
constexpr wchar_t releases[] =
    L"https://api.github.com/repos/3digitdev/ludicrous-pdf/releases?per_page=20";
constexpr wchar_t assets[] = L"https://github.com/3digitdev/ludicrous-pdf/releases/download/v";
void check(bool ok) {
  if (!ok)
    throw std::runtime_error("Windows update failed verification");
}
struct Internet {
  HINTERNET h;
  ~Internet() {
    if (h)
      WinHttpCloseHandle(h);
  }
};
struct File {
  HANDLE h;
  ~File() {
    if (h != INVALID_HANDLE_VALUE)
      CloseHandle(h);
  }
};
struct Hash {
  BCRYPT_HASH_HANDLE h = nullptr;
  Hash() { check(BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &h, nullptr, 0, nullptr, 0, 0) >= 0); }
  ~Hash() { BCryptDestroyHash(h); }
};
using Version = std::array<unsigned, 3>;
std::optional<Version> parse(const wstring &s) {
  Version v{};
  size_t pos = 0;
  for (auto &n : v) {
    size_t start = pos;
    while (pos < s.size() && s[pos] >= L'0' && s[pos] <= L'9') {
      n = n * 10 + s[pos++] - L'0';
      if (n > 65535)
        return {};
    }
    if (start == pos || (pos - start > 1 && s[start] == L'0'))
      return {};
    if (&n != &v.back() && (pos >= s.size() || s[pos++] != L'.'))
      return {};
  }
  if (pos != s.size())
    return {};
  return v;
}
template <size_t N> std::array<unsigned char, N> hex(std::string_view s) {
  std::array<unsigned char, N> bytes{};
  check(s.size() == 2 * N);
  auto digit = [](char c) {
    if (c >= '0' && c <= '9')
      return c - '0';
    check(c >= 'a' && c <= 'f');
    return c - 'a' + 10;
  };
  for (size_t i = 0; i < N; ++i)
    bytes[i] = static_cast<unsigned char>(digit(s[2 * i]) * 16 + digit(s[2 * i + 1]));
  return bytes;
}
std::string readText(const Fetch &fetch, const wstring &url, size_t limit) {
  std::string text;
  fetch(url, [&](const char *data, size_t n) {
    check(n <= limit - text.size());
    text.append(data, n);
  });
  check(!text.empty() && text.find('\0') == std::string::npos);
  return text;
}
wstring setupName(const wstring &v) {
  return L"LudicrousPDF-" + v + L"-Setup.exe";
}
wstring assetURL(const wstring &v, const wstring &name) {
  return assets + v + L"/" + name;
}

// Retain the running Setup until it has exited. On the next download, only
// retire stale installers from our own GUID directories. Never recurse.
constexpr wchar_t stagedSetup[] = L"LudicrousPDF-Setup.exe";
void expire(const fs::path &cache) {
  std::error_code ec;
  auto cutoff = fs::file_time_type::clock::now() - std::chrono::hours(24);
  for (fs::directory_iterator it(cache, ec), end; !ec && it != end; it.increment(ec)) {
    const auto &dir = it->path();
    auto name = dir.filename().wstring();
    GUID id{};
    if (name.size() != 36 || FAILED(CLSIDFromString((L"{" + name + L"}").c_str(), &id)) ||
        (GetFileAttributesW(dir.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT))
      continue;
    auto path = dir / stagedSetup;
    std::error_code error;
    if (!(GetFileAttributesW(path.c_str()) &
          (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) &&
        fs::last_write_time(path, error) < cutoff && !error && DeleteFileW(path.c_str()))
      RemoveDirectoryW(dir.c_str());
  }
}

Offer verify(const std::string &envelope, const Key &key, const wstring &v) {
  check(envelope.size() > 129 && envelope[128] == '\n');
  auto signature = hex<64>(std::string_view(envelope).substr(0, 128));
  auto payload = std::string_view(envelope).substr(129);
  check(crypto_ed25519_check(signature.data(), key.data(),
                             reinterpret_cast<const uint8_t *>(payload.data()),
                             payload.size()) == 0);
  auto obj = JsonObject::Parse(wide(payload));
  check(obj.GetNamedString(L"format") == L"dev.3digit.ludicrouspdf.windows-x64.v1" &&
        obj.GetNamedString(L"version") == v && obj.GetNamedString(L"file") == setupName(v));
  auto n = obj.GetNamedNumber(L"size");
  check(n > 0 && n <= maxSetup && n == std::floor(n));
  wstring notes(obj.GetNamedString(L"notes"));
  check(notes.size() <= 8192 && notes.find(L'\0') == wstring::npos);
  return {v, notes, size_t(n), hex<32>(utf8(obj.GetNamedString(L"sha256")))};
}
} // namespace

Key releaseKey() {
  Key k{};
  DWORD n = DWORD(k.size());
  check(CryptStringToBinaryA(LUDICROUS_PUBLIC_KEY, 0, CRYPT_STRING_BASE64, k.data(), &n, nullptr,
                             nullptr) &&
        n == k.size());
  return k;
}
wstring version() {
  return wide(LUDICROUS_VERSION);
}

void get(const wstring &initial, const Sink &sink, const std::atomic<bool> &cancel) {
  Internet session{WinHttpOpen(L"LudicrousPDF-Windows", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                               nullptr, nullptr, 0)};
  check(session.h && WinHttpSetTimeouts(session.h, 3000, 3000, 5000, 5000));
  auto deadline = GetTickCount64() + 180000;
  wstring url = initial;
  for (int hop = 0; hop <= 4; ++hop) {
    check(!cancel && url.size() < 16384 && url.starts_with(L"https://") &&
          url.find_first_of(L"\r\n\\#") == wstring::npos && url.find(L'\0') == wstring::npos);
    auto slash = url.find(L'/', 8);
    check(slash != wstring::npos);
    auto host = url.substr(8, slash - 8);
    check(host == L"api.github.com" || host == L"github.com" ||
          host == L"release-assets.githubusercontent.com" ||
          host == L"objects.githubusercontent.com");
    Internet conn{WinHttpConnect(session.h, host.c_str(), INTERNET_DEFAULT_HTTPS_PORT, 0)};
    check(conn.h);
    Internet request{WinHttpOpenRequest(conn.h, L"GET", url.c_str() + slash, nullptr, nullptr,
                                        nullptr,
                                        WINHTTP_FLAG_SECURE | WINHTTP_FLAG_ESCAPE_DISABLE)};
    DWORD disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES;
    check(request.h &&
          WinHttpSetOption(request.h, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, sizeof(disabled)));
    check(WinHttpSendRequest(request.h, nullptr, 0, nullptr, 0, 0, 0) &&
          WinHttpReceiveResponse(request.h, nullptr));
    DWORD status = 0, n = sizeof(status);
    check(WinHttpQueryHeaders(request.h, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                              nullptr, &status, &n, nullptr));
    if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
      wchar_t location[16384];
      n = sizeof(location);
      check(WinHttpQueryHeaders(request.h, WINHTTP_QUERY_LOCATION, nullptr, location, &n, nullptr));
      url.assign(location, n / sizeof(wchar_t));
      continue;
    }
    check(status == 200);
    char buffer[65536];
    for (;;) {
      check(!cancel && GetTickCount64() < deadline &&
            WinHttpReadData(request.h, buffer, sizeof(buffer), &n));
      if (!n)
        return;
      sink(buffer, n);
    }
  }
  check(false);
}
std::optional<Offer> discover(const Fetch &fetch, const Key &key, const wstring &current) {
  auto best = parse(current);
  check(best.has_value());
  wstring target, metadata;
  bool unsignedBuild = false;
  for (auto row : JsonArray::Parse(wide(readText(fetch, releases, 2000000)))) {
    auto release = row.GetObject();
    if (release.GetNamedBoolean(L"draft") || release.GetNamedBoolean(L"prerelease"))
      continue;
    wstring tag(release.GetNamedString(L"tag_name"));
    if (!tag.starts_with(L"v"))
      continue;
    wstring v = tag.substr(1);
    auto candidate = parse(v);
    if (!candidate || *candidate <= *best)
      continue;
    auto descriptor = L"LudicrousPDF-" + v + L"-Windows.update";
    bool hasSetup = false, hasDescriptor = false;
    for (auto a : release.GetNamedArray(L"assets")) {
      auto asset = a.GetObject();
      if (asset.GetNamedString(L"state") != L"uploaded")
        continue;
      auto name = asset.GetNamedString(L"name");
      hasSetup |= name == setupName(v);
      hasDescriptor |= name == descriptor;
    }
    if (!hasSetup)
      continue;
    if (!hasDescriptor) {
      unsignedBuild = true;
      continue;
    }
    best = candidate;
    target = v;
    metadata = assetURL(v, descriptor);
  }
  if (target.empty()) {
    check(!unsignedBuild);
    return {};
  }
  return verify(readText(fetch, metadata, 65536), key, target);
}

Installer::~Installer() {
  if (lock != INVALID_HANDLE_VALUE)
    CloseHandle(lock);
  if (!launched && !path.empty()) {
    DeleteFileW(path.c_str());
    RemoveDirectoryW(path.parent_path().c_str());
  }
}
std::unique_ptr<Installer> download(const Fetch &fetch, const Offer &offer, const fs::path &home,
                                    const std::function<void(int)> &progress) {
  check(!home.empty() && home.is_absolute() && parse(offer.version).has_value() && offer.size > 0 &&
        offer.size <= maxSetup);
  auto dir = home / L"Updates";
  fs::create_directories(dir);
  check(!(GetFileAttributesW(dir.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT));
  expire(dir);
  auto result = std::make_unique<Installer>();
  auto stage = dir / uuid();
  auto path = stage / stagedSetup;
  check(fs::create_directory(stage));
  {
    File out{CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL,
                         nullptr)};
    if (out.h == INVALID_HANDLE_VALUE) {
      RemoveDirectoryW(stage.c_str());
      check(false);
    }
    result->path = path;
    size_t received = 0;
    int last = -1;
    fetch(assetURL(offer.version, setupName(offer.version)), [&](const char *data, size_t n) {
      check(n <= offer.size - received);
      DWORD written;
      check(WriteFile(out.h, data, DWORD(n), &written, nullptr) && written == n);
      received += n;
      int percent = int(received * 100 / offer.size);
      if (percent != last)
        progress(last = percent);
    });
    check(received == offer.size && FlushFileBuffers(out.h));
  }
  // Hash the bytes on disk, retaining a read-only lock through CreateProcess.
  result->lock = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                             FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
  BY_HANDLE_FILE_INFORMATION info{};
  check(result->lock != INVALID_HANDLE_VALUE && GetFileInformationByHandle(result->lock, &info) &&
        !(info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) && !info.nFileSizeHigh &&
        info.nFileSizeLow == offer.size);
  Hash hash;
  unsigned char buf[65536];
  DWORD n = 0;
  for (;;) {
    check(ReadFile(result->lock, buf, sizeof(buf), &n, nullptr));
    if (!n)
      break;
    check(BCryptHashData(hash.h, buf, n, 0) >= 0);
  }
  Key digest;
  check(BCryptFinishHash(hash.h, digest.data(), DWORD(digest.size()), 0) >= 0 &&
        digest == offer.digest);
  return result;
}
bool Installer::launch() {
  if (launched || lock == INVALID_HANDLE_VALUE)
    return false;
  wstring args = L"\"" + path.wstring() + L"\" /SP- /SILENT /NORESTART /LUDICROUSUPDATEPID=" +
                 std::to_wstring(GetCurrentProcessId());
  STARTUPINFOW startup{sizeof(startup)};
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(path.c_str(), args.data(), nullptr, nullptr, FALSE, 0, nullptr,
                      path.parent_path().c_str(), &startup, &process))
    return false;
  CloseHandle(process.hProcess);
  CloseHandle(process.hThread);
  launched = true;
  return true;
}
State::~State() {
  cancel = true;
  if (worker.joinable())
    worker.join();
}
} // namespace updates
