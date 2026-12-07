package com.mentra.bluetoothsdk.translation

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** AES-GCM ciphertext lives in no-backup app-private storage; the key never leaves Keystore. */
class KeystoreGeminiApiKeyBackingStore(context: Context) : GeminiApiKeyBackingStore {
  private val file = AtomicFile(File(context.applicationContext.noBackupFilesDir, "gemini-api-key.enc"))

  companion object {
    private const val ALIAS = "org.audreyt.easy2see.gemini.api_key"
    private val lock = Any()
    private val aad = "easy2see-gemini-v1".toByteArray(Charsets.UTF_8)
  }

  private fun secretKey(create: Boolean): SecretKey? {
    val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    val existing = store.getKey(ALIAS, null)
    if (existing is SecretKey) return existing
    if (!create) return null
    return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
      init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setKeySize(256)
        .build())
    }.generateKey()
  }

  override fun readKey(): String? = synchronized(lock) {
    try {
      if (!file.baseFile.exists()) return@synchronized null
      val bytes = file.readFully()
      if (bytes.size < 30 || bytes[0] != 1.toByte()) return@synchronized null
      val key = secretKey(false) ?: return@synchronized null
      val cipher = Cipher.getInstance("AES/GCM/NoPadding")
      cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes.copyOfRange(1, 13)))
      cipher.updateAAD(aad)
      String(cipher.doFinal(bytes, 13, bytes.size - 13), Charsets.UTF_8)
    } catch (_: GeneralSecurityException) {
      null
    } catch (_: IOException) {
      null
    }
  }

  override fun writeKey(key: String): Boolean = synchronized(lock) {
    try {
      val cipher = Cipher.getInstance("AES/GCM/NoPadding")
      cipher.init(Cipher.ENCRYPT_MODE, secretKey(true))
      cipher.updateAAD(aad)
      val encrypted = cipher.doFinal(key.toByteArray(Charsets.UTF_8))
      val stream = file.startWrite()
      try {
        stream.write(byteArrayOf(1) + cipher.iv + encrypted)
        file.finishWrite(stream)
      } catch (error: IOException) {
        file.failWrite(stream)
        throw error
      }
      true
    } catch (_: GeneralSecurityException) {
      false
    } catch (_: IOException) {
      false
    }
  }

  override fun deleteKey(): Boolean = synchronized(lock) {
    // Keep the non-exportable encryption key; only credential ciphertext is removed.
    try {
      if (file.baseFile.exists() && !file.baseFile.delete()) return@synchronized false
      file.delete()
      true
    } catch (_: SecurityException) {
      false
    }
  }
}
