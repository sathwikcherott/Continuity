package local.continuity

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.security.MessageDigest

class IncomingFileTest {
    @get:Rule val scratch = TemporaryFolder()

    @Test fun incompleteAndInvalidDownloadsNeverPublish() {
        val staging = scratch.newFolder("staging")
        val destination = scratch.newFolder("destination")
        val source = byteArrayOf(42, 17, 9)
        val digest = Wire.hex(MessageDigest.getInstance("SHA-256").digest(source))
        val target = destination.resolve("sample.png")
        file(staging, target).use { it.append(source) }
        assertTrue(staging.list().orEmpty().isEmpty())
        assertFalse(target.exists())
        file(staging, target, total = 4).use {
            it.append(source)
            assertFalse(it.complete(digest))
        }
        assertTrue(staging.list().orEmpty().isEmpty())
        assertFalse(target.exists())
        file(staging, target).use {
            it.append(source)
            assertFalse(it.complete("0".repeat(64)))
        }
        assertTrue(staging.list().orEmpty().isEmpty())
        assertFalse(target.exists())
        file(staging, target).use {
            it.append(source.copyOfRange(0, 1))
            it.append(source.copyOfRange(1, source.size))
            assertTrue(it.complete(digest))
        }
        assertTrue(staging.list().orEmpty().isEmpty())
        assertArrayEquals(source, target.readBytes())
    }

    @Test fun streamsLargeBinaryDownload() {
        val staging = scratch.newFolder("staging")
        val target = scratch.newFolder("destination").resolve("large.bin")
        val chunk = ByteArray(Wire.binaryChunkLimit) { (it % 251).toByte() }
        val encoded = ByteArrayOutputStream().also {
            Wire.writeBinaryChunk(DataOutputStream(it), chunk, chunk.size)
        }
        val input = DataInputStream(ByteArrayInputStream(encoded.toByteArray()))
        val decoded = Wire.readBinaryChunk(input, input.readInt())
        assertArrayEquals(chunk, decoded)
        val length = if (System.getenv("CONTINUITY_TEST_4GIB") == "1") 4L * 1024 * 1024 * 1024 else 32L * 1024 * 1024
        val repetitions = (length / chunk.size).toInt()
        val hash = MessageDigest.getInstance("SHA-256")
        file(staging, target, length).use { pending ->
            repeat(repetitions) {
                pending.append(decoded)
                hash.update(chunk)
            }
            assertTrue(pending.complete(Wire.hex(hash.digest())))
        }
        assertEquals(length, target.length())
        assertTrue(staging.list().orEmpty().isEmpty())
    }

    @Test fun failedStorageWriteDiscardsPendingFile() {
        val staging = scratch.newFolder("staging")
        val partial = File.createTempFile("incoming-", ".part", staging)
        val target = staging.resolve("received.bin")
        val output = object : OutputStream() {
            private val file = partial.outputStream()

            override fun write(byte: Int) {
                file.write(byte)
                throw IOException("No space left on device")
            }

            override fun close() = file.close()
        }

        assertThrows(IOException::class.java) {
            IncomingFile("id", target.name, 3L, Wire.fileLimit, IncomingFile.Destination(
                output,
                publish = { check(partial.renameTo(target)) },
                discard = { check(partial.delete()) }
            )).use { it.append(byteArrayOf(42, 17, 9)) }
        }
        assertTrue(staging.list().orEmpty().isEmpty())
    }

    private fun file(staging: File, target: File, total: Long? = null): IncomingFile {
        val partial = File.createTempFile("incoming-", ".part", staging)
        return IncomingFile("id", target.name, total, Wire.fileLimit, IncomingFile.Destination(
            partial.outputStream().buffered(),
            publish = { check(partial.renameTo(target)) },
            discard = { partial.delete() }
        ))
    }
}
