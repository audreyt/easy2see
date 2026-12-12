package com.mentra.bluetoothsdk.sgcs

/** The app keys its rows by name. Publish bonds first so a rotating BLE
 * advertisement cannot replace the Classic command address in the same row. */
internal class MemoMindDiscovery {
  private val addresses = mutableSetOf<String>()
  private val bonds = mutableSetOf<String>()

  fun clear() {
    addresses.clear()
    bonds.clear()
  }

  fun add(address: String, name: String, bonded: Boolean): Boolean {
    if (bonded) bonds.add(name.lowercase()) else if (name.lowercase() in bonds) return false
    return addresses.add(address)
  }
}

internal class MemoMindTarget private constructor(private val address: String?, private val name: String?) {
  fun matches(candidateAddress: String, candidateName: String?): Boolean =
    address?.equals(candidateAddress, ignoreCase = true)
      ?: name?.equals(candidateName, ignoreCase = true) ?: false

  companion object {
    private val addressPattern = Regex("([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}")

    fun from(id: String): MemoMindTarget? = when {
      id.isBlank() || id == "NOT_SET" -> null
      addressPattern.matches(id) -> MemoMindTarget(id, null)
      else -> MemoMindTarget(null, id)
    }
  }
}

/**
 * Android's GATT completion releases the local write slot; a separate GM
 * notification credits the fragment or answers the command. Either can arrive first.
 */
internal class MemoMindFrameExchange(private val transfer: GmTransfer) {
  var awaitingGatt = false
    private set
  var status: Int? = null
    private set

  val phase: GmTransfer.Phase get() = transfer.phase

  fun startFrame(): ByteArray? {
    if (awaitingGatt) return null
    val frame = transfer.frameToWrite ?: return null
    transfer.markWritten()
    awaitingGatt = true
    return frame
  }

  fun writeCompleted() {
    awaitingGatt = false
  }

  fun receive(empty: Boolean, message: GmWire.Inbound?) {
    val before = phase
    transfer.advance(empty, message)
    if (before != GmTransfer.Phase.done && phase == GmTransfer.Phase.done) {
      status = message?.status
    }
  }
}

internal sealed class MemoMindHudContent(val service: Int, val command: Int) {
  data class Page(val lines: List<String>) : MemoMindHudContent(GmCommands.teleprompter, 0x05) {
    override fun encode() = GmCommands.teleprompterText(lines)
  }

  data class Translation(val translated: String, val source: String) :
    MemoMindHudContent(GmCommands.translation, 0x04) {
    override fun encode() = GmCommands.translationFinal(translated, source)
  }

  abstract fun encode(): ByteArray?

  // On retail Classic firmware the translation view hides the source behind
  // a head-up gesture. The fixed page instead lights rows 3..5 at eye level.
  fun classicPage(): Page {
    val rows = when (this) {
      is Translation -> {
        val target = wrap(translated).takeLast(3)
        val original = wrap(source).takeLast(2)
        List(4 - target.size) { " " } + target + original
      }
      is Page -> {
        val visible = lines.flatMap { wrap(it).ifEmpty { listOf(" ") } }.takeLast(6)
        List((5 - visible.size).coerceIn(0, 3)) { " " } + visible
      }
    }
    // The retail page is a single string in an array. Separate array items
    // are not separate rows on this firmware.
    return Page(listOf(rows.joinToString("\n")))
  }

  private fun wrap(value: String): List<String> {
    val rows = mutableListOf<String>()
    for (line in value.lineSequence()) {
      var text = line.trim()
      while (text.isNotEmpty()) {
        var end = 0
        var units = 0
        while (end < text.length) {
          val point = text.codePointAt(end)
          units += if (point < 128) 1 else 2
          // 32 Latin or 16 full-width glyphs fit the retail focus box.
          if (units > 32) break
          end += Character.charCount(point)
        }
        if (end < text.length && !text[end].isWhitespace()) {
          val space = text.lastIndexOf(' ', end)
          if (space > 0 && text[end].code < 128) end = space
        }
        rows.add(text.substring(0, end).trimEnd())
        text = text.substring(end).trimStart()
      }
    }
    return rows
  }

  companion object {
    fun text(value: String): MemoMindHudContent? =
      value.takeIf { it.isNotBlank() }?.let { Page(it.split('\n')) }

    fun bilingual(top: String, bottom: String): MemoMindHudContent? =
      if (top.isBlank() || bottom.isBlank()) text(top.ifBlank { bottom }) else Translation(top, bottom)
  }
}
