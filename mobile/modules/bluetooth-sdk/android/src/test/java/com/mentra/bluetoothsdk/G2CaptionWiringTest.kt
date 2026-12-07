package com.mentra.bluetoothsdk

import android.os.Looper
import com.mentra.bluetoothsdk.sgcs.G2
import com.mentra.bluetoothsdk.sgcs.SceneElement
import com.mentra.bluetoothsdk.sgcs.SceneFrame
import com.mentra.bluetoothsdk.sgcs.g2CaptionRenderDelayMs
import com.mentra.bluetoothsdk.utils.G2TwoToneCaptionRenderer
import kotlinx.coroutines.Job
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@LooperMode(LooperMode.Mode.PAUSED)
class G2CaptionWiringTest {
    private fun caption() = SceneElement("caption", "rich_text", 88, 44, 400, 200,
        "Hello \uD83D\uDE00", null, 0, 0, "created", "", spokenChars = 3)

    @Test fun richCaptionProducesFourFirmwareSizedFourBitBmps() {
        Bridge.initialize(RuntimeEnvironment.getApplication())
        val driver = G2()
        try {
            driver.applySceneFrame(SceneFrame("app", 1, false, listOf(caption()), emptyList()))
            shadowOf(Looper.getMainLooper()).idle()

            val tiles = images(driver)
            assertEquals(4, tiles.size)
            assertEquals(listOf(88 to 44, 288 to 44, 88 to 144, 288 to 144),
                tiles.map { intField(it, "x") to intField(it, "y") })
            for (tile in tiles) {
                val bmp = bytes(tile)
                assertEquals("BM", String(bmp.copyOfRange(0, 2), Charsets.US_ASCII))
                val header = ByteBuffer.wrap(bmp).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(200, header.getInt(18))
                assertEquals(100, header.getInt(22))
                assertEquals(4, header.getShort(28).toInt())
            }
        } finally { driver.cleanup() }
    }

    @Test fun spokenOffsetBeyondUtf16LengthRendersAsCompletedCaption() {
        Bridge.initialize(RuntimeEnvironment.getApplication())
        val driver = G2()
        try {
            val el = caption()
            driver.applySceneFrame(SceneFrame("app", 1, false,
                listOf(el.copy(spokenChars = el.text.orEmpty().length)), emptyList()))
            shadowOf(Looper.getMainLooper()).idle()
            val completed = images(driver).map { bytes(it).copyOf() }
            assertTrue(completed.any { bmp -> bmp.drop(118).any { it != 0.toByte() } })

            driver.applySceneFrame(SceneFrame("app", 2, false,
                listOf(el.copy(spokenChars = Int.MAX_VALUE, change = "updated")), emptyList()))
            shadowOf(Looper.getMainLooper()).idle()

            assertEquals(4, images(driver).size)
            images(driver).forEachIndexed { i, tile -> assertArrayEquals(completed[i], bytes(tile)) }
        } finally { driver.cleanup() }
    }

    @Test fun tibetanPlainTextUsesTilesAndLatinReturnsToFirmwareText() {
        Bridge.initialize(RuntimeEnvironment.getApplication())
        val driver = G2()
        try {
            val el = caption().copy(type = "text", text = "\u0F56\u0F7C\u0F51")
            driver.applySceneFrame(SceneFrame("app", 1, false, listOf(el), emptyList()))
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(4, images(driver).size)
            driver.applySceneFrame(SceneFrame("app", 2, false,
                listOf(el.copy(text = "Latin", change = "updated")), emptyList()))
            shadowOf(Looper.getMainLooper()).idle()
            assertTrue(images(driver).all { bytes(it).isEmpty() })
            val texts = G2::class.java.getDeclaredField("textContainers").apply { isAccessible = true }
                .get(driver) as List<*>
            assertEquals(1, texts.size)
        } finally { driver.cleanup() }
    }

    @Test fun cadenceMatchesSwiftStructuralContextAndInlineEndpoints() {
        val input = G2TwoToneCaptionRenderer.Input("hello", 2)
        assertEquals(0L, g2CaptionRenderDelayMs(input, 20, true, true, false)) // created/replay
        assertEquals(0L, g2CaptionRenderDelayMs(input, 20, false, false, false)) // missing tiles
        assertEquals(0L, g2CaptionRenderDelayMs(input, 20, false, true, true)) // context change
        assertEquals(200L, g2CaptionRenderDelayMs(input, 20, false, true, false))
        assertEquals(1L, g2CaptionRenderDelayMs(input, 219, false, true, false))
        assertEquals(0L, g2CaptionRenderDelayMs(input, 220, false, true, false))
        assertEquals(0L, g2CaptionRenderDelayMs(input, 221, false, true, false))
        for (spoken in listOf(0, 5, 500)) {
            val endpoint = G2TwoToneCaptionRenderer.Input("hello", spoken)
            assertEquals(0L, g2CaptionRenderDelayMs(endpoint, 20, false, true, false))
            val split = G2TwoToneCaptionRenderer.Input("hello", spoken,
                layout = G2TwoToneCaptionRenderer.LayoutMode.SPLIT_BILINGUAL)
            assertEquals(200L, g2CaptionRenderDelayMs(split, 20, false, true, false))
        }
    }

    @Test fun newerPartialsReplaceOneTrailingRenderAndCompletionCancelsIt() {
        Bridge.initialize(RuntimeEnvironment.getApplication())
        val driver = G2()
        try {
            fun send(element: SceneElement) {
                driver.applySceneFrame(SceneFrame("app", 1, false, listOf(element), emptyList()))
                shadowOf(Looper.getMainLooper()).idle()
            }
            send(caption())
            send(caption().copy(spokenChars = 4, change = "updated"))
            val first = pending(driver)
            assertTrue(first?.isActive == true)
            send(caption().copy(spokenChars = 5, change = "updated"))
            val second = pending(driver)
            assertTrue(first?.isCancelled == true)
            assertTrue(second?.isActive == true)
            assertNotSame(first, second)
            send(caption().copy(spokenChars = Int.MAX_VALUE, change = "updated"))
            assertTrue(second?.isCancelled == true)
            assertNull(pending(driver))
        } finally { driver.cleanup() }
    }

    @Test fun sceneAndConnectionLifecycleCancelPendingCaptionWork() {
        Bridge.initialize(RuntimeEnvironment.getApplication())
        val actions: List<(G2) -> Unit> = listOf(
            { it.clearDisplay() }, { it.removeLayoutElement("caption", "app") },
            { it.onSceneReplay("app") }, { it.showDashboard() }, { it.disconnect() },
            { it.clearSceneElements(listOf("caption")) },
            { it.applySceneFrame(SceneFrame("app", 2, false, emptyList(), emptyList())) }
        )
        for (action in actions) {
            val driver = G2()
            try {
                driver.applySceneFrame(SceneFrame("app", 1, false, listOf(caption()), emptyList()))
                shadowOf(Looper.getMainLooper()).idle()
                driver.applySceneFrame(SceneFrame("app", 2, false,
                    listOf(caption().copy(spokenChars = 4, change = "updated")), emptyList()))
                shadowOf(Looper.getMainLooper()).idle()
                val job = pending(driver)
                assertTrue(job?.isActive == true)
                action(driver)
                shadowOf(Looper.getMainLooper()).idle()
                assertTrue(job?.isCancelled == true)
                assertNull(pending(driver))
            } finally { driver.cleanup() }
        }
    }

    private fun pending(driver: G2) =
        G2::class.java.getDeclaredField("richTextCoalesceJob").apply { isAccessible = true }.get(driver) as Job?

    private fun images(driver: G2): List<Any> {
        val field = G2::class.java.getDeclaredField("imageContainers").apply { isAccessible = true }
        return (field.get(driver) as List<*>).filterNotNull()
    }
    private fun bytes(tile: Any) =
        tile.javaClass.getDeclaredField("bmpData").apply { isAccessible = true }.get(tile) as ByteArray
    private fun intField(tile: Any, name: String) =
        tile.javaClass.getDeclaredField(name).apply { isAccessible = true }.getInt(tile)
}
