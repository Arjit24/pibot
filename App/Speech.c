#include "Speech.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sherpa-onnx/c-api/c-api.h"

#define PATH_SIZE 1200

static const char *in_folder(char *out, const char *folder, const char *name) {
  snprintf(out, PATH_SIZE, "%s/%s", folder, name);
  return out;
}

const void *pibot_ear_open(const char *folder) {
  char a[PATH_SIZE], b[PATH_SIZE], c[PATH_SIZE], d[PATH_SIZE], e[PATH_SIZE];
  SherpaOnnxOfflineRecognizerConfig config;
  memset(&config, 0, sizeof(config));
  config.feat_config.sample_rate = 16000;
  config.feat_config.feature_dim = 80;
  config.model_config.moonshine.preprocessor = in_folder(a, folder, "preprocess.onnx");
  config.model_config.moonshine.encoder = in_folder(b, folder, "encode.int8.onnx");
  config.model_config.moonshine.uncached_decoder = in_folder(c, folder, "uncached_decode.int8.onnx");
  config.model_config.moonshine.cached_decoder = in_folder(d, folder, "cached_decode.int8.onnx");
  config.model_config.tokens = in_folder(e, folder, "tokens.txt");
  config.model_config.num_threads = 2;
  config.model_config.provider = "cpu";
  config.decoding_method = "greedy_search";
  return SherpaOnnxCreateOfflineRecognizer(&config);
}

char *pibot_ear_hear(const void *ear, const float *samples, int32_t count) {
  if (!ear || !samples || count <= 0) return NULL;
  const SherpaOnnxOfflineStream *stream = SherpaOnnxCreateOfflineStream(ear);
  if (!stream) return NULL;
  SherpaOnnxAcceptWaveformOffline(stream, 16000, samples, count);
  SherpaOnnxDecodeOfflineStream(ear, stream);
  const SherpaOnnxOfflineRecognizerResult *result = SherpaOnnxGetOfflineStreamResult(stream);
  char *text = result && result->text ? strdup(result->text) : NULL;
  if (result) SherpaOnnxDestroyOfflineRecognizerResult(result);
  SherpaOnnxDestroyOfflineStream(stream);
  return text;
}

const void *pibot_voice_open(const char *folder) {
  char a[PATH_SIZE], b[PATH_SIZE], c[PATH_SIZE];
  SherpaOnnxOfflineTtsConfig config;
  memset(&config, 0, sizeof(config));
  config.model.vits.model = in_folder(a, folder, "voice.onnx");
  config.model.vits.tokens = in_folder(b, folder, "tokens.txt");
  config.model.vits.data_dir = in_folder(c, folder, "espeak-ng-data");
  config.model.vits.noise_scale = 0.667f;
  config.model.vits.noise_scale_w = 0.8f;
  config.model.vits.length_scale = 1.0f;
  config.model.num_threads = 2;
  config.model.provider = "cpu";
  config.max_num_sentences = 1;
  config.silence_scale = 0.2f;
  return SherpaOnnxCreateOfflineTts(&config);
}

float *pibot_voice_say(const void *voice, const char *text, float speed, int32_t *count, int32_t *rate) {
  *count = 0;
  *rate = 0;
  if (!voice || !text) return NULL;
  SherpaOnnxGenerationConfig config;
  memset(&config, 0, sizeof(config));
  config.speed = speed;
  config.silence_scale = 0.2f;
  const SherpaOnnxGeneratedAudio *sound = SherpaOnnxOfflineTtsGenerateWithConfig(voice, text, &config, NULL, NULL);
  if (!sound) return NULL;
  float *copy = NULL;
  if (sound->n > 0 && (copy = malloc(sizeof(float) * (size_t)sound->n))) {
    memcpy(copy, sound->samples, sizeof(float) * (size_t)sound->n);
    *count = sound->n;
    *rate = sound->sample_rate;
  }
  SherpaOnnxDestroyOfflineTtsGeneratedAudio(sound);
  return copy;
}

void pibot_free(void *what) { free(what); }
