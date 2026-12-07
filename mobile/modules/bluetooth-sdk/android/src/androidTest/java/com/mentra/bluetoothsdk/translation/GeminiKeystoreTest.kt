package com.mentra.bluetoothsdk.translation

import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GeminiKeystoreTest {
  @Test fun encryptedCredentialSurvivesReconstructionRejectsTamperingAndClears() {
    val context = InstrumentationRegistry.getInstrumentation().targetContext
    val backing = KeystoreGeminiApiKeyBackingStore(context)
    val previous = backing.readKey()
    try {
      val store = GeminiApiKeyStore(backing)
      assertTrue(store.setKey(" synthetic-device-secret ").configured)
      assertEquals("synthetic-device-secret", GeminiApiKeyStore(context).resolveKey())
      assertEquals(mapOf("configured" to true, "source" to "keystore"), store.status().dictionary)
      val file = File(context.noBackupFilesDir, "gemini-api-key.enc")
      val first = file.readBytes()
      assertFalse(String(first, Charsets.ISO_8859_1).contains("synthetic-device-secret"))
      assertTrue(backing.writeKey("synthetic-device-secret"))
      assertFalse(first.contentEquals(file.readBytes()))
      val tampered = file.readBytes()
      tampered[tampered.lastIndex] = (tampered.last().toInt() xor 1).toByte()
      file.writeBytes(tampered)
      assertNull(KeystoreGeminiApiKeyBackingStore(context).readKey())
      assertTrue(backing.writeKey("replacement"))
      assertFalse(store.setKey("").configured)
      assertNull(GeminiApiKeyStore(context).resolveKey())
    } finally {
      if (previous == null) backing.deleteKey() else backing.writeKey(previous)
    }
  }
}
