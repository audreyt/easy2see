package com.mentra.bluetoothsdk.sgcs

import android.Manifest
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothSocket
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.mentra.bluetoothsdk.Bridge
import com.mentra.bluetoothsdk.DeviceStore
import com.mentra.bluetoothsdk.PhotoRequest
import com.mentra.bluetoothsdk.utils.ConnTypes
import com.mentra.bluetoothsdk.utils.DeviceTypes
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.json.JSONException
import org.json.JSONObject

/** Stock MemoMind GM over secure Classic SPP or BLE. Speech capture stays on the phone. */
class MemoMindOne : SGCManager() {
  init {
    type = DeviceTypes.MEMOMIND_ONE
    hasMic = false
  }

  override val showBrightnessConfirmation = false
  override val showConnectionConfirmation = false
  override val sceneHandoffRequiresClear = false

  private val handler = Handler(Looper.getMainLooper())
  private val context get() = Bridge.getContext()
  private val adapter get() = (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

  // All link, queue, and HUD state belongs to the main looper.
  private var scanner: BluetoothLeScanner? = null
  private var scanCallback: ScanCallback? = null
  private val seen = MemoMindDiscovery()
  private var selected: MemoMindTarget? = null
  private var selectedDeviceAddress: String? = null
  private var selectedDeviceName: String? = null
  @Volatile private var connectedName = ""
  private var gatt: BluetoothGatt? = null
  private var serial: BluetoothSocket? = null
  private var serialIo: CoroutineScope? = null
  private var linkStage = LinkStage.IDLE
  private var writeCharacteristic: BluetoothGattCharacteristic? = null
  private var notifyCharacteristic: BluetoothGattCharacteristic? = null
  private var cccd: BluetoothGattDescriptor? = null
  private var frameBytes = 20
  private var retries = 0

  private enum class LinkStage { IDLE, CONNECTING, DISCOVERING, MTU, SUBSCRIBING, HEARTBEAT, READY }
  private enum class HudAction { OPEN, STOP, TEXT, REFRESH, RESUME }

  private class Command(
    val service: Int,
    val command: Int,
    val body: ByteArray,
    val hudAction: HudAction? = null,
    val revision: Int = 0,
  )

  private class Active(
    val command: Command,
    val event: Int,
    val exchange: MemoMindFrameExchange,
    val retried: Boolean,
    val fragmented: Boolean,
  )

  private val receiver = GmReceiver()
  private var events = GmEventIds()
  private val pending = linkedMapOf<Pair<Int, Int>, Command>()
  private var active: Active? = null

  private var openHud: Int? = null
  private var desiredHud: MemoMindHudContent? = null
  private var revision = 0
  private var sentRevision: Int? = null
  private var hudRecoveryRevision: Int? = null
  private var abandonedRevision: Int? = null
  private var displayAfterMs = 0L

  private val scanTimeout = Runnable { closeScanAndPublishIdle() }
  private val bringUpTimeout = Runnable { linkFailed("link setup timed out") }
  private val commandTimeout = Runnable { onCommandTimeout() }
  private val retryLink = Runnable { if (selected != null) connectSelected() }
  private val displayPace = Runnable { pump() }
  private val keepalive = object : Runnable {
    override fun run() {
      if (linkStage != LinkStage.READY) return
      ping()
      getBatteryStatus()
      handler.postDelayed(this, KEEPALIVE_MS)
    }
  }

  override fun findCompatibleDevices() = onMain {
    endSelection()
    seen.clear()
    DeviceStore.apply("glasses", "connectionState", ConnTypes.SCANNING)
    val savedAddress = savedAddress()
    for (device in bondedDevices()) {
      val name = radio { device.name }
      if (GmScanFilter.matches(name) || savedAddress?.equals(device.address, ignoreCase = true) == true) {
        publishDiscovery(device.address, name, null)
      }
    }
    if (!startScan()) closeScanAndPublishIdle()
  }

  override fun connectById(id: String) = onMain {
    val target = MemoMindTarget.from(id) ?: return@onMain
    val address = selectedDeviceAddress
    if (linkStage != LinkStage.IDLE && address != null && target.matches(address, selectedDeviceName)) return@onMain
    endSelection()
    selected = target
    connectSelected()
  }

  private fun connectSelected() {
    val target = selected ?: return
    DeviceStore.apply("glasses", "connectionState", ConnTypes.CONNECTING)
    val bonded = bondedDevices()
    val savedAddress = savedAddress()
    val savedName = DeviceStore.get("bluetooth", "device_name") as? String
    // Prefer the saved bond when a legacy name-only request refers to it. Otherwise
    // use only an exact match; never connect to a different nearby MemoMind by prefix.
    val saved = bonded.firstOrNull {
      savedAddress?.equals(it.address, ignoreCase = true) == true &&
        target.matches(it.address, savedName ?: radio { it.name })
    }
    val device = saved ?: bonded.singleOrNull { target.matches(it.address, radio { it.name }) }
    if (device != null) {
      val name = radio { device.name } ?: savedName?.takeIf { device === saved }
      val services = radio { device.uuids }?.map { it.uuid }.orEmpty()
      val commandId = when {
        COMMAND_SPP in services -> COMMAND_SPP
        LEGACY_SPP in services -> LEGACY_SPP
        radio { device.type } == BluetoothDevice.DEVICE_TYPE_LE -> null
        else -> COMMAND_SPP // A new bond may not have finished SDP yet.
      }
      if (commandId != null) connectSerial(device, name, commandId) else connectGatt(device, name)
    } else if (!startScan()) {
      closeScanAndPublishIdle()
    }
  }

  private fun savedAddress(): String? =
    if (DeviceStore.get("bluetooth", "default_wearable") == type) {
      DeviceStore.get("bluetooth", "device_address") as? String
    } else null

  private fun bondedDevices(): Set<BluetoothDevice> = radio { adapter?.bondedDevices }.orEmpty()

  private fun startScan(): Boolean {
    stopLeScan()
    val next = radio(Manifest.permission.BLUETOOTH_SCAN) { adapter?.bluetoothLeScanner } ?: return false
    val callback = object : ScanCallback() {
      override fun onScanResult(callbackType: Int, result: ScanResult) {
        handler.post {
          if (scanCallback === this) this@MemoMindOne.onScanResult(result)
        }
      }

      override fun onScanFailed(errorCode: Int) {
        handler.post {
          if (scanCallback === this) {
            Bridge.log("MemoMind: BLE scan failed ($errorCode)")
            closeScanAndPublishIdle()
          }
        }
      }
    }
    scanner = next
    scanCallback = callback
    val started = radio(Manifest.permission.BLUETOOTH_SCAN) {
      next.startScan(emptyList(), ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), callback)
      true
    } == true
    if (started && selected != null) handler.postDelayed(scanTimeout, SETUP_TIMEOUT_MS)
    return started
  }

  private fun onScanResult(result: ScanResult) {
    val device = result.device
    val address = device.address
    val advertisedName = result.scanRecord?.deviceName
    val systemName = radio { device.name }
    val name = advertisedName ?: systemName
    val services = result.scanRecord?.serviceUuids.orEmpty().map { it.uuid.toString() }
    val target = selected
    if (target != null) {
      when {
        target.matches(address, name) -> connectGatt(device, name)
        target.matches(address, systemName) -> connectGatt(device, systemName)
      }
    } else if (GmScanFilter.matches(name, services) || GmScanFilter.matches(systemName)) {
      publishDiscovery(address, name, result.rssi)
    }
  }

  private fun publishDiscovery(address: String, name: String?, rssi: Int?) {
    val label = name?.takeIf { it.isNotBlank() } ?: type
    if (seen.add(address, label, bonded = rssi == null)) {
      Bridge.sendDiscoveredDevice(type, label, address, rssi)
    }
  }

  override fun stopScan() = onMain {
    if (scanCallback != null) closeScanAndPublishIdle()
  }

  private fun closeScanAndPublishIdle() {
    stopLeScan()
    if (linkStage == LinkStage.IDLE) disconnect()
  }

  private fun stopLeScan() {
    handler.removeCallbacks(scanTimeout)
    val old = scanner
    val callback = scanCallback
    scanner = null
    scanCallback = null
    if (old != null && callback != null) radio(Manifest.permission.BLUETOOTH_SCAN) { old.stopScan(callback) }
  }

  // The retail Android bond also exposes BLE audio services without a GM
  // characteristic. Use the vendor's command socket, never the recording UUID.
  private fun connectSerial(device: BluetoothDevice, name: String?, commandId: UUID) {
    stopLeScan()
    linkStage = LinkStage.CONNECTING
    selectedDeviceAddress = device.address
    selectedDeviceName = name
    radio(Manifest.permission.BLUETOOTH_SCAN) { adapter?.cancelDiscovery() }
    val socket = try {
      radio { device.createRfcommSocketToServiceRecord(commandId) }
    } catch (_: IOException) {
      null
    }
    if (socket == null) {
      linkFailed("could not create secure command socket")
      return
    }
    serial = socket
    handler.postDelayed(bringUpTimeout, SETUP_TIMEOUT_MS)
    val io = CoroutineScope(Dispatchers.IO)
    serialIo = io
    io.launch {
      try {
        socket.connect()
        handler.post {
          if (serial !== socket) return@post
          frameBytes = GmWire.maxFrameBytes
          linkStage = LinkStage.HEARTBEAT
          enqueueSystem(GmCommands.heartbeat, GmCommands.heartbeatBody())
        }
        val input = socket.inputStream
        val buffer = ByteArray(2048)
        while (true) {
          val size = input.read(buffer)
          if (size < 0) break
          if (size == 0) continue
          val bytes = buffer.copyOf(size)
          handler.post { if (serial === socket) receiveFrames(bytes) }
        }
      } catch (_: IOException) {
        // Closing the socket also unblocks a pending read on shutdown.
      } finally {
        handler.post { if (serial === socket) linkFailed("secure command socket closed") }
      }
    }
  }

  private fun connectGatt(device: BluetoothDevice, name: String?) {
    stopLeScan()
    linkStage = LinkStage.CONNECTING
    selectedDeviceAddress = device.address
    selectedDeviceName = name
    gatt = radio { device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE) }
    if (gatt == null) {
      linkFailed("could not start LE connection")
    } else {
      handler.postDelayed(bringUpTimeout, SETUP_TIMEOUT_MS)
    }
  }

  private val gattCallback = object : BluetoothGattCallback() {
    override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) = fromGatt(g) {
      if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
        linkFailed("GATT disconnected ($status)")
      } else if (newState == BluetoothProfile.STATE_CONNECTED && linkStage == LinkStage.CONNECTING) {
        linkStage = LinkStage.DISCOVERING
        if (radio { g.discoverServices() } != true) linkFailed("service discovery did not start")
      }
    }

    override fun onServicesDiscovered(g: BluetoothGatt, status: Int) = fromGatt(g) {
      if (linkStage != LinkStage.DISCOVERING) return@fromGatt
      if (status == BluetoothGatt.GATT_SUCCESS) discoverGm(g)
      else linkFailed("service discovery failed ($status)")
    }

    override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) = fromGatt(g) {
      if (linkStage != LinkStage.MTU) return@fromGatt
      if (status == BluetoothGatt.GATT_SUCCESS) frameBytes = (mtu - 3).coerceIn(20, GmWire.maxFrameBytes)
      subscribe(g)
    }

    override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) = fromGatt(g) {
      if (linkStage != LinkStage.SUBSCRIBING || descriptor !== cccd) return@fromGatt
      if (status != BluetoothGatt.GATT_SUCCESS) {
        linkFailed("notification subscription failed ($status)")
        return@fromGatt
      }
      cccd = null
      linkStage = LinkStage.HEARTBEAT
      enqueueSystem(GmCommands.heartbeat, GmCommands.heartbeatBody())
    }

    override fun onCharacteristicWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) =
      fromGatt(g) {
        val command = active ?: return@fromGatt
        if (characteristic !== writeCharacteristic || !command.exchange.awaitingGatt) return@fromGatt
        if (status != BluetoothGatt.GATT_SUCCESS) {
          failActiveLink(command, "GATT write failed ($status)")
          return@fromGatt
        }
        command.exchange.writeCompleted()
        advanceWrite(command)
      }

    @Deprecated("Deprecated in API level 33")
    override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
      val value = characteristic.value?.copyOf() ?: return
      receive(g, characteristic, value)
    }

    override fun onCharacteristicChanged(
      g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray,
    ) = receive(g, characteristic, value.copyOf())
  }

  private fun fromGatt(source: BluetoothGatt, action: () -> Unit) {
    handler.post { if (source === gatt) action() }
  }

  private fun discoverGm(g: BluetoothGatt) {
    val services = g.services.filterNot { GmScanFilter.isRejectedService(it.uuid.toString()) }
    // iOS supports the newer pair and falls back to the legacy pair. Do not
    // combine endpoints from different services, or use Nimo's identically numbered UART.
    val endpoints = listOf(0x2021 to 0x2022, 0x2001 to 0x2002).firstNotNullOfOrNull { (tx, rx) ->
      services.firstNotNullOfOrNull { service ->
        val write = service.getCharacteristic(uuid(tx))
        val notify = service.getCharacteristic(uuid(rx))
        if (write != null && notify != null && write.properties and WRITE_FLAGS != 0 &&
          notify.properties and NOTIFY_FLAGS != 0 && notify.getDescriptor(CCCD_UUID) != null
        ) write to notify else null
      }
    }
    if (endpoints == null) {
      linkFailed("GM characteristics unavailable")
      return
    }
    writeCharacteristic = endpoints.first
    notifyCharacteristic = endpoints.second
    linkStage = LinkStage.MTU
    // One GM frame per ATT value. If MTU negotiation cannot start, use the
    // default 20-byte payload rather than using GATT long writes.
    if (radio { g.requestMtu(517) } != true) subscribe(g)
  }

  @Suppress("DEPRECATION")
  private fun subscribe(g: BluetoothGatt) {
    val notify = notifyCharacteristic ?: return
    val descriptor = notify.getDescriptor(CCCD_UUID) ?: return
    val value = if (notify.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0) {
      BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
    } else {
      BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
    }
    linkStage = LinkStage.SUBSCRIBING
    cccd = descriptor
    val started = radio {
      g.setCharacteristicNotification(notify, true) && if (Build.VERSION.SDK_INT >= 33) {
        g.writeDescriptor(descriptor, value) == BluetoothStatusCodes.SUCCESS
      } else {
        descriptor.value = value
        g.writeDescriptor(descriptor)
      }
    } == true
    if (!started) linkFailed("could not subscribe to GM notifications")
  }

  private fun receive(source: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) =
    fromGatt(source) {
      if (characteristic !== notifyCharacteristic || !sessionStarted()) return@fromGatt
      receiveFrames(value)
    }

  private fun receiveFrames(value: ByteArray) {
    val current = active
    if (value.isEmpty()) {
      if (current != null) {
        current.exchange.receive(true, null)
        advanceWrite(current)
      }
      return
    }
    for (message in receiver.ingest(value)) {
      if (!sessionStarted()) break
      if (message.body.isNotEmpty() && message.tlvs.isEmpty()) continue
      if (current != null && active === current && current.event == message.event &&
        current.command.service == message.service && current.command.command == message.command
      ) {
        current.exchange.receive(false, message)
        advanceWrite(current)
      }
      if (sessionStarted()) applyTelemetry(message)
    }
  }

  private fun sessionStarted() = linkStage == LinkStage.HEARTBEAT || linkStage == LinkStage.READY

  private fun enqueueSystem(command: Int, body: ByteArray? = EMPTY) {
    if (body == null || !sessionStarted()) return
    // Even if this setting is in flight, the newer value must be sent next.
    // Queries (empty body) can share the in-flight command.
    if (body.isEmpty() && active?.command?.let { it.service == GmCommands.system && it.command == command } == true) return
    pending[GmCommands.system to command] = Command(GmCommands.system, command, body)
    pump()
  }

  private fun pump() {
    if (!sessionStarted() || active != null) return
    val entry = pending.entries.firstOrNull()
    if (entry != null) {
      val command = entry.value
      pending.remove(entry.key)
      startCommand(command)
      return
    }
    if (linkStage != LinkStage.READY || abandonedRevision == revision) return
    val desired = if (serial != null) desiredHud?.classicPage() else desiredHud
    val open = openHud
    when {
      open != null && open != desired?.service ->
        startCommand(Command(open, 0x02, EMPTY, HudAction.STOP, revision))
      desired == null -> Unit
      open == null -> {
        val body = when {
          serial != null -> GmCommands.classicPageStart()
          desired is MemoMindHudContent.Translation -> GmCommands.translationStart()
          else -> GmCommands.teleprompterStart()
        }
        if (body != null) startCommand(Command(desired.service, 0x01, body, HudAction.OPEN, revision))
      }
      sentRevision != revision -> {
        val delay = displayAfterMs - SystemClock.uptimeMillis()
        if (delay > 0) {
          handler.removeCallbacks(displayPace)
          handler.postDelayed(displayPace, delay)
        } else {
          val body = desired.encode()
          if (body != null) {
            displayAfterMs = SystemClock.uptimeMillis() + DISPLAY_INTERVAL_MS
            startCommand(Command(desired.service, desired.command, body, HudAction.TEXT, revision))
          } else {
            abandonedRevision = revision
          }
        }
      }
    }
  }

  private fun startCommand(command: Command, retried: Boolean = false) {
    val event = events.allocate() ?: return
    val frames = GmWire.frames(event, command.service, command.command, command.body, frameBytes)
    if (frames == null) {
      events.release(event)
      if (command.hudAction != null) abandonedRevision = command.revision
      if (linkStage == LinkStage.HEARTBEAT) linkFailed("heartbeat could not be framed")
      else pump()
      return
    }
    val transfer = GmTransfer(event, command.service, command.command, frames)
    val next = Active(command, event, MemoMindFrameExchange(transfer), retried, frames.size > 1)
    active = next
    writeFrame(next)
  }

  @Suppress("DEPRECATION")
  private fun writeFrame(current: Active) {
    val socket = serial
    if (socket != null) {
      val frame = current.exchange.startFrame() ?: return
      handler.removeCallbacks(commandTimeout)
      handler.postDelayed(commandTimeout, COMMAND_TIMEOUT_MS)
      checkNotNull(serialIo).launch {
        try {
          socket.outputStream.write(frame)
          handler.post {
            if (serial !== socket || current !== active) return@post
            current.exchange.writeCompleted()
            advanceWrite(current)
          }
        } catch (_: IOException) {
          handler.post { if (serial === socket) linkFailed("command socket write failed") }
        }
      }
      return
    }
    val connection = gatt ?: return
    val characteristic = writeCharacteristic ?: return
    val frame = current.exchange.startFrame() ?: return
    val type = if (characteristic.properties and BluetoothGattCharacteristic.PROPERTY_WRITE != 0) {
      BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
    } else {
      BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
    }
    val started = radio {
      if (Build.VERSION.SDK_INT >= 33) {
        connection.writeCharacteristic(characteristic, frame, type) == BluetoothStatusCodes.SUCCESS
      } else {
        characteristic.writeType = type
        characteristic.value = frame
        connection.writeCharacteristic(characteristic)
      }
    } == true
    if (!started) {
      failActiveLink(current, "GATT write did not start")
    } else {
      handler.removeCallbacks(commandTimeout)
      handler.postDelayed(commandTimeout, COMMAND_TIMEOUT_MS)
    }
  }

  private fun advanceWrite(current: Active) {
    if (active !== current || current.exchange.awaitingGatt) return
    when (current.exchange.phase) {
      GmTransfer.Phase.needsWrite -> writeFrame(current)
      GmTransfer.Phase.done -> {
        val status = current.exchange.status
        if (status == GmWire.statusRetry && !current.retried) {
          clearActive()
          startCommand(current.command, retried = true)
        } else {
          finishCommand(current, status == null || status == GmWire.statusSuccess)
        }
      }
      GmTransfer.Phase.failed -> failActiveLink(current, "GM reply arrived before the last fragment")
      else -> Unit
    }
  }

  private fun onCommandTimeout() {
    val current = active ?: return
    if (current.exchange.awaitingGatt || current.fragmented || current.command.hudAction != null ||
      isHeartbeat(current.command)
    ) {
      failActiveLink(current, "GM command timed out")
    } else {
      // Some stock firmwares do not answer individual system settings/queries.
      finishCommand(current, false)
    }
  }

  private fun clearActive() {
    handler.removeCallbacks(commandTimeout)
    active?.let { events.release(it.event) }
    active = null
  }

  private fun isHeartbeat(command: Command) =
    command.service == GmCommands.system && command.command == GmCommands.heartbeat

  private fun finishCommand(current: Active, success: Boolean) {
    val command = current.command
    if (!success && (isHeartbeat(command) || command.hudAction == HudAction.STOP)) {
      failActiveLink(current, "GM session command rejected")
      return
    }
    clearActive()
    if (isHeartbeat(command) && linkStage == LinkStage.HEARTBEAT) {
      publishReady()
      return
    }
    if (success) {
      when (command.hudAction) {
        HudAction.OPEN -> {
          openHud = command.service
          sentRevision = null
        }
        HudAction.STOP -> {
          openHud = null
          sentRevision = null
        }
        HudAction.TEXT -> {
          if (serial != null) {
            // Upload alone leaves the previous caption on the lens. Commit
            // only a current page, and never repaint after clearDisplay().
            if (command.revision == revision) {
              startCommand(Command(command.service, 0x04, GmCommands.classicPageRefresh(), HudAction.REFRESH, revision))
              return
            }
          } else {
            sentRevision = command.revision
          }
        }
        HudAction.REFRESH -> {
          if (sentRevision == null && desiredHud != null) {
            startCommand(Command(command.service, 0x0B, EMPTY, HudAction.RESUME, command.revision))
            return
          }
          sentRevision = command.revision
          Bridge.log("MemoMind: page refresh acknowledged")
        }
        HudAction.RESUME -> {
          sentRevision = command.revision
          Bridge.log("MemoMind: page resumed")
        }
        null -> Unit
      }
    } else if (command.hudAction != null) {
      abandonedRevision = command.revision
    }
    pump()
  }

  private fun failActiveLink(current: Active, reason: String) {
    if (current.command.hudAction != null) {
      val failed = current.command.revision
      if (hudRecoveryRevision == failed) abandonedRevision = failed else hudRecoveryRevision = failed
    }
    linkFailed(reason)
  }

  private fun publishReady() {
    handler.removeCallbacks(bringUpTimeout)
    retries = 0
    linkStage = LinkStage.READY
    connectedName = selectedDeviceName ?: type
    // Promote the address that actually replied, including name-only bond selections.
    DeviceStore.apply("bluetooth", "pending_device_name", connectedName)
    DeviceStore.apply("bluetooth", "pending_device_address", checkNotNull(selectedDeviceAddress))
    DeviceStore.apply("glasses", "connected", true)
    DeviceStore.apply("glasses", "connectionState", ConnTypes.CONNECTED)
    DeviceStore.apply("glasses", "fullyBooted", true)
    Bridge.log("MemoMind: GM link ready")
    handler.postDelayed(keepalive, KEEPALIVE_MS)
    requestVersionInfo()
    getBatteryStatus()
    val brightness = (DeviceStore.get("bluetooth", "brightness") as? Number)?.toInt() ?: 50
    setBrightness(brightness, DeviceStore.get("bluetooth", "auto_brightness") as? Boolean ?: true)
    setHeadUpAngle((DeviceStore.get("bluetooth", "head_up_angle") as? Number)?.toInt() ?: 30)
    pump()
  }

  private fun applyTelemetry(message: GmWire.Inbound) {
    if (message.service != GmCommands.system ||
      message.command !in listOf(GmCommands.deviceInfo, GmCommands.deviceStatus) ||
      (message.status != null && message.status != GmWire.statusSuccess)
    ) return
    val text = message.text ?: return
    val json = try {
      JSONObject(text)
    } catch (_: JSONException) {
      return
    }
    val battery = json.optInt("bat", json.optInt("battery", -1))
    if (battery in 0..100) {
      val charging = json.optBoolean("charging", json.optInt("charging", 0) == 1)
      DeviceStore.apply("glasses", "batteryLevel", battery)
      DeviceStore.apply("glasses", "charging", charging)
      Bridge.sendBatteryStatus(battery, charging)
    }
    val firmware = listOf("fw", "firmware", "version", "ver").firstNotNullOfOrNull {
      (json.opt(it) as? String)?.takeIf(String::isNotEmpty)
    }
    if (firmware != null) DeviceStore.apply("glasses", "firmwareVersion", firmware)
  }

  private fun linkFailed(reason: String) {
    Bridge.log("MemoMind: $reason")
    closeLink()
    val attempt = retries++
    if (selected != null && attempt < MAX_RETRIES) {
      DeviceStore.apply("glasses", "connectionState", ConnTypes.CONNECTING)
      handler.postDelayed(retryLink, 1000L shl attempt)
    } else {
      disconnect()
    }
  }

  private fun closeLink() {
    stopLeScan()
    handler.removeCallbacks(bringUpTimeout)
    handler.removeCallbacks(displayPace)
    handler.removeCallbacks(keepalive)
    handler.removeCallbacks(retryLink)
    clearActive()
    pending.clear()
    receiver.reset()
    events = GmEventIds()
    openHud = null
    sentRevision = null
    displayAfterMs = 0
    frameBytes = 20
    linkStage = LinkStage.IDLE
    val old = gatt
    gatt = null
    val oldSocket = serial
    serial = null
    serialIo?.cancel()
    serialIo = null
    try {
      oldSocket?.close()
    } catch (_: IOException) {
      Bridge.log("MemoMind: command socket close failed")
    }
    writeCharacteristic = null
    notifyCharacteristic = null
    cccd = null
    selectedDeviceAddress = null
    selectedDeviceName = null
    connectedName = ""
    if (old != null) {
      radio { old.disconnect() }
      radio { old.close() }
    }
    DeviceStore.apply("glasses", "connected", false)
    DeviceStore.apply("glasses", "fullyBooted", false)
  }

  private fun endSelection() {
    selected = null
    desiredHud = null
    hudRecoveryRevision = null
    abandonedRevision = null
    retries = 0
    closeLink()
  }

  override fun disconnect() {
    // The manager can replace this SGC as soon as disconnect returns.
    if (Looper.myLooper() != handler.looper) {
      runBlocking { withContext(Dispatchers.Main) { disconnect() } }
      return
    }
    endSelection()
    seen.clear()
    DeviceStore.apply("bluetooth", "searching", false)
    DeviceStore.apply("glasses", "connectionState", ConnTypes.DISCONNECTED)
  }

  override fun cleanup() = disconnect()
  override fun forget() = disconnect() // The host forgets the selection, not the Bluetooth bond.
  override fun getConnectedBluetoothName(): String = connectedName

  override fun ping() = onMain { enqueueSystem(GmCommands.heartbeat, GmCommands.heartbeatBody()) }
  override fun getBatteryStatus() = onMain { enqueueSystem(GmCommands.deviceStatus) }
  override fun requestVersionInfo() = onMain { enqueueSystem(GmCommands.deviceInfo) }

  override fun setBrightness(level: Int, autoMode: Boolean) = onMain {
    if (linkStage != LinkStage.READY) return@onMain
    if (autoMode) pending.remove(GmCommands.system to GmCommands.brightness)
    enqueueSystem(GmCommands.autoBrightness, GmCommands.autoBrightness(autoMode))
    if (!autoMode) enqueueSystem(GmCommands.brightness, GmCommands.brightness(GmLevels.brightness(level)))
  }

  override fun setDashboardPosition(height: Int, depth: Int) = onMain {
    if (linkStage != LinkStage.READY) return@onMain
    enqueueSystem(GmCommands.screenHeight, GmCommands.screenHeight(GmLevels.optic(height)))
    enqueueSystem(GmCommands.opticalDistance, GmCommands.opticalDistance(GmLevels.optic(depth)))
  }

  override fun setHeadUpAngle(angle: Int) = onMain {
    if (linkStage == LinkStage.READY) enqueueSystem(GmCommands.headUpAngle, GmCommands.headUpAngle(GmLevels.angle(angle)))
  }

  private fun setHud(content: MemoMindHudContent?) = onMain {
    if (selected == null) return@onMain
    if (desiredHud != content) {
      desiredHud = content
      revision++
    }
    pump()
  }

  override fun sendText(text: String) = sendTextWall(text)
  override fun sendTextWall(text: String) = setHud(MemoMindHudContent.text(text))
  override fun sendDoubleTextWall(top: String, bottom: String) = setHud(MemoMindHudContent.bilingual(top, bottom))
  override fun clearDisplay() = setHud(null)

  override fun sendPositionedText(text: String, x: Int, y: Int, width: Int, height: Int, borderWidth: Int, borderRadius: Int) =
    sendTextWall(text)

  override fun applySceneFrame(frame: SceneFrame) {
    val bilingual = frame.elements.firstOrNull { it.type == "rich_text" && it.layout == "split_bilingual" }
    if (bilingual != null) {
      sendDoubleTextWall(bilingual.text.orEmpty(), bilingual.secondary.orEmpty())
    } else {
      sendTextWall(frame.elements.flatMap {
        when (it.type) {
          "text" -> listOfNotNull(it.text)
          "rich_text" -> listOfNotNull(it.text, it.upcoming, it.secondary)
          else -> emptyList()
        }
      }.filter(String::isNotEmpty).joinToString("\n"))
    }
  }

  // Stock firmware only displays Web Bridge bitmaps while a plugin is running.
  override fun displayBitmap(base64ImageData: String, x: Int?, y: Int?, width: Int?, height: Int?) = false

  override fun sendPhoneNotification(notification: Map<String, Any>) {
    val title = notification["title"] as? String ?: ""
    val text = notification["body"] as? String ?: notification["text"] as? String ?: ""
    val app = notification["appName"] as? String ?: notification["app"] as? String ?: "Easy2See"
    val pkg = notification["packageName"] as? String ?: "app.easy2see"
    val timestamp = notification["timestampMs"] ?: notification["timestamp"]
    val time = (timestamp as? Number)?.toLong() ?: 0
    val seconds = if (time > 10_000_000_000L) time / 1000 else time
    val id = (notification["id"] as? Number)?.toInt() ?: (
      (title + text).encodeToByteArray().fold(0) { hash, byte -> hash * 33 + (byte.toInt() and 0xFF) } and Int.MAX_VALUE
    )
    val body = GmCommands.notification(id, app, title, text, seconds, pkg) ?: return
    onMain {
      if (linkStage != LinkStage.READY) return@onMain
      // The native HUD only needs the latest waiting notification if the link is busy.
      pending[GmCommands.notification to 0x01] = Command(GmCommands.notification, 0x01, body)
      pump()
    }
  }

  override fun setMicEnabled(enabled: Boolean) {}
  override fun sortMicRanking(list: MutableList<String>) = list
  override fun uploadPhoto(request: PhotoRequest) {}
  override fun startStream(message: MutableMap<String, Any>) {}
  override fun stopStream() {}
  override fun startVideoRecording(requestId: String, save: Boolean, sound: Boolean) {}
  override fun stopVideoRecording(requestId: String) {}
  override fun sendButtonPhotoSettings() {}
  override fun sendButtonVideoRecordingSettings() {}
  override fun sendButtonMaxRecordingTime() {}
  override fun sendCameraFovSetting() {}
  override fun showDashboard() {}
  override fun setSilentMode(enabled: Boolean) {}
  override fun exit() {}
  override fun sendShutdown() {}
  override fun sendReboot() {}
  override fun sendRgbLedControl(
    requestId: String, packageName: String?, action: String, color: String?, onDurationMs: Int, offDurationMs: Int, count: Int,
  ) {}
  override fun dbg1() {}
  override fun dbg2() {}
  override fun requestWifiScan(scanId: String?) {}
  override fun sendWifiCredentials(ssid: String, password: String) {}
  override fun forgetWifiNetwork(ssid: String) {}
  override fun sendHotspotState(enabled: Boolean) {}
  override fun sendUserEmailToGlasses(email: String) {}
  override fun sendIncidentId(incidentId: String, apiBaseUrl: String?) {}
  override fun queryGalleryStatus() {}
  override fun sendGalleryMode() {}

  private fun onMain(action: () -> Unit) {
    if (Looper.myLooper() == handler.looper) action() else handler.post { action() }
  }

  private inline fun <T> radio(permission: String = Manifest.permission.BLUETOOTH_CONNECT, action: () -> T): T? {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
      context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED
    ) return null
    return try {
      action()
    } catch (_: SecurityException) {
      // Bluetooth permissions can be revoked mid-operation. Never log exception messages.
      null
    } catch (_: IllegalStateException) {
      // The adapter can power off between fetching the scanner and using it.
      null
    }
  }

  private companion object {
    val EMPTY = ByteArray(0)
    val COMMAND_SPP = uuid(0x7033)
    val LEGACY_SPP = uuid(0x1101)
    val CCCD_UUID: UUID = uuid(0x2902)
    const val WRITE_FLAGS =
      BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE
    const val NOTIFY_FLAGS =
      BluetoothGattCharacteristic.PROPERTY_NOTIFY or BluetoothGattCharacteristic.PROPERTY_INDICATE
    const val SETUP_TIMEOUT_MS = 15_000L
    const val COMMAND_TIMEOUT_MS = 2_000L
    const val KEEPALIVE_MS = 30_000L
    const val DISPLAY_INTERVAL_MS = 34L
    const val MAX_RETRIES = 3

    fun uuid(short: Int): UUID = UUID.fromString("0000${short.toString(16)}-0000-1000-8000-00805f9b34fb")
  }
}
