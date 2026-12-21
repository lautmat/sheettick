#ifndef RUNNER_SOUND_CHANNEL_H_
#define RUNNER_SOUND_CHANNEL_H_

#include <flutter/binary_messenger.h>

// Plays short bundled UI sounds (such as the task-completion chime) asynchronously via WinMM.
//
// Channel `com.lmathieu.sheettick/sound`, method `playComplete` with optional `{"asset": "assets/complete.wav"}`.
void RegisterSoundChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_SOUND_CHANNEL_H_
