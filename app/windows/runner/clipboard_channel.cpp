#include "clipboard_channel.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <shellapi.h>

#include <string>
#include <vector>

namespace {

constexpr char kChannelName[] = "com.lmathieu.sheettick/clipboard";

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return std::string();
  const int size = WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
  if (size <= 0) return std::string();
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), out.data(), size, nullptr, nullptr);
  return out;
}

std::wstring Basename(const std::wstring& path) {
  const size_t pos = path.find_last_of(L"\\/");
  return pos == std::wstring::npos ? path : path.substr(pos + 1);
}

std::vector<std::wstring> ReadFileList() {
  std::vector<std::wstring> paths;
  if (!IsClipboardFormatAvailable(CF_HDROP)) return paths;
  HANDLE handle = GetClipboardData(CF_HDROP);
  if (!handle) return paths;
  const HDROP drop = static_cast<HDROP>(handle);
  const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  for (UINT i = 0; i < count; ++i) {
    const UINT length = DragQueryFileW(drop, i, nullptr, 0);
    if (length == 0) continue;
    std::wstring path(length + 1, L'\0');
    const UINT copied = DragQueryFileW(drop, i, path.data(), length + 1);
    if (copied == 0) continue;
    path.resize(copied);
    paths.push_back(path);
  }
  return paths;
}

std::vector<uint8_t> ReadHGlobal(DWORD format) {
  std::vector<uint8_t> bytes;
  if (!IsClipboardFormatAvailable(format)) return bytes;
  HANDLE handle = GetClipboardData(format);
  if (!handle) return bytes;
  const SIZE_T size = GlobalSize(handle);
  if (size == 0) return bytes;
  const void* data = GlobalLock(handle);
  if (!data) return bytes;
  const uint8_t* begin = static_cast<const uint8_t*>(data);
  bytes.assign(begin, begin + size);
  GlobalUnlock(handle);
  return bytes;
}

std::string ReadUnicodeText() {
  if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) return std::string();
  HANDLE handle = GetClipboardData(CF_UNICODETEXT);
  if (!handle) return std::string();
  const wchar_t* text = static_cast<const wchar_t*>(GlobalLock(handle));
  if (!text) return std::string();
  std::wstring wide(text);
  GlobalUnlock(handle);
  return WideToUtf8(wide);
}

flutter::EncodableValue ReadClipboard() {
  flutter::EncodableMap result;
  flutter::EncodableList files;
  std::string text;
  std::vector<uint8_t> png;
  std::vector<uint8_t> dib;
  DWORD png_format = RegisterClipboardFormatW(L"PNG");

  if (OpenClipboard(nullptr)) {
    for (const std::wstring& path : ReadFileList()) {
      flutter::EncodableMap entry;
      entry[flutter::EncodableValue("path")] = flutter::EncodableValue(WideToUtf8(path));
      entry[flutter::EncodableValue("name")] = flutter::EncodableValue(WideToUtf8(Basename(path)));
      files.push_back(flutter::EncodableValue(entry));
    }
    text = ReadUnicodeText();
    if (png_format != 0) png = ReadHGlobal(png_format);
    if (png.empty()) dib = ReadHGlobal(CF_DIB);
    CloseClipboard();
  }

  result[flutter::EncodableValue("files")] = flutter::EncodableValue(files);
  result[flutter::EncodableValue("text")] = flutter::EncodableValue(text);
  if (!png.empty()) {
    result[flutter::EncodableValue("imageBytes")] = flutter::EncodableValue(png);
    result[flutter::EncodableValue("imageName")] = flutter::EncodableValue("pasted-image.png");
  } else if (!dib.empty()) {
    result[flutter::EncodableValue("imageBytes")] = flutter::EncodableValue(dib);
    result[flutter::EncodableValue("imageName")] = flutter::EncodableValue("pasted-image.png");
  }
  return flutter::EncodableValue(result);
}

}  // namespace

void RegisterClipboardChannel(flutter::BinaryMessenger* messenger) {
  static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel;
  channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "readClipboard") {
      result->Success(ReadClipboard());
    } else {
      result->NotImplemented();
    }
  });
}
