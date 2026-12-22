#ifndef RUNNER_APP_DROP_TARGET_H_
#define RUNNER_APP_DROP_TARGET_H_

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <ole2.h>
#include <shellapi.h>

#include <string>
#include <vector>

// OLE drop target that forwards shell file drops to the Dart side over the
// "desktop_drop" method channel, protocol-compatible with the desktop_drop
// package so its DropTarget widget (hover overlay, onDragDone) keeps working.
//
// The runner installs this target in place of the package's own native
// registration: the package gates "performOperation" on a prior in-window
// "entered" event derived from raw pixel coordinates, which silently drops
// files when the coordinate scaling is off. This implementation always
// reports the window center instead, which stays inside the logical window
// bounds after the Dart-side devicePixelRatio division.
class AppDropTarget : public IDropTarget {
 public:
  // |channel| must outlive this object.
  AppDropTarget(flutter::MethodChannel<flutter::EncodableValue>* channel,
                HWND window);

  // Replaces any drop target registered on |window| (the package's) with
  // |target|. Returns the RegisterDragDrop result.
  static HRESULT Attach(HWND window, AppDropTarget* target);

  // Unregisters this target from its window, if still registered.
  void Detach();

  // IUnknown:
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** ppv) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IDropTarget:
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data_object,
                                      DWORD key_state,
                                      POINTL point,
                                      DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragOver(DWORD key_state,
                                     POINTL point,
                                     DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragLeave() override;
  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data_object,
                                 DWORD key_state,
                                 POINTL point,
                                 DWORD* effect) override;

 private:
  ~AppDropTarget();

  // Invokes |method| with the window-center client coordinates (physical
  // pixels, matching what the package's native side sends).
  void SendCenterLocation(const char* method);

  // Invokes |method| with |arguments| (may be null).
  void Invoke(const char* method, std::unique_ptr<flutter::EncodableValue> arguments);

  flutter::MethodChannel<flutter::EncodableValue>* channel_;
  HWND window_;
  LONG ref_count_ = 0;
  bool registered_ = false;
  bool dragging_files_ = false;
};

#endif  // RUNNER_APP_DROP_TARGET_H_
