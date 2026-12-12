#include <jni.h>
#include <llama.h>

#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace {
constexpr int kContext = 1024;
constexpr int kMaxOutput = 384;
constexpr int kBatch = kContext - kMaxOutput;

struct Translator {
  std::unique_ptr<llama_model, decltype(&llama_model_free)> model{nullptr, llama_model_free};
  std::unique_ptr<llama_context, decltype(&llama_free)> context{nullptr, llama_free};
  std::vector<llama_token> prompt;
};

void fail(JNIEnv *env, const char *message) {
  env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), message);
}

// GGUF token pieces are UTF-8, not JNI's modified UTF-8. Decode the complete
// output together: a token boundary may split a Chinese character.
jstring fromUtf8(JNIEnv *env, const std::string &bytes) {
  auto data = env->NewByteArray(bytes.size());
  if (!data) return nullptr;
  env->SetByteArrayRegion(data, 0, bytes.size(), reinterpret_cast<const jbyte *>(bytes.data()));
  auto string = env->FindClass("java/lang/String");
  auto init = env->GetMethodID(string, "<init>", "([BLjava/lang/String;)V");
  return static_cast<jstring>(env->NewObject(string, init, data, env->NewStringUTF("UTF-8")));
}
}  // namespace

extern "C" JNIEXPORT jlong JNICALL
Java_com_mentra_bluetoothsdk_translation_SottoNative_open(JNIEnv *env, jobject, jstring path) {
  static std::once_flag init;
  std::call_once(init, llama_backend_init);
  auto session = std::make_unique<Translator>();
  auto modelParams = llama_model_default_params();
  modelParams.n_gpu_layers = 0;
  const char *file = env->GetStringUTFChars(path, nullptr);
  if (!file) return 0;
  session->model.reset(llama_model_load_from_file(file, modelParams));
  env->ReleaseStringUTFChars(path, file);
  if (!session->model) {
    fail(env, "Could not load the Sotto GGUF");
    return 0;
  }
  auto params = llama_context_default_params();
  params.n_ctx = kContext;
  params.n_batch = kBatch;
  params.n_threads = 4;
  params.n_threads_batch = 4;
  session->context.reset(llama_init_from_model(session->model.get(), params));
  if (!session->context) {
    fail(env, "Could not allocate the Sotto context");
    return 0;
  }
  return reinterpret_cast<jlong>(session.release());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_mentra_bluetoothsdk_translation_SottoNative_translate(JNIEnv *env, jobject, jlong handle,
                                                           jstring prompt) {
  auto &session = *reinterpret_cast<Translator *>(handle);
  auto *ctx = session.context.get();
  auto *vocab = llama_model_get_vocab(session.model.get());
  auto getBytes = env->GetMethodID(env->GetObjectClass(prompt), "getBytes", "(Ljava/lang/String;)[B");
  auto input = static_cast<jbyteArray>(env->CallObjectMethod(prompt, getBytes, env->NewStringUTF("UTF-8")));
  if (!input) return nullptr;
  auto size = env->GetArrayLength(input);
  auto *data = env->GetByteArrayElements(input, nullptr);
  if (!data) return nullptr;
  std::vector<llama_token> tokens(kBatch);
  int count = llama_tokenize(vocab, reinterpret_cast<const char *>(data), size, tokens.data(),
                             kBatch, false, true);
  env->ReleaseByteArrayElements(input, data, JNI_ABORT);
  if (count <= 0) {
    fail(env, "Subtitle exceeds Sotto's context budget");
    return nullptr;
  }
  // Streaming revisions normally share CTX and most of CUR. Drop the previous
  // generated suffix, retaining only identical prompt tokens in this session.
  auto memory = llama_get_memory(ctx);
  int shared = 0;
  while (shared < count - 1 && shared < static_cast<int>(session.prompt.size()) &&
         session.prompt[shared] == tokens[shared]) ++shared;
  if (!shared || !llama_memory_seq_rm(memory, 0, shared, -1)) {
    llama_memory_clear(memory, false);
    shared = 0;
  }
  session.prompt.clear();
  auto batch = llama_batch_get_one(tokens.data() + shared, count - shared);
  std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
      llama_sampler_init_greedy(), llama_sampler_free);
  std::string translated;
  llama_token token;
  for (int i = 0; i < kMaxOutput; ++i) {
    if (llama_decode(ctx, batch) != 0) {
      fail(env, "Sotto decoding failed");
      return nullptr;
    }
    token = llama_sampler_sample(sampler.get(), ctx, -1);
    if (llama_vocab_is_eog(vocab, token)) {
      session.prompt.assign(tokens.begin(), tokens.begin() + count);
      return fromUtf8(env, translated);
    }
    char piece[512];
    int length = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
    if (length < 0) {
      fail(env, "Invalid Sotto token");
      return nullptr;
    }
    translated.append(piece, length);
    batch = llama_batch_get_one(&token, 1);
  }
  fail(env, "Sotto did not finish the subtitle");
  return nullptr;
}

extern "C" JNIEXPORT void JNICALL
Java_com_mentra_bluetoothsdk_translation_SottoNative_close(JNIEnv *, jobject, jlong handle) {
  delete reinterpret_cast<Translator *>(handle);
}
