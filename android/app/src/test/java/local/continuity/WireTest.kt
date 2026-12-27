package local.continuity

import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File

class WireTest {
    @Test fun clipboardSettingConflicts() {
        val off = ClipboardSetting(false, 2)
        val on = ClipboardSetting(true, 2)
        assertTrue(off.supersedes(on))
        assertFalse(on.supersedes(off))
        assertFalse(off.supersedes(off))
        assertTrue(ClipboardSetting(true, 3).supersedes(off))
        assertFalse(ClipboardSetting(false, 1).supersedes(on))
    }

    private val fixtures = JsonParser.parseString(
        sequenceOf(File("../../protocol/v1-fixtures.json"), File("../protocol/v1-fixtures.json"))
            .first { it.isFile }.readText()
    ).asJsonObject

    @Test fun sharedFramesRoundTrip() {
        for (objectValue in fixtures.getAsJsonArray("messages")) {
            val message = readPayload(objectValue.toString().toByteArray())
            assertEquals(objectValue.asJsonObject.get("type").asString, message.type)
            assertEquals(message, roundTrip(message))
        }
    }

    @Test fun rejectsInvalidFramesAndPayloads() {
        for (value in fixtures.getAsJsonArray("invalidMessages")) {
            assertThrows(Exception::class.java) { readPayload(value.toString().toByteArray()) }
        }
        for (size in listOf(0, -1, Wire.frameLimit + 1)) {
            val raw = ByteArrayOutputStream().also { DataOutputStream(it).writeInt(size) }
            assertThrows(Exception::class.java) { Wire.read(DataInputStream(ByteArrayInputStream(raw.toByteArray()))) }
        }
        assertThrows(Exception::class.java) { readPayload(byteArrayOf(0xc3.toByte(), 0x28)) }
    }

    @Test fun parsesOnlySupportedOffers() {
        val value = fixtures.get("offer").asString
        val code = requireNotNull(Wire.Offer.parse(value))
        assertEquals(fixtures.get("serviceName").asString, Wire.serviceName(code.pin))
        assertEquals(32, Wire.pinBytes(code.pin).size)
        assertNull(Wire.Offer.parse(value.replace("/1/", "/2/")))
        assertNull(Wire.Offer.parse(value + "?name=mac"))
        assertNull(code.route)
        val direct = requireNotNull(Wire.Offer.parse(value + "/192.168.1.2/50000"))
        assertEquals("192.168.1.2/50000", direct.route?.encode())
        assertEquals(code.pin, direct.pin)
        assertEquals(code.token, direct.token)
        for (invalid in listOf("8.8.8.8/50000", "192.168.1.256/50000", "192.168.1.2/0", "192.168.1.2/65536")) {
            assertNull(Wire.Offer.parse("$value/$invalid"))
        }
    }

    @Test fun enforcesUtf8LimitBeforeEncoding() {
        val message = Wire.Message("text", text = "\u0000".repeat(Wire.textLimit))
        assertEquals(message, roundTrip(message))
        assertFalse(Wire.Message("text", text = "あ".repeat(1366)).valid())
    }

    @Test fun acceptsLargestSignedFileSizeAndRequiresStorageHeadroom() {
        assertTrue(Wire.Message("file-start", fileId = "1234567890abcdef1234567890abcdef",
            text = "archive.bin", fileSize = Long.MAX_VALUE).valid())
        assertTrue(IncomingFile.hasAvailableSpace(5, 1024L * 1024L + 5))
        assertFalse(IncomingFile.hasAvailableSpace(6, 1024L * 1024L + 5))
    }

    @Test fun acceptsChunkedClipboardFrames() {
        val id = "0123456789abcdef0123456789abcdef"
        val start = Wire.Message("clipboard-start", fileId = id)
        val chunkBytes = "Long clipboard payload ".repeat(400).toByteArray(Charsets.UTF_8).copyOf(Wire.chunkLimit)
        val chunk = Wire.Message("clipboard-chunk", fileId = id, text = java.util.Base64.getEncoder().encodeToString(chunkBytes))
        val end = Wire.Message("clipboard-end", fileId = id)
        assertEquals(start, roundTrip(start))
        assertEquals(chunk, roundTrip(chunk))
        assertEquals(end, roundTrip(end))
    }

    private fun readPayload(bytes: ByteArray): Wire.Message {
        val framed = ByteArrayOutputStream().also {
            DataOutputStream(it).apply { writeInt(bytes.size); write(bytes) }
        }
        return Wire.read(DataInputStream(ByteArrayInputStream(framed.toByteArray())))
    }

    private fun roundTrip(message: Wire.Message): Wire.Message {
        val output = ByteArrayOutputStream()
        Wire.write(DataOutputStream(output), message)
        return Wire.read(DataInputStream(ByteArrayInputStream(output.toByteArray())))
    }
}
