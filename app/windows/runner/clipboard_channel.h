#ifndef RUNNER_CLIPBOARD_CHANNEL_H_
#define RUNNER_CLIPBOARD_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>

// Reads copied files, text and images from the Windows clipboard for the notes field's paste.
//
// Channel `com.lmathieu.sheettick/clipboard`, method `readClipboard`:
// - files: CF_HDROP file paths, as {name, path}
// - text: CF_UNICODETEXT, as a string
// - imageBytes/imageName: the PNG clipboard format when present, else the CF_DIB bitmap wrapped as a BMP file header or
//   passed as a raw DIB (the Dart side recognises both) so it can be re-encoded as PNG.
void RegisterClipboardChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_CLIPBOARD_CHANNEL_H_
