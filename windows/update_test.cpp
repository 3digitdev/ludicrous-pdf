// Offline signature tests and a disposable viewer used by update_test.py only.
#include "viewer.h"
#include <winrt/base.h>
#include <monocypher-ed25519.h>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <bcrypt.h>

namespace {
using namespace updates;
void require(bool b) {
  if (!b)
    throw std::runtime_error("update test assertion");
}
std::string read(const fs::path &file) {
  std::ifstream in(file, std::ios::binary);
  require(in.good());
  return std::string(std::istreambuf_iterator<char>(in), {});
}
template <class F> void reject(F f) {
  try {
    f();
  } catch (...) {
    return;
  }
  throw std::runtime_error("invalid update was accepted");
}
std::string release(std::string v) {
  auto name = "LudicrousPDF-" + v;
  return "{\"draft\":false,\"prerelease\":false,\"tag_name\":\"v" + v +
         "\",\"assets\":["
         "{\"state\":\"uploaded\",\"name\":\"" +
         name +
         "-Setup.exe\"},"
         "{\"state\":\"uploaded\",\"name\":\"" +
         name + "-Windows.update\"}]}";
}
std::unique_ptr<Installer> fixture(const fs::path &root) {
  auto feed = read(root / L"signed-feed.bin");
  auto bytes = reinterpret_cast<const uint8_t *>(feed.data());
  require(feed.size() > 64 &&
          crypto_ed25519_check(bytes, releaseKey().data(), bytes + 64, feed.size() - 64) == 0);
  std::cout << "PASS existing Sparkle signature with the embedded Windows key\n";
  Key seed{}, key{};
  require(BCryptGenRandom(nullptr, seed.data(), 32, BCRYPT_USE_SYSTEM_PREFERRED_RNG) >= 0);
  uint8_t secret[64]{}, signature[64]{};
  crypto_ed25519_key_pair(secret, key.data(), seed.data());
  std::string data = read(root / L"payload.bin");
  auto sign = [&](const std::string &payload) {
    crypto_ed25519_sign(signature, secret, reinterpret_cast<const uint8_t *>(payload.data()),
                        payload.size());
    std::string sig;
    for (auto b : signature) {
      sig += "0123456789abcdef"[b >> 4];
      sig += "0123456789abcdef"[b & 15];
    }
    return sig + "\n" + payload;
  };
  auto envelope = sign(data);
  auto catalog = "[" + release("0.9.1") + "," + release("0.10.0") + "," + release("0.1.0") + "]";
  auto installer = read(root / L"fixture.exe");
  const wstring prefix =
      L"https://github.com/3digitdev/ludicrous-pdf/releases/download/v0.10.0/LudicrousPDF-0.10.0";
  Fetch fetch = [&](const wstring &url, const Sink &sink) {
    if (url.starts_with(L"https://api.github.com/repos/3digitdev/ludicrous-pdf/releases?"))
      sink(catalog.data(), catalog.size());
    else if (url == prefix + L"-Windows.update")
      sink(envelope.data(), envelope.size());
    else if (url == prefix + L"-Setup.exe") {
      size_t half = installer.size() / 2;
      sink(installer.data(), half);
      sink(installer.data() + half, installer.size() - half);
    } else
      throw std::runtime_error("unexpected URL");
  };
  auto offer = discover(fetch, key, L"0.9.0");
  require(offer && offer->version == L"0.10.0" && offer->notes == L"Test \u96ea\nSecond line");
  require(!discover(fetch, key, L"0.10.0"));
  require(!discover(fetch, key, L"2.0.0"));
  reject([&] { discover(fetch, releaseKey(), L"0.9.0"); });
  auto saved = catalog;
  catalog = "[" + release("0.10.0") + "]";
  catalog.replace(catalog.find("false"), 5, "true");
  require(!discover(fetch, key, L"0.9.0"));
  catalog = "[" + release("0.10.0") + "]";
  catalog.replace(catalog.find("prerelease\":false") + 12, 5, "true");
  require(!discover(fetch, key, L"0.9.0"));
  catalog = "[" + release("0.10.0") + "]";
  catalog.replace(catalog.find("Windows.update"), 14, "different.file");
  reject([&] { discover(fetch, key, L"0.9.0"); });
  catalog = saved;
  envelope.back() ^= 1;
  reject([&] { discover(fetch, key, L"0.9.0"); });
  auto wrong = data;
  wrong.replace(wrong.find("0.10.0"), 6, "0.11.0");
  envelope = sign(wrong);
  reject([&] { discover(fetch, key, L"0.9.0"); });
  envelope = sign(data);
  catalog = "[" + release("0.10.0-beta") + "]";
  require(!discover(fetch, key, L"0.9.0"));
  catalog = saved;
  auto stage = [&] { return download(fetch, *offer, root, [](int) {}); };
  installer.back() ^= 1;
  reject(stage);
  installer.back() ^= 1;
  installer.push_back('x');
  reject(stage);
  installer.pop_back();
  auto last = installer.back();
  installer.pop_back();
  reject(stage);
  installer.push_back(last);
  reject(
      [&] { download(fetch, *offer, root, [](int) { throw std::runtime_error("cancelled"); }); });
  require(fs::is_empty(root / L"Updates"));
  int progress = 0;
  auto result = download(fetch, *offer, root, [&](int value) {
    require(value >= progress && value <= 100);
    progress = value;
  });
  require(progress == 100 && read(result->path) == installer);
  auto modify = CreateFileW(result->path.c_str(), GENERIC_WRITE, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, 0, nullptr);
  require(modify == INVALID_HANDLE_VALUE);
  std::cout << "PASS verified publisher, platform, semantic versions, signed notes, cancellation, "
               "tampering and file lock\n";
  return result;
}

Viewer viewer;
Desk desk;
fs::path testRoot;
std::unique_ptr<Installer> pending;
bool restarted = false, done = false, deferred = false;
void CALLBACK tick(HWND, UINT, UINT_PTR id, DWORD) {
  if (!viewer.pages || !viewer.image || viewer.painted != viewer.view.serial)
    return;
  if (!restarted && viewer.view.page == 0) {
    viewer.navigate(1);
    return;
  }
  if (viewer.view.page != 1 || viewer.pages != 2)
    std::abort();
  if (!restarted && !deferred) {
    if (desk.update.prompting) {
      auto dialog = GetActiveWindow();
      if (dialog && GetWindow(dialog, GW_OWNER) == desk.main) {
        deferred = true;
        PostMessageW(dialog, TDM_CLICK_BUTTON, IDCANCEL, 0);
      }
      return;
    }
    desk.update.offer = updates::Offer{L"0.10.0", L"Test release notes", 1000, {}};
    desk.update.manual = true;
    desk.update.worker = std::thread([] {});
    desk.update.completed = desk.update.success = true;
    desk.updateFinished();
    if (!deferred || desk.update.deferred != L"0.10.0" || desk.update.remindAt <= GetTickCount64())
      std::abort();
    std::cout << "PASS Remind Me Later leaves the reader open and defers the update\n";
    return;
  }
  if (desk.update.prompting)
    return;
  KillTimer(nullptr, id);
  done = true;
  if (restarted) {
    std::ofstream(testRoot / L"restored.txt") << "page 2";
    desk.closeAll();
  } else {
    desk.update.installer = std::move(pending);
    desk.update.worker = std::thread([] {});
    desk.update.downloading = desk.update.success = desk.update.completed = true;
    desk.updateFinished();
  }
}
} // namespace

int wmain(int argc, wchar_t **argv) {
  try {
    if (argc == 2 && wstring(argv[1]) == L"--live") {
      winrt::init_apartment();
      std::atomic<bool> cancel{false};
      updates::Fetch network = [&](const wstring &url, const updates::Sink &sink) {
        updates::get(url, sink, cancel);
      };
      auto offer = updates::discover(network, updates::releaseKey(), updates::version());
      std::string sums;
      network(L"https://github.com/3digitdev/ludicrous-pdf/releases/download/v0.2.2/"
              L"LudicrousPDF-0.2.2-Windows-SHA256SUMS.txt",
              [&](const char *data, size_t n) {
                require(n + sums.size() <= 4096);
                sums.append(data, n);
              });
      require(sums.find("LudicrousPDF-0.2.2-Setup.exe") != std::string::npos);
      std::wcout << L"PASS live GitHub check and asset redirect. Current " << updates::version()
                 << L", signed update " << (offer ? offer->version : L"none") << L"\n";
      return 0;
    }
    restarted = argc == 1;
    if (!restarted && argc != 3)
      return 2;
    testRoot = restarted ? fs::absolute(argv[0]).parent_path().parent_path() : fs::path(argv[2]);
    require(fs::exists(testRoot / L"update-test-only"));
    if (!restarted) {
      winrt::init_apartment(winrt::apartment_type::single_threaded);
      pending = fixture(testRoot);
      if (wstring(argv[1]) == L"--offline") {
        pending.reset();
        require(fs::is_empty(testRoot / L"Updates"));
        return 0;
      }
      require(wstring(argv[1]) == L"--install");
    }
    desk.home = testRoot / L"profile";
    require(fs::exists(desk.home / L"preferences.txt"));
    auto sample = (testRoot / L"sample.pdf").wstring();
    require(SetTimer(nullptr, 0, 25, tick) != 0);
    int code = desk.run(&viewer, GetModuleHandleW(nullptr), SW_SHOWNORMAL,
                        restarted ? nullptr : sample.c_str());
    require(done && !code);
    return 0;
  } catch (...) {
    std::cerr << "Windows update test failed\n";
    return 1;
  }
}
