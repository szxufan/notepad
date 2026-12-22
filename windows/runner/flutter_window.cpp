#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetUpAppChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  // After the plugins registered, swap the desktop_drop plugin's OLE target
  // on the view for our own (needs the view window to exist).
  SetUpDropTarget();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (drop_target_ != nullptr) {
    drop_target_->Detach();
    drop_target_->Release();
    drop_target_ = nullptr;
  }
  drop_channel_ = nullptr;
  app_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SetUpAppChannel() {
  app_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "notepad/app",
          &flutter::StandardMethodCodec::GetInstance());
  app_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "ready") {
          dart_ready_ = true;
          for (const auto& files : pending_files_) {
            SendFilesToDart(files);
          }
          pending_files_.clear();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::ForwardFilesToDart(const std::vector<std::string>& paths) {
  if (!dart_ready_) {
    pending_files_.push_back(paths);
    return;
  }
  SendFilesToDart(paths);
}

void FlutterWindow::SendFilesToDart(const std::vector<std::string>& paths) {
  if (!app_channel_) {
    return;
  }
  flutter::EncodableList list;
  for (const auto& path : paths) {
    list.push_back(flutter::EncodableValue(path));
  }
  app_channel_->InvokeMethod(
      "openFiles", std::make_unique<flutter::EncodableValue>(list));
}

void FlutterWindow::SetUpDropTarget() {
  drop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "desktop_drop",
          &flutter::StandardMethodCodec::GetInstance());
  drop_target_ = new AppDropTarget(drop_channel_.get(),
                                   flutter_controller_->view()->GetNativeWindow());
  // OLE holds its own reference; ours keeps the object alive until OnDestroy.
  drop_target_->AddRef();
  AppDropTarget::Attach(flutter_controller_->view()->GetNativeWindow(),
                        drop_target_);
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
