#include <jni.h>
#include <transcribe.h>

#include <cstring>
#include <vector>

namespace {
bool check(JNIEnv *env, transcribe_status status) {
  if (status == TRANSCRIBE_OK) return true;
  env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), transcribe_status_string(status));
  return false;
}
}  // namespace

extern "C" JNIEXPORT jlong JNICALL
Java_com_mentra_bluetoothsdk_translation_NanoNative_open(JNIEnv *env, jobject, jstring path) {
  transcribe_model_load_params load;
  transcribe_model_load_params_init(&load);
  load.backend = TRANSCRIBE_BACKEND_CPU;
  transcribe_session_params params;
  transcribe_session_params_init(&params);
  params.n_threads = 4;
  transcribe_session *session = nullptr;
  const char *file = env->GetStringUTFChars(path, nullptr);
  if (!file) return 0;
  auto status = transcribe_open(file, &load, &params, &session);
  env->ReleaseStringUTFChars(path, file);
  if (!check(env, status)) return 0;
  return reinterpret_cast<jlong>(session);
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_mentra_bluetoothsdk_translation_NanoNative_recognize(JNIEnv *env, jobject, jlong handle,
                                                            jfloatArray samples) {
  auto *session = reinterpret_cast<transcribe_session *>(handle);
  transcribe_run_params params;
  transcribe_run_params_init(&params);
  params.language = "en";
  params.timestamps = TRANSCRIBE_TIMESTAMPS_NONE;
  int count = env->GetArrayLength(samples);
  std::vector<float> audio(count);
  env->GetFloatArrayRegion(samples, 0, count, audio.data());
  if (!check(env, transcribe_run(session, audio.data(), count, &params))) return nullptr;
  const char *text = transcribe_full_text(session);
  const auto length = static_cast<jsize>(std::strlen(text));
  auto bytes = env->NewByteArray(length);
  if (bytes) env->SetByteArrayRegion(bytes, 0, length, reinterpret_cast<const jbyte *>(text));
  return bytes;
}

extern "C" JNIEXPORT void JNICALL
Java_com_mentra_bluetoothsdk_translation_NanoNative_close(JNIEnv *, jobject, jlong handle) {
  transcribe_session_free(reinterpret_cast<transcribe_session *>(handle));
}
