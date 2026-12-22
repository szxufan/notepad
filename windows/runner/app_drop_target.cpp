#include "app_drop_target.h"

#include <flutter/encodable_value.h>

#include <algorithm>

#ifndef NDEBUG
#include <cstdio>
// Debug-build diagnostic log for drag-drop wiring (%TEMP%\szxnotepad_drop.log).
static void DropDebugLog(const char* text) {
  char path[MAX_PATH];
  if (GetEnvironmentVariableA("TEMP", path, MAX_PATH) == 0) return;
  strcat_s(path, "\\szxnotepad_drop.log");
  FILE* file = nullptr;
  if (fopen_s(&file, path, "a") != 0 || file == nullptr) return;
  fprintf(file, "%s\n", text);
  fclose(file);
}
#else
static void DropDebugLog(const char* text) {}
#endif

namespace {

// Converts UTF-16 to UTF-8; invalid characters become U+FFFD (WideCharToMultiByte
// default for CP_UTF8 without WC_ERR_INVALID_CHARS, so arbitrary file names
// never abort the conversion).
std::string Utf8FromWide(const std::wstring& wide) {
  if (wide.empty()) {
    return {};
  }
  int size = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), (int)wide.size(),
                                 nullptr, 0, nullptr, nullptr);
  if (size <= 0) {
    return {};
  }
  std::string utf8(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), (int)wide.size(), utf8.data(),
                      size, nullptr, nullptr);
  return utf8;
}

bool HasHdropFiles(IDataObject* data_object) {
  if (data_object == nullptr) return false;
  FORMATETC format = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  return data_object->QueryGetData(&format) == S_OK;
}

// Reads the CF_HDROP file list from |data_object| into UTF-8 paths. Uses the
// per-file length query, so paths are not limited to MAX_PATH.
std::vector<std::string> ExtractHdropPaths(IDataObject* data_object) {
  std::vector<std::string> paths;
  FORMATETC format = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM storage = {};
  if (data_object->GetData(&format, &storage) != S_OK) {
    return paths;
  }
  auto drop = static_cast<HDROP>(GlobalLock(storage.hGlobal));
  if (drop != nullptr) {
    const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    paths.reserve(count);
    for (UINT i = 0; i < count; ++i) {
      const UINT length = DragQueryFileW(drop, i, nullptr, 0);
      std::vector<wchar_t> buffer(length + 1, L'\0');
      if (DragQueryFileW(drop, i, buffer.data(), length + 1) > 0) {
        paths.push_back(Utf8FromWide(buffer.data()));
      }
    }
    GlobalUnlock(storage.hGlobal);
  }
  ReleaseStgMedium(&storage);
  return paths;
}

}  // namespace

AppDropTarget::AppDropTarget(
    flutter::MethodChannel<flutter::EncodableValue>* channel, HWND window)
    : channel_(channel), window_(window) {}

// static
HRESULT AppDropTarget::Attach(HWND window, AppDropTarget* target) {
  // The desktop_drop package registers its own target on the Flutter view
  // during plugin registration. Revoke it so ours takes over; a failure here
  // (nothing registered yet) is fine.
  RevokeDragDrop(window);
  HRESULT result = RegisterDragDrop(window, target);
  target->registered_ = SUCCEEDED(result);
  char message[128];
  snprintf(message, sizeof(message), "AppDropTarget::Attach hr=0x%08lX",
           (unsigned long)result);
  DropDebugLog(message);
  return result;
}

void AppDropTarget::Detach() {
  if (registered_) {
    RevokeDragDrop(window_);
    registered_ = false;
  }
}

HRESULT STDMETHODCALLTYPE AppDropTarget::QueryInterface(REFIID riid,
                                                        void** ppv) {
  if (ppv == nullptr) {
    return E_POINTER;
  }
  if (riid == IID_IUnknown || riid == IID_IDropTarget) {
    *ppv = static_cast<IDropTarget*>(this);
    AddRef();
    return S_OK;
  }
  *ppv = nullptr;
  return E_NOINTERFACE;
}

ULONG STDMETHODCALLTYPE AppDropTarget::AddRef() {
  return InterlockedIncrement(&ref_count_);
}

ULONG STDMETHODCALLTYPE AppDropTarget::Release() {
  LONG count = InterlockedDecrement(&ref_count_);
  if (count == 0) {
    delete this;
  }
  return count;
}

AppDropTarget::~AppDropTarget() = default;

void AppDropTarget::SendCenterLocation(const char* method) {
  RECT rect;
  GetClientRect(window_, &rect);
  const double x = (rect.right - rect.left) / 2.0;
  const double y = (rect.bottom - rect.top) / 2.0;
  Invoke(method, std::make_unique<flutter::EncodableValue>(flutter::EncodableList{
                     flutter::EncodableValue(x), flutter::EncodableValue(y)}));
}

void AppDropTarget::Invoke(
    const char* method, std::unique_ptr<flutter::EncodableValue> arguments) {
  channel_->InvokeMethod(method, std::move(arguments));
}

HRESULT STDMETHODCALLTYPE AppDropTarget::DragEnter(IDataObject* data_object,
                                                   DWORD key_state,
                                                   POINTL point,
                                                   DWORD* effect) {
  dragging_files_ = HasHdropFiles(data_object);
  if (!dragging_files_) {
    *effect = DROPEFFECT_NONE;
    return S_OK;
  }
  *effect = DROPEFFECT_COPY;
  DropDebugLog("DragEnter");
  SendCenterLocation("entered");
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AppDropTarget::DragOver(DWORD key_state,
                                                  POINTL point,
                                                  DWORD* effect) {
  if (!dragging_files_) {
    *effect = DROPEFFECT_NONE;
    return S_OK;
  }
  *effect = DROPEFFECT_COPY;
  SendCenterLocation("updated");
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AppDropTarget::DragLeave() {
  dragging_files_ = false;
  Invoke("exited", nullptr);
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AppDropTarget::Drop(IDataObject* data_object,
                                              DWORD key_state, POINTL point,
                                              DWORD* effect) {
  dragging_files_ = false;
  flutter::EncodableList list;
  if (HasHdropFiles(data_object)) {
    *effect = DROPEFFECT_COPY;
    for (const auto& path : ExtractHdropPaths(data_object)) {
      list.push_back(flutter::EncodableValue(path));
    }
  } else {
    *effect = DROPEFFECT_NONE;
  }
  char message[160];
  snprintf(message, sizeof(message), "Drop files=%zu", list.size());
  DropDebugLog(message);
  Invoke("performOperation",
         std::make_unique<flutter::EncodableValue>(list));
  return S_OK;
}
