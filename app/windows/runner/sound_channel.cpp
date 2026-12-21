#include "sound_channel.h"

#include <windows.h>
#include <mmsystem.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <memory>
#include <string>

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int needed = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                   static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return {};
  std::wstring out(needed, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), needed);
  return out;
}

std::wstring ResolveAssetPath(const std::string& asset) {
  wchar_t module_path[MAX_PATH] = {};
  DWORD len = GetModuleFileNameW(nullptr, module_path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return {};
  std::wstring dir(module_path, len);
  size_t slash = dir.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return {};
  dir.resize(slash + 1);
  std::wstring rel = Utf8ToWide(asset);
  std::replace(rel.begin(), rel.end(), L'/', L'\\');
  return dir + L"data\\flutter_assets\\" + rel;
}

}  // namespace

void RegisterSoundChannel(flutter::BinaryMessenger* messenger) {
  static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      channel;
  channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.lmathieu.sheettick/sound",
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() != "playComplete") {
          result->NotImplemented();
          return;
        }
        std::string asset = "assets/complete.wav";
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          auto it = args->find(flutter::EncodableValue("asset"));
          if (it != args->end()) {
            if (const auto* str = std::get_if<std::string>(&it->second)) {
              if (!str->empty()) asset = *str;
            }
          }
        }
        // Reject path traversal outside data\flutter_assets.
        if (asset.find("..") != std::string::npos) {
          result->Error("INVALID_ASSET", "Invalid asset path");
          return;
        }
        std::wstring full_path = ResolveAssetPath(asset);
        if (full_path.empty()) {
          result->Error("NOT_FOUND", "Could not resolve asset path");
          return;
        }
        PlaySoundW(full_path.c_str(), nullptr,
                   SND_FILENAME | SND_ASYNC | SND_NODEFAULT);
        result->Success();
      });
}
