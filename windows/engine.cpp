#include "engine.h"
#include <algorithm>
#include <cmath>
#include <utility>
#include <objbase.h>

std::string utf8(std::wstring_view t) {
  int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, t.data(), int(t.size()), nullptr, 0,
                              nullptr, nullptr);
  std::string out(n, 0);
  if (n)
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, t.data(), int(t.size()), out.data(), n,
                        nullptr, nullptr);
  return out;
}
std::wstring wide(std::string_view t) {
  int n = MultiByteToWideChar(CP_UTF8, 0, t.data(), int(t.size()), nullptr, 0);
  std::wstring out(n, 0);
  if (n)
    MultiByteToWideChar(CP_UTF8, 0, t.data(), int(t.size()), out.data(), n);
  return out;
}
std::wstring uuid() {
  GUID id{};
  CoCreateGuid(&id);
  wchar_t text[40]{};
  StringFromGUID2(id, text, 40);
  return std::wstring(text + 1, 36);
}

struct Engine::Scheduler {
  std::mutex mutex;
  std::condition_variable wake;
  std::deque<Engine *> channels;
  std::thread worker;
  bool quit = false;
  void run() {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    std::unique_lock lock(mutex);
    while (!quit) {
      auto earliest = Clock::time_point::max();
      Engine *next = nullptr;
      for (auto *e : channels) {
        earliest = std::min(earliest, e->due);
        if (e->stopping || !e->jobs.empty() || e->due <= Clock::now() ||
            (e->session && e->session->redraw)) {
          next = e;
          break;
        }
      }
      if (!next) {
        if (earliest == Clock::time_point::max())
          wake.wait(lock);
        else
          wake.wait_until(lock, earliest);
        continue;
      }
      std::erase(channels, next);
      if (next->stopping) {
        HWND hwnd = next->window;
        lock.unlock();
        next->session.reset();
        PostMessageW(hwnd, engineStopped, 0, 0);
        lock.lock();
        continue;
      }
      channels.push_back(next);
      Job job{};
      if (!next->jobs.empty()) {
        job = std::move(next->jobs.front());
        next->jobs.pop_front();
      }
      lock.unlock();
      next->step(std::move(job));
      lock.lock();
    }
    CoUninitialize();
  }
};
Engine::Scheduler Engine::pool;
void Engine::start(HWND target) {
  std::lock_guard lock(pool.mutex);
  window = target;
  // The first channel may already be opening a file while its HWND is built.
  if (std::find(pool.channels.begin(), pool.channels.end(), this) != pool.channels.end()) {
    if (state || ready || !replies.empty())
      notify();
    return;
  }
  pool.channels.push_back(this);
  if (!pool.worker.joinable()) {
    pool.quit = false;
    pool.worker = std::thread([] { pool.run(); });
  }
}
void Engine::join() {
  {
    std::lock_guard lock(pool.mutex);
    pool.quit = true;
    pool.wake.notify_all();
  }
  if (pool.worker.joinable())
    pool.worker.join();
}
void Engine::stop() {
  std::lock_guard lock(pool.mutex);
  stopping = true;
  ++searchToken;
  ++requested;
  pool.wake.notify_one();
}
bool Engine::enqueue(Task run, Key key) {
  std::lock_guard lock(pool.mutex);
  if (stopping)
    return false;
  if (key != Ordered && !jobs.empty() && jobs.back().key == key) {
    jobs.back().task = std::move(run);
    ++dropped;
  } else {
    if (jobs.size() >= 512 && key != ViewUpdate)
      return false;
    jobs.push_back({key, std::move(run)});
  }
  pool.wake.notify_one();
  return true;
}
void Engine::notify() {
  if (window && !posted)
    posted = PostMessageW(window, engineReady, 0, 0) != FALSE;
}
void Engine::deliver(Reply reply) {
  std::lock_guard lock(pool.mutex);
  if (stopping)
    return;
  replies.push_back(std::move(reply));
  notify();
}
void Engine::publish(Session &s) {
  auto copy = s.state();
  std::lock_guard lock(pool.mutex);
  state = std::move(copy);
  notify();
}
void Engine::receive() {
  std::deque<Reply> batch;
  std::optional<Frame> frame;
  std::optional<SnapshotState> latest;
  {
    std::lock_guard lock(pool.mutex);
    posted = false;
    batch.swap(replies);
    frame.swap(ready);
    latest.swap(state);
  }
  if (latest)
    onState(std::move(*latest));
  for (auto &reply : batch)
    reply();
  if (frame)
    onFrame(std::move(*frame));
}
void Engine::open(std::wstring path) {
  ++searchToken;
  enqueue([this, path = std::move(path)](Session &s) {
    BrickHost host{};
    host.context = this;
    host.navigate = [](void *p, int page) {
      auto e = static_cast<Engine *>(p);
      e->deliver([e, page] { e->onNavigate(page); });
    };
    host.alert = [](void *p, const char *msg, const char *, int) {
      auto e = static_cast<Engine *>(p);
      e->deliver([e, text = wide(msg)] { e->onAlert(text); });
      return 1;
    };
    auto candidate = brick_open(utf8(path).c_str(), nullptr, host);
    int pages = candidate ? brick_page_count(candidate) : 0;
    OpenResult result{pages, candidate ? 0 : brick_last_error()};
    if (pages > 0) {
      if (s.doc)
        brick_close(s.doc);
      s.doc = candidate;
      s.view = {};
      s.redraw = false;
      s.resetSelection();
      s.undo.clear();
      s.redo.clear();
      int count = std::min(brick_outline_count(candidate), 20000);
      for (int i = 0; i < count; ++i) {
        auto item = brick_outline(candidate, i);
        result.outline.push_back({item.title ? wide(item.title) : L"", item.page, item.parent});
      }
      publish(s);
    } else if (candidate)
      brick_close(candidate);
    deliver([this, result = std::move(result)]() mutable { onOpen(std::move(result)); });
  });
}
void Engine::request(View v) {
  requested = v.serial;
  enqueue(
      [this, v](Session &s) {
        if (!s.doc)
          return;
        if (s.view.page != v.page)
          s.resetSelection();
        s.view = v;
        if (v.suspended) {
          brick_suspend(s.doc);
          s.redraw = false;
          publish(s);
          return;
        }
        brick_set_rotation(s.doc, v.rotation);
        s.redraw = true;
      },
      ViewUpdate);
}
void Engine::step(Job job) {
  if (!session)
    session = std::make_unique<Session>();
  auto &s = *session;
  if (job.task)
    job.task(s);
  if (!s.doc || s.view.suspended) {
    s.redraw = false;
    due = Clock::time_point::max();
    return;
  }
  if (Clock::now() >= due && brick_tick(s.doc))
    s.redraw = true;
  bool draw = s.redraw;
  if (draw) {
    std::lock_guard lock(pool.mutex);
    draw = !stopping && (jobs.empty() || jobs.front().key == Scan);
  }
  if (draw) {
    s.redraw = false;
    ++rasterCount;
    inRender = true;
    Frame frame;
    frame.serial = s.view.serial;
    try {
      frame = render(s);
    } catch (const std::bad_alloc &) {
    }
    inRender = false;
    publish(s);
    std::lock_guard lock(pool.mutex);
    if (!stopping && requested == s.view.serial) {
      if (ready)
        ++dropped;
      ready = std::move(frame);
      notify();
    } else
      ++dropped;
  }
  int delay = brick_timer_delay(s.doc);
  due = delay < 0 ? Clock::time_point::max() : Clock::now() + std::chrono::milliseconds(delay);
}

// Only the active row and nearby previews are resident. Previews never run
// page actions. The raster budget includes every tile in a delivered frame.
Frame Engine::render(Session &s) {
  auto &v = s.view;
  Frame f;
  f.serial = v.serial;
  if (!brick_select_page(s.doc, v.page))
    return f;
  int pages = brick_page_count(s.doc), cols = v.facing ? 2 : 1, first = v.page / cols * cols;
  int gap = f.gap = int(16 * v.dpiScale);
  std::vector<Tile> tiles;
  auto row = [&](int start) {
    std::vector<Tile> line;
    for (int i = start; i < std::min(pages, start + cols); ++i) {
      Tile t;
      t.page = i;
      t.points = brick_page_size(s.doc, i);
      auto [w, h] = t.points;
      if (w > 0 && h > 0 && w < 1e7 && h < 1e7)
        line.push_back(std::move(t));
    }
    return line;
  };
  auto main = row(first);
  if (main.empty())
    return f;
  double width = 0, height = 0;
  for (auto &t : main) {
    width += t.points.width;
    height = std::max(height, t.points.height);
  }
  double fit = std::max(1, v.width - (main.size() == 2 ? gap : 0)) / width;
  if (v.fit == FitMode::Page)
    fit = std::min(fit, v.height / height);
  if (v.fit == FitMode::Manual)
    fit = v.dpiScale;
  f.scale = fit * v.zoom;
  auto place = [&](std::vector<Tile> line, int y, bool previous) {
    int x = 0, h = 0;
    for (auto &t : line) {
      t.displayWidth = std::clamp(int(std::min(1000000., t.points.width * f.scale)), 1, 1000000);
      t.displayHeight = std::clamp(int(std::min(1000000., t.points.height * f.scale)), 1, 1000000);
      t.x = x;
      x += t.displayWidth + gap;
      h = std::max(h, t.displayHeight);
    }
    x = std::max(0, x - gap);
    if (!y)
      f.span = x;
    for (auto &t : line) {
      t.x += (f.span - x) / 2;
      t.y = previous ? y - h : y;
      tiles.push_back(std::move(t));
    }
    return h;
  };
  f.row = place(std::move(main), 0, false);
  if (v.continuous) {
    int above = 0, below = f.row;
    for (int i = 1; i <= 5 && tiles.size() + cols <= 12; ++i) {
      if (first - i * cols >= 0 && above < v.height)
        above += gap + place(row(first - i * cols), -above - gap, true);
      if (first + i * cols < pages && below < v.height + f.row && tiles.size() + cols <= 12)
        below += gap + place(row(first + i * cols), below + gap, false);
    }
  }
  double area = 0;
  for (auto &t : tiles)
    area += double(t.displayWidth) * t.displayHeight;
  double density = std::min(1., std::sqrt((v.paired ? 4000000. : 8000000.) / std::max(1., area)));
  for (auto &t : tiles) {
    if (requested != v.serial)
      break;
    double factor = std::min(density, 8192. / std::max(t.displayWidth, t.displayHeight));
    t.width = std::max(1, int(t.displayWidth * factor));
    t.height = std::max(1, int(t.displayHeight * factor));
    Buffer raster{t.page == v.page ? brick_render(s.doc, t.width, t.height)
                                   : brick_render_preview(s.doc, t.page, t.width, t.height)};
    auto &b = raster.data;
    if (!b.data || b.stride < t.width * 4 || b.length < size_t(b.stride) * t.height)
      continue;
    t.stride = b.stride;
    t.pixels.assign(b.data, b.data + size_t(t.stride) * t.height);
    if (t.page == v.page)
      static_cast<Tile &>(f) = std::move(t);
    else
      f.adjacent.push_back(std::move(t));
  }
  f.annotations = Buffer{brick_annotation_regions(s.doc)}.items<BrickAnnotationRegion>();
  return f;
}
