#pragma once
#include "brick_pdf.h"
#include <windows.h>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

constexpr UINT engineReady = WM_APP + 1, engineStopped = WM_APP + 2;
std::wstring wide(std::string_view text);
std::string utf8(std::wstring_view text);
std::wstring uuid();

struct Buffer {
  BrickBuffer data;
  ~Buffer() { brick_free_buffer(data); }
  std::wstring text() const {
    return data.data ? wide({reinterpret_cast<char *>(data.data), data.length}) : L"";
  }
  template <class T> std::vector<T> items() const {
    if (!data.data)
      return {};
    auto first = reinterpret_cast<T *>(data.data);
    return {first, first + data.length / sizeof(T)};
  }
};
enum class FitMode { Page, Width, Manual };
struct View {
  uint64_t serial = 0;
  int page = 0, width = 0, height = 0;
  double zoom = 1, dpiScale = 1;
  bool suspended = true, facing = false, continuous = false, paired = false;
  int rotation = 0;
  FitMode fit = FitMode::Page;
};
struct Entry {
  std::wstring title;
  int page, parent = -1;
};
struct OpenResult {
  int pages;
  unsigned long error;
  std::vector<Entry> outline;
};
struct Tile {
  int page = 0, width = 0, height = 0, stride = 0;
  int displayWidth = 0, displayHeight = 0, x = 0, y = 0;
  BrickSize points{};
  std::vector<unsigned char> pixels;
};
struct Frame : Tile {
  uint64_t serial = 0;
  int span = 0, row = 0, gap = 0;
  double scale = 1;
  std::vector<Tile> adjacent;
  std::vector<BrickAnnotationRegion> annotations;
  size_t bytes() const {
    size_t n = pixels.size();
    for (auto &t : adjacent)
      n += t.pixels.size();
    return n;
  }
};
struct Passage {
  int page = 0, start = 0, length = 0;
  std::wstring text;
  std::vector<BrickRect> rects;
  int matchOffset = 0, matchLength = 0;
};
struct Change {
  int page;
  std::wstring id;
  std::vector<BrickRect> rects;
  std::optional<std::wstring> before, after;
};
struct SnapshotState {
  int flags = 0;
  bool dirty = false, undo = false, redo = false;
  Passage selection;
  std::wstring fieldText;
};
struct Session {
  BrickDocument *doc = nullptr;
  View view;
  int anchor = -1;
  bool word = false, field = false, redraw = false;
  Passage selection;
  std::deque<Change> undo, redo;
  void select(int first, int length);
  void resetSelection();
  void change(Change action);
  bool replay(bool reverse);
  SnapshotState state();
  ~Session() {
    if (doc)
      brick_close(doc);
  }
};

// Each tab owns a channel. One shared scheduler services every channel on the
// same PDFium/V8 thread, including opens, timer callbacks and destruction.
class Engine {
public:
  using Task = std::function<void(Session &)>;
  using Reply = std::function<void()>;
  enum Key { Ordered, ViewUpdate, Move, Scan };
  void start(HWND target);
  void open(std::wstring path);
  void request(View view);
  bool enqueue(Task task, Key key = Ordered);
  void deliver(Reply reply);
  void receive();
  void stop();
  static void join();
  std::function<void(OpenResult)> onOpen;
  std::function<void(Frame)> onFrame;
  std::function<void(SnapshotState)> onState;
  std::function<void(int)> onNavigate;
  std::function<void(std::wstring)> onAlert;
  unsigned discarded() const { return dropped.load(); }
  unsigned renders() const { return rasterCount.load(); }
  bool rendering() const { return inRender.load(); }
  std::atomic<unsigned> searchToken{0};
  void publish(Session &s);

private:
  using Clock = std::chrono::steady_clock;
  struct Job {
    Key key;
    Task task;
  };
  struct Scheduler;
  static Scheduler pool;
  HWND window{};
  std::deque<Job> jobs;
  std::deque<Reply> replies;
  std::optional<Frame> ready;
  std::optional<SnapshotState> state;
  Clock::time_point due = Clock::time_point::max();
  std::unique_ptr<Session> session;
  bool stopping = false, posted = false;
  std::atomic<unsigned> dropped{0}, rasterCount{0};
  std::atomic<bool> inRender{false};
  std::atomic<uint64_t> requested{0};
  void notify();
  void step(Job job);
  Frame render(Session &s);
};
