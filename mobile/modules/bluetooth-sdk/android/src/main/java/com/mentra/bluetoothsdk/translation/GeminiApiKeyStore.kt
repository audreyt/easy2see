package com.mentra.bluetoothsdk.translation

import android.content.Context

/** Secret storage boundary. Implementations never log key bytes or exception details. */
interface GeminiApiKeyBackingStore {
  fun readKey(): String?
  fun writeKey(key: String): Boolean
  fun deleteKey(): Boolean
}

class InMemoryGeminiApiKeyBackingStore(initialKey: String? = null) : GeminiApiKeyBackingStore {
  private var stored = initialKey
  @Synchronized override fun readKey() = stored
  @Synchronized override fun writeKey(key: String): Boolean { stored = key; return true }
  @Synchronized override fun deleteKey(): Boolean { stored = null; return true }
}

/** Runtime credentials; only configured/source are exposed by status. */
class GeminiApiKeyStore(
  private val backing: GeminiApiKeyBackingStore = InMemoryGeminiApiKeyBackingStore(),
) {
  constructor(context: Context) : this(KeystoreGeminiApiKeyBackingStore(context.applicationContext))

  /**
   * `keychain` is the cross-platform wire token for "held in the platform's secure key store"
   * (see GeminiApiKeySource in BluetoothSdk.types.ts). The JavaScript key bridge and the
   * Translation screen treat every other value as no key, so Android reports it too, even
   * though the store behind it is an Android Keystore.
   */
  enum class KeySource(val wireValue: String) { KEYSTORE("keychain"), NONE("none") }
  data class Status(val configured: Boolean, val source: KeySource) {
    val dictionary: Map<String, Any> get() = mapOf("configured" to configured, "source" to source.wireValue)
  }

  @Synchronized fun resolveKey(): String? = GeminiTranslationConfig.sanitizedApiKey(backing.readKey())
  @Synchronized fun status(): Status =
    if (resolveKey() != null) Status(true, KeySource.KEYSTORE) else Status(false, KeySource.NONE)
  @Synchronized fun setKey(raw: String): Status {
    val clean = GeminiTranslationConfig.sanitizedApiKey(raw)
    if (clean == null) backing.deleteKey() else backing.writeKey(clean)
    return status()
  }

  companion object {
    @Volatile private var instance: GeminiApiKeyStore? = null
    /** Shared device store; retains only application-scoped storage. */
    fun shared(context: Context): GeminiApiKeyStore = instance ?: synchronized(this) {
      instance ?: GeminiApiKeyStore(context.applicationContext).also { instance = it }
    }
  }
}
