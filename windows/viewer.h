#pragma once
#include "engine.h"
#include "update.h"
#include <d2d1.h>
#include <wrl/client.h>
#include <commctrl.h>
#include <filesystem>
#include <map>
#include <algorithm>

namespace fs = std::filesystem;
using Microsoft::WRL::ComPtr;
using std::wstring;
constexpr wchar_t product[] = L"Ludicrous PDF";
constexpr UINT submitView = WM_APP + 3, paneClosed = WM_APP + 4, updateResult = WM_APP + 5,
               updateProgress = WM_APP + 6;
enum Control {
  Open = 101,
  Back,
  Forward,
  Previous,
  Label,
  Page,
  Total,
  Next,
  Smaller,
  Fit,
  Larger,
  Status,
  Pane,
  ToggleSide,
  Caption,
  Pair,
  Find,
  AddBookmark,
  Save,
  Contents,
  Marks,
  Tree,
  Query,
  MatchCase,
  Results,
  FindPrev,
  FindNext,
  FinishSearch,
  Flow,
  Facing,
  ZoomValue,
  FitValue,
  ClosePane,
  OpenCenter,
  LinkButton,
  ScopeThis,
  ScopeOther,
  ScopeBoth,
  ConnectHere,
  SelectionLink,
  MoreActions,
  SelectionCopy,
  SelectionFind,
  JumpLink,
  RemoveLink,
  Horizontal,
  Vertical,
  FindStatus,
  NewTab = 200,
  ClosePDF,
  Quit,
  ClearRecent,
  Undo,
  Redo,
  Cut,
  Copy,
  Paste,
  DeleteText,
  SelectAll,
  Deselect,
  CopyPage,
  SearchSelection,
  Browser,
  GoPage,
  Actual,
  Width,
  Single,
  Continuous,
  RotLeft,
  RotRight,
  ResetRot,
  RenameMark,
  DeleteMark,
  Highlight,
  Note,
  EditNote,
  DeleteNote,
  Minimize,
  Maximize,
  TabBar,
  NextTab,
  PrevTab,
  Settings,
  About,
  Updates,
  FullScreen,
  FitList,
  FlowList,
  FirstPage,
  LastPage,
  OpenPair,
  Split,
  Separate,
  SwitchPane,
  LinkStart,
  LinkPage,
  LinkFinish,
  LinkBack,
  LinkList,
  SavePair,
  ExportPair,
  Unpair,
  OtherFind,
  BothFind,
  Collapse,
  DeleteLink,
  FollowLink,
  CancelLink,
  HelpKeys,
  RecentBase = 400,
  BookmarkBase = 500,
  LinkBase = 2000,
  SavedBase = 13000
};
struct Prefs {
  int appearance = 0, size = 13;
  wstring family = L"System";
  FitMode fit = FitMode::Width;
  bool sidebar = true, links = true, updates = true, reopen = true;
  bool rainbowIcon = false;
  int iconResource() const { return rainbowIcon ? 2 : 1; }
};
struct SavedTab {
  wstring path;
  View view;
  bool sidebar = false, selected = false;
  int side = -1;
  std::optional<std::pair<double, double>> offset;
};
struct ReadingSession {
  std::vector<SavedTab> tabs;
  wstring workspaceId;
  bool collapsed = false;
};
struct Viewer;
struct Anchor {
  wstring id;
  Passage passage;
  wstring prefix, suffix;
};
struct Mark {
  wstring id;
  Anchor source;
  std::optional<Anchor> target;
  wstring note;
  double created = 0;
  bool pdf = false;
};
struct Workspace {
  wstring id, title, original;
  wstring ids[2], paths[2], fingerprints[2];
  View views[2];
  double x[2]{}, y[2]{};
  bool detached = false;
  std::vector<Mark> marks;
};
struct Desk {
  HINSTANCE instance{};
  HWND main{}, other{}, tabs{}, inspector{};
  void refreshInspector();
  HFONT font{}, icons{};
  HBRUSH background{}, panel{};
  COLORREF fg{}, bg{}, side{}, canvas{};
  bool dark = false, tests = false, showTabs = false, split = false, collapsed = false,
       exiting = false, fullscreen = false;
  int exportsDone = 0;
  std::map<wstring, std::pair<wstring, wstring>> pairCatalog;
  WINDOWPLACEMENT saved{sizeof(saved)};
  std::vector<Viewer *> docs;
  Viewer *initial = nullptr;
  Viewer *active = nullptr, *pair[2]{};
  Prefs prefs;
  ReadingSession previousSession, exitSession;
  void captureSession();
  void restoreSession();
  std::vector<wstring> recent, savedPairs;
  std::map<wstring, std::vector<Entry>> bookmarks;
  fs::path home;
  Workspace workspace;
  std::optional<Anchor> linking;
  struct Location {
    int side;
    View view;
    double x, y;
  };
  std::deque<Location> trail;
  void updatePair();
  updates::State update;
  bool exporting = false, restoring = false;
  int run(Viewer *, HINSTANCE, int, const wchar_t *);
  void colors();
  void applyIcon(HWND window) const;
  void appearance();
  void settings();
  void checkUpdates(bool manual);
  void updateFinished();
  void startUpdateWorker(bool downloading);
  void cancelExit();
  void updateTimer();
  void read();
  bool store();
  void menu(HWND);
  void styleMenu(HWND, HMENU, bool bar = false);
  bool drawMenu(HWND, const DRAWITEMSTRUCT &);
  int hotTab = -1, hotClose = -1;
  Viewer *pressedTab = nullptr;
  void setupTabs();
  void sizeTabs(int);
  void menuState(HMENU);
  void arrange();
  void refresh();
  void activate(Viewer *, bool focus = true);
  void command(int);
  void open(wstring, bool forceNew = false);
  Viewer *add(Viewer *existing = nullptr);
  bool canCloseTab() const;
  void close(Viewer *);
  void finishClose(Viewer *, bool);
  void closed(Viewer *);
  void closeAll();
  void tandem(int);
  void position();
  void saveWorkspace(fs::path path = {}, bool portable = false);
  wstring chooseSavedPair(const fs::path &file);
  void importWorkspace(fs::path);
  void follow(const Anchor &);
  int index(Viewer *v) const { return pair[0] == v ? 0 : pair[1] == v ? 1 : -1; }
  Viewer *partner(Viewer *v) const {
    int i = index(v);
    return i < 0 ? nullptr : pair[1 - i];
  }
  static LRESULT CALLBACK proc(HWND, UINT, WPARAM, LPARAM);
  ~Desk();
};
struct Viewer {
  bool testing = false;
  Desk *desk{};
  int run(HINSTANCE, int, const wchar_t *);
  static Viewer &from(HWND);
  void create(Desk *);
  void openFile(wstring);
  bool key(HWND, UINT, bool, bool, bool);
  HWND control(int id) const { return GetDlgItem(window, id); }
  HWND frame() const { return GetParent(window); }
  int dip(int n) const { return MulDiv(n, dpi, 96); }
  uint64_t painted = 0;
  std::chrono::steady_clock::time_point paintedAt;
  View view;
  std::optional<SavedTab> reopening;
  Engine engine;
  SnapshotState state;
  int pages = 0;
  bool checkingClose = false, loading = false, scheduled = false, closing = false,
       dirtyPending = false, saving = false, visible = false;
  unsigned coalesced = 0, paints = 0;
  std::optional<Frame> image;
  HWND window{}, pane{}, edit{}, tips{}, tree{}, search{}, list{};
  UINT dpi = 96;
  bool dragging = false, selecting = false, sidebar = true, bookMode = false, finding = false,
       anchorZoom = false, resetScroll = true;
  bool waitingFocus = false;
  int offsetX = 0, offsetY = 0, hitIndex = -1, annotation = -1, markIndex = -1, sideWidth = 0;
  POINT linkOrigin{}, linkPosition{-1, -1};
  bool movingLink = false;
  int hotMark = -1;
  double pinchDistance = 0;
  POINT last{}, anchorPoint{};
  double anchorX = 0, anchorY = 0;
  std::optional<std::pair<double, double>> restore, resumeOffset;
  std::optional<std::pair<double, double>> readingOffset() const;
  std::deque<int> back, forward;
  wstring opening, path;
  std::vector<Entry> outline;
  std::vector<std::vector<int>> branches;
  // Search hits stay with their document. The open drawer indexes the
  // source pane first and then the other pane, even as batches arrive.
  std::vector<Passage> hits;
  int scope = 0, pendingScans = 0;
  bool limited = false, pausedSearch = false;
  Viewer *findPanel();
  int resultCount();
  const Passage *resultAt(int, Viewer *&);
  void resetSearch();
  void updateSearch();
  void drawResult(DRAWITEMSTRUCT &);
  void acceptHits(Viewer *, std::vector<Passage>, bool);
  std::optional<Passage> destination;
  ComPtr<ID2D1Factory> factory;
  ComPtr<ID2D1HwndRenderTarget> target;
  ComPtr<ID2D1Bitmap> bitmap;
  std::vector<ComPtr<ID2D1Bitmap>> previews;
  RECT surface{};
  void createControls();
  void theme();
  void layout();
  void updateButtons();
  void pageText();
  void status(const wchar_t *);
  void choose();
  void opened(OpenResult);
  void receive(Frame);
  void request();
  void activate(bool);
  void navigate(int, bool record = true);
  void command(int);
  void paint();
  void discardTarget();
  void wheel(int, bool, POINT, bool);
  void scroll(int, int);
  void scrollBar(int id, int code);
  void updateLinkButton();
  void placeLinkButton();
  void pageLinks();
  void showActions();
  bool expandedActions = false;
  POINT actionPoint{};
  bool hasPageLinks() const;
  void clearPassage();
  void zoom(int, POINT * = nullptr);
  void drawOverlays(const Tile &, float, float);
  void fillTree();
  void expandBranch(HTREEITEM, int);
  void bookmark(int);
  void find(bool, wstring text = {}, int target = -1);
  void scan();
  void match(int);
  void reveal(const Passage &);
  void pointer(int, POINT, int);
  void action(int, wstring text = {});
  void save(bool closeAfter = false);
  void saveTo(wstring, bool closeAfter = false);
  void context(POINT);
  void editNote(bool);
  void external(wstring, bool browser = false);
  void input(int, int, int);
  void highlight(wstring);
  void refreshState(SnapshotState);
  bool editControl(HWND h) const { return h == edit || h == search; }
  static LRESULT CALLBACK windowProc(HWND, UINT, WPARAM, LPARAM);
  static LRESULT CALLBACK paneProc(HWND, UINT, WPARAM, LPARAM);
};
wstring dialogFile(HWND, bool save = false, const wchar_t *ext = L"pdf", wstring name = {});
std::optional<wstring> prompt(HWND, wstring, wstring, int max = 16000);
wstring labelText(HWND);
wstring menuText(wstring);
void item(HMENU, int, const wchar_t *, bool enable = true, bool check = false);
wstring localName(const wstring &);
double appleTime();
