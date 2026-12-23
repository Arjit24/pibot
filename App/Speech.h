// A small, plain doorway to the offline speech library (sherpa-onnx).
#ifndef PIBOT_SPEECH_H
#define PIBOT_SPEECH_H

#include <stdint.h>

/// Loads the model that turns speech into text. `folder` holds its files. NULL if that fails.
const void *pibot_ear_open(const char *folder);
/// What was said in 16 kHz mono sound. Free the answer with pibot_free. NULL if that fails.
char *pibot_ear_hear(const void *ear, const float *samples, int32_t count);

/// Loads the voice made on the phone. NULL if that fails.
const void *pibot_voice_open(const char *folder);
/// Speaks one sentence. Free the sound with pibot_free. NULL if that fails.
float *pibot_voice_say(const void *voice, const char *text, float speed, int32_t *count, int32_t *rate);

void pibot_free(void *what);

#endif
