#ifndef RUNNER_DROP_FILES_CHANNEL_H_
#define RUNNER_DROP_FILES_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// Receives files dragged from Explorer (or any shell source that offers CF_HDROP) and dropped on the app window.
//
// Channel `com.lmathieu.sheettick/drop`, method `takeDroppedFiles` (polled by Dart): returns the full paths of the
// files dropped so far and clears them, so each drop is handled once. The drop is a copy: the source keeps its files
// (the app copies them into its attachment cache).
void RegisterDropFilesChannel(HWND window, flutter::BinaryMessenger* messenger);

// Handles |message| if it is related to a file drop (WM_DROPFILES); returns true and sets |result| when it did.
// Call from the top-level window's message handler before Flutter sees the message.
bool HandleDropFilesMessage(UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result);

// Stops accepting drops for the window; call before the window is destroyed.
void UnregisterDropFilesChannel(HWND window);

#endif  // RUNNER_DROP_FILES_CHANNEL_H_
