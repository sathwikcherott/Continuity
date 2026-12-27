package local.continuity

import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class SharedStorageTest {
    @Test fun onlyVisibleRegularFilesInsideRoot() {
        val base = Files.createTempDirectory("wireless").toFile()
        try {
            val root = base.resolve("root").apply { mkdir() }
            val outside = base.resolve("private").apply { writeText("other") }
            Files.createSymbolicLink(root.resolve("alias").toPath(), outside.toPath())
            root.resolve(".hidden").writeText("")
            val folder = root.resolve("Images").apply { mkdir() }
            val file = folder.resolve("猫.png").apply { writeText("sample") }
            val storage = SharedStorage(root)
            val results = mutableListOf<SharedStorage.Entry>()
            storage.list(emptyList()) { results.addAll(it) }
            assertEquals(listOf(SharedStorage.Entry("Images", true)), results)
            assertEquals(file.canonicalFile, storage.resolve(listOf("Images", "猫.png")))
            for (bad in listOf("..", ".", "/absolute", "a/b", ".hidden", "alias", "a\\b")) {
                assertThrows(IllegalArgumentException::class.java) { storage.resolve(listOf(bad)) }
            }
            assertThrows(IllegalArgumentException::class.java) { storage.resolve(listOf("Android", "data")) }
            assertThrows(IllegalStateException::class.java) {
                storage.list(emptyList(), active = { false }) { fail("Cancelled read") }
            }
            repeat(100) { folder.resolve("item$it").createNewFile() }
            val batches = mutableListOf<Int>()
            storage.list(listOf("Images")) { batches.add(it.size) }
            assertEquals(listOf(32, 32, 32, 5), batches)
        } finally { base.deleteRecursively() }
    }

    @Test fun negotiationAndBounds() {
        assertTrue(Wire.Message("resume", files = true, storage = true).valid())
        assertFalse(Wire.Message("resume", storage = true).valid())
        assertFalse(Wire.Message("storage-request", text = "bad").valid())
        val header = "a".repeat(32) + "\n"
        assertTrue(Wire.Message("storage-request", text = header + "{}").valid())
        assertFalse(Wire.Message("storage-result", text = header + "x".repeat(16001)).valid())
    }
}
