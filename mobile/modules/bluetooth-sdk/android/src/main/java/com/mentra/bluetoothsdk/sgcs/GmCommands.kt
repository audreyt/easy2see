package com.mentra.bluetoothsdk.sgcs

import com.google.gson.stream.JsonReader
import com.google.gson.stream.JsonToken
import java.io.IOException
import java.io.StringReader

internal object GmJSON {
  /** Compact JSON with Unicode preserved, matching the Swift wire examples. */
  fun string(text: String): String = buildString {
    append('"')
    for (char in text) {
      when (char) {
        '"' -> append("\\\"")
        '\\' -> append("\\\\")
        '\b' -> append("\\b")
        '\u000C' -> append("\\f")
        '\n' -> append("\\n")
        '\r' -> append("\\r")
        '\t' -> append("\\t")
        in '\u0000'..'\u001f' -> append("\\u00").append(char.code.toString(16).padStart(2, '0'))
        else -> append(char)
      }
    }
    append('"')
  }

  fun ints(values: List<Int>): String =
    values.joinToString(separator = ",", prefix = "[", postfix = "]")

  fun strings(values: List<String>): String =
    values.joinToString(separator = ",", prefix = "[", postfix = "]", transform = ::string)

  fun `object`(pairs: List<Pair<String, String>>): String =
    pairs.joinToString(separator = ",", prefix = "{", postfix = "}") { (key, value) ->
      "${string(key)}:$value"
    }

  fun isValid(text: String): Boolean {
    // The SDK's Gson reader also accepts these non-JSON lexemes in non-lenient mode.
    var quoted = false
    var escaped = false
    for ((index, char) in text.withIndex()) {
      if (quoted) {
        if (char < ' ') return false
        if (escaped) {
          if (char !in "\"\\/bfnrtu") return false
          escaped = false
        } else if (char == '\\') {
          escaped = true
        } else if (char == '"') {
          quoted = false
        }
      } else if (char == '"') {
        quoted = true
      } else if (char < ' ' && char !in "\t\r\n" ||
        char in 'A'..'Z' && (char != 'E' || index == 0 || text[index - 1] !in '0'..'9')
      ) {
        return false
      }
    }
    return try {
      JsonReader(StringReader(text)).use { reader ->
        if (reader.peek() == JsonToken.END_DOCUMENT) return false
        reader.skipValue()
        reader.peek() == JsonToken.END_DOCUMENT
      }
    } catch (_: IOException) {
      false
    } catch (_: NumberFormatException) {
      false
    }
  }
}

internal object GmCommands {
  const val system = 0x01
  const val translation = 0x03
  const val teleprompter = 0x04
  const val notification = 0x05
  const val webBridge = 0x0F

  const val heartbeat = 0x01
  const val deviceInfo = 0x02
  const val deviceStatus = 0x06
  const val screenHeight = 0x0A
  const val opticalDistance = 0x0B
  const val headUpAngle = 0x0C
  const val brightness = 0x0E
  const val autoBrightness = 0x0F
  const val webBridgeMessage = 0x28

  fun heartbeatBody(): ByteArray = ByteArray(0)

  fun brightness(level: Int): ByteArray? = GmWire.int8(level)

  fun autoBrightness(enabled: Boolean): ByteArray? = GmWire.int8(if (enabled) 1 else 0)

  fun screenHeight(level: Int): ByteArray? = GmWire.int8(level)

  fun opticalDistance(level: Int): ByteArray? = GmWire.int8(level)

  fun headUpAngle(degrees: Int): ByteArray? = GmWire.int8(degrees)

  /** Native teleprompter geometry. Levels are firmware values, not pixel sizes. */
  fun teleprompterStart(
    width: Int = 600, height: Int = 350, cachePages: Int = 3, mode: Int = 1,
    fontSize: Int = 1, lineWidth: Int = 2, scene: Int = 0,
  ): ByteArray? = GmWire.jsonTLV(GmJSON.ints(listOf(width, height, cachePages, mode, fontSize, lineWidth, scene)))

  /** [contentMode] 1 replaces the page, 2 prepends, 3 appends. */
  fun teleprompterText(lines: List<String>, contentMode: Int = 1): ByteArray? {
    val mode = GmWire.int8(contentMode) ?: return null
    val json = GmWire.jsonTLV(GmJSON.strings(lines)) ?: return null
    return mode + json
  }

  // Classic page mode uses font, spacing, scroll mode, speed, brightness,
  // position, timer and protocol version, rather than the BLE canvas size.
  fun classicPageStart(): ByteArray = requireNotNull(GmWire.jsonTLV("[1,2,1,3,50,50,0,2]"))

  fun classicPageRefresh(): ByteArray =
    requireNotNull(GmWire.int8(1)) + requireNotNull(GmWire.int8(0)) + requireNotNull(GmWire.jsonTLV("[3,4]"))

  fun translationStart(label: String = "Easy2See"): ByteArray? = GmWire.stringTLV(label)

  /** Translated text first, source second, matching the native translation UI. */
  fun translationFinal(translated: String, source: String): ByteArray? =
    GmWire.jsonTLV(GmJSON.strings(listOf(translated, source)))

  fun notification(
    id: Int, app: String, title: String, body: String, timestampSeconds: Long, packageName: String,
  ): ByteArray? {
    val style = GmWire.int8(1) ?: return null
    val json = GmJSON.`object`(
      listOf(
        "id" to id.toString(),
        "a" to GmJSON.string(app),
        "type" to "0",
        "ts" to timestampSeconds.toString(),
        "c" to GmJSON.string(body),
        "ti" to GmJSON.string(title),
        "pkg_name" to GmJSON.string(packageName),
      ),
    )
    val encoded = GmWire.jsonTLV(json) ?: return null
    return style + encoded
  }
}

internal object GmLevels {
  /** Settings are 0–100 percent; firmware brightness is 0–10. */
  fun brightness(percent: Int): Int = (percent.coerceIn(0, 100) + 5) / 10

  fun optic(level: Int): Int = level.coerceIn(0, 8)

  fun angle(degrees: Int): Int = degrees.coerceIn(0, 60)
}

/** Service UUID is the strong signal; names are a fallback for retail advertisements. */
internal object GmScanFilter {
  const val legacyService = "fb349b5f-8000-0080-0010-002020000000"
  const val nimoService = "00007033-0000-1000-8000-00805f9b34fb"

  fun matches(name: String?, advertisedServices: List<String> = emptyList()): Boolean {
    if (advertisedServices.any { normalize(it) == legacyService }) return true
    val lower = name?.trim()?.lowercase() ?: return false
    if (lower.isEmpty() || "nimo" in lower) return false
    return "memomind" in lower || "memo mind" in lower || "xgimi" in lower ||
      lower.startsWith("gm-") || lower.startsWith("gm_")
  }

  fun isRejectedService(uuid: String): Boolean = normalize(uuid) == nimoService

  fun normalize(uuid: String): String = uuid.trim().lowercase()
}
