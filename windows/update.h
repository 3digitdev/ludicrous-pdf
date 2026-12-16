#pragma once
#include <windows.h>
#include <array>
#include <atomic>
#include <filesystem>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <thread>

namespace updates {
using Key = std::array<unsigned char, 32>;
using Sink = std::function<void(const char *, size_t)>;
using Fetch = std::function<void(const std::wstring &, const Sink &)>;
struct Offer {
  std::wstring version, notes;
  size_t size;
  Key digest;
};
struct Installer {
  std::filesystem::path path;
  HANDLE lock = INVALID_HANDLE_VALUE;
  bool launched = false;
  Installer() = default;
  Installer(const Installer &) = delete;
  ~Installer();
  bool launch();
};
Key releaseKey();
std::wstring version();
void get(const std::wstring &url, const Sink &sink, const std::atomic<bool> &cancel);
std::optional<Offer> discover(const Fetch &, const Key &, const std::wstring &current);
std::unique_ptr<Installer> download(const Fetch &, const Offer &, const std::filesystem::path &home,
                                    const std::function<void(int)> &progress);
struct State {
  std::thread worker;
  std::atomic<bool> cancel{false}, completed{false};
  bool downloading = false, success = false;
  HWND progress = nullptr;
  bool manual = false, prompting = false, installing = false;
  std::optional<Offer> offer;
  std::unique_ptr<Installer> installer;
  std::wstring deferred;
  ULONGLONG remindAt = 0;
  ~State();
};
} // namespace updates
