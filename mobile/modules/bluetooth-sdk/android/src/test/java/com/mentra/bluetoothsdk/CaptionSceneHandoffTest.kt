package com.mentra.bluetoothsdk

import com.mentra.bluetoothsdk.sgcs.SGCManager
import com.mentra.bluetoothsdk.sgcs.SceneElement
import com.mentra.bluetoothsdk.sgcs.SceneFrame
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class CaptionSceneHandoffTest {
    @Test fun sceneParserPreservesCaptionFieldsAndPlainTextNulls() {
        Bridge.initialize(RuntimeEnvironment.getApplication())
        val manager = DeviceManager(initializeHardware = false)
        try {
            val box = mapOf("x" to 88, "y" to 44, "w" to 400, "h" to 200)
            val caption = mapOf("id" to "caption", "type" to "rich_text", "box" to box,
                "text" to "current", "spokenChars" to 3, "upcoming" to "next", "secondary" to "heard",
                "style" to mapOf("layout" to "split_bilingual", "dimLevel" to 9, "fontSize" to 28))
            val plain = mapOf("id" to "plain", "type" to "text", "box" to box, "text" to "plain")
            val parse = DeviceManager::class.java.getDeclaredMethod("parseSceneFrame", Map::class.java)
                .apply { isAccessible = true }

            val frame = parse.invoke(manager, mapOf("elements" to listOf(caption, plain))) as SceneFrame

            assertEquals(listOf(3, "next", "heard", "split_bilingual", 9, 28), fields(frame.elements[0]))
            assertEquals(List(6) { null }, fields(frame.elements[1]))
        } finally { manager.cleanup() }
    }

    @Test fun defaultGlassesDegradeInlineAndBilingualCaptionsToPlainText() {
        val device = CaptionRecordingSGC()
        val element = SceneElement("caption", "rich_text", 88, 44, 400, 200, "current",
            null, 3, 4, "created", "", upcoming = "next", secondary = "heard")

        for ((layout, expected) in listOf(null to "current\nnext", "split_bilingual" to "heard\ncurrent")) {
            device.applySceneFrame(SceneFrame("app", 1, false, listOf(element.copy(layout = layout)), emptyList()))
            assertEquals(expected, device.text)
            assertEquals(listOf(88, 44, 400, 200, 0, 0), device.box)
        }
    }

    private fun fields(el: SceneElement) =
        listOf(el.spokenChars, el.upcoming, el.secondary, el.layout, el.dimLevel, el.fontSize)
}

private class CaptionRecordingSGC : SGCManager() {
    var text = ""
    var box = emptyList<Int>()
    override fun drawLayoutText(text: String, x: Int, y: Int, width: Int, height: Int,
        borderWidth: Int, borderRadius: Int, elementId: String, layoutId: String?) {
        this.text = text
        box = listOf(x, y, width, height, borderWidth, borderRadius)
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
    override fun setBrightness(level: Int, autoMode: Boolean) {}
    override fun clearDisplay() {}
    override fun sendText(text: String) {}
    override fun sendTextWall(text: String) {}
    override fun sendDoubleTextWall(top: String, bottom: String) {}
    override fun displayBitmap(base64ImageData: String, x: Int?, y: Int?, width: Int?, height: Int?) = false
    override fun showDashboard() {}
    override fun setDashboardPosition(height: Int, depth: Int) {}
    override fun setHeadUpAngle(angle: Int) {}
    override fun getBatteryStatus() {}
    override fun setSilentMode(enabled: Boolean) {}
    override fun exit() {}
    override fun sendShutdown() {}
    override fun sendReboot() {}
    override fun sendRgbLedControl(requestId: String, packageName: String?, action: String,
        color: String?, onDurationMs: Int, offDurationMs: Int, count: Int) {}
    override fun disconnect() {}
    override fun forget() {}
    override fun findCompatibleDevices() {}
    override fun stopScan() {}
    override fun connectById(id: String) {}
    override fun getConnectedBluetoothName() = ""
    override fun cleanup() {}
    override fun ping() {}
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
    override fun requestVersionInfo() {}
}
