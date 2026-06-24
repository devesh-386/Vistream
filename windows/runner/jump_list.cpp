#include "jump_list.h"

#include <windows.h>
#include <objbase.h>
#include <propvarutil.h>
#include <propkey.h>
#include <shobjidl.h>
#include <shlobj.h>

#include <string>

// A stable, app-unique identifier. Must match between launches for Windows to
// associate the running window, the pinned shortcut, and the jump list.
static const wchar_t* kAppUserModelId = L"ViStream.DesktopPlayer";

void SetAppUserModelId() {
  ::SetCurrentProcessExplicitAppUserModelID(kAppUserModelId);
}

// Builds a single jump-list task: relaunch this exe with `args`, labeled
// `title`. Returns nullptr on failure; caller owns the returned link.
static IShellLinkW* CreateTask(const std::wstring& exe_path,
                               const std::wstring& args,
                               const std::wstring& title) {
  IShellLinkW* link = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&link)))) {
    return nullptr;
  }

  link->SetPath(exe_path.c_str());
  if (!args.empty()) {
    link->SetArguments(args.c_str());
  }
  // Use the executable's own icon (index 0) for each task.
  link->SetIconLocation(exe_path.c_str(), 0);

  // The visible label lives in the title property of the link.
  IPropertyStore* store = nullptr;
  if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&store)))) {
    PROPVARIANT pv;
    if (SUCCEEDED(::InitPropVariantFromString(title.c_str(), &pv))) {
      store->SetValue(PKEY_Title, pv);
      store->Commit();
      ::PropVariantClear(&pv);
    }
    store->Release();
  }

  return link;
}

void RegisterJumpList() {
  // Resolve the full path to the running executable; tasks relaunch it.
  wchar_t exe_path[MAX_PATH];
  if (::GetModuleFileNameW(nullptr, exe_path, MAX_PATH) == 0) {
    return;
  }
  const std::wstring exe(exe_path);

  ICustomDestinationList* dest_list = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_DestinationList, nullptr,
                                CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&dest_list)))) {
    return;
  }
  dest_list->SetAppID(kAppUserModelId);

  UINT max_slots = 0;
  IObjectArray* removed = nullptr;
  if (FAILED(dest_list->BeginList(&max_slots, IID_PPV_ARGS(&removed)))) {
    dest_list->Release();
    return;
  }

  IObjectCollection* tasks = nullptr;
  if (SUCCEEDED(::CoCreateInstance(CLSID_EnumerableObjectCollection, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&tasks)))) {
    // ViStream first (no args = plain launch), then the page shortcuts.
    struct Entry {
      const wchar_t* args;
      const wchar_t* title;
    };
    const Entry entries[] = {
        {L"", L"ViStream"},
        {L"--jump-list=favorites", L"Favorites"},
        {L"--jump-list=playlists", L"Playlists"},
        {L"--jump-list=watchlater", L"Watch Later"},
    };

    for (const auto& e : entries) {
      IShellLinkW* link = CreateTask(exe, e.args, e.title);
      if (link) {
        tasks->AddObject(link);
        link->Release();
      }
    }

    IObjectArray* task_array = nullptr;
    if (SUCCEEDED(tasks->QueryInterface(IID_PPV_ARGS(&task_array)))) {
      dest_list->AddUserTasks(task_array);
      task_array->Release();
    }
    tasks->Release();
  }

  dest_list->CommitList();
  if (removed) {
    removed->Release();
  }
  dest_list->Release();
}
