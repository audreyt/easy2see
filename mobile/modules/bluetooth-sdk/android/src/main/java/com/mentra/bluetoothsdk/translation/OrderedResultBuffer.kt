package com.mentra.bluetoothsdk.translation

/** Failed/empty requests advance the cursor without blocking later speech results. */
class OrderedResultBuffer<Value : Any> {
  private var nextSeq = 1
  private val pending = mutableMapOf<Int, Value?>()
  fun reset() { nextSeq = 1; pending.clear() }
  fun complete(seq: Int, value: Value?): List<Value> {
    if (seq < nextSeq) return emptyList()
    pending[seq] = value
    val ready = mutableListOf<Value>()
    while (pending.containsKey(nextSeq)) {
      pending.remove(nextSeq)?.let(ready::add)
      nextSeq++
    }
    return ready
  }
}
