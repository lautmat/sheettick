#include "drop_files_channel.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <shellapi.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>
#include <vector>

namespace {

constexpr char kChannelName[] = "com.lmathieu.sheettick/drop";

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return std::string();
  const int size = WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
  if (size <= 0) return std::string();
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), out.data(), size, nullptr, nullptr);
  return out;
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_channel;
std::vector<std::string> g_pending;
// Set once Dart has attached its listener and drained anything dropped before it was ready.
bool g_dart_ready = false;

flutter::EncodableValue ToEncodable(const std::vector<std::string>& paths) {
  flutter::EncodableList list;
  for (const auto& p : paths) list.push_back(flutter::EncodableValue(p));
  return flutter::EncodableValue(list);
}

}  // namespace

void RegisterDropFilesChannel(HWND window, flutter::BinaryMessenger* messenger) {
  DragAcceptFiles(window, TRUE);
  g_dart_ready = false;
  g_channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "takeDroppedFiles") {
      // Dart's listener is attached: hand over anything dropped before it was, and push future drops directly.
      g_dart_ready = true;
      result->Success(ToEncodable(g_pending));
      g_pending.clear();
    } else {
      result->NotImplemented();
    }
  });
}

bool HandleDropFilesMessage(UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result) {
  if (message != WM_DROPFILES) return false;
  const HDROP drop = reinterpret_cast<HDROP>(wparam);
  if (drop != nullptr) {
    std::vector<std::string> paths;
    const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < count; ++i) {
      const UINT length = DragQueryFileW(drop, i, nullptr, 0);
      if (length == 0) continue;
      std::wstring path(length + 1, L'\0');
      const UINT copied = DragQueryFileW(drop, i, path.data(), length + 1);
      if (copied == 0) continue;
      path.resize(copied);
      paths.push_back(WideToUtf8(path));
    }
    DragFinish(drop);
    if (!paths.empty()) {
      if (g_dart_ready && g_channel) {
        g_channel->InvokeMethod(
            "onDroppedFiles",
            std::make_unique<flutter::EncodableValue>(ToEncodable(paths)),
            nullptr);
      } else {
        for (auto& p : paths) g_pending.push_back(std::move(p));
      }
    }
  }
  if (result != nullptr) *result = 0;
  return true;
}

void UnregisterDropFilesChannel(HWND window) {
  if (window != nullptr) DragAcceptFiles(window, FALSE);
  g_channel.reset();
  g_pending.clear();
  g_dart_ready = false;
}
