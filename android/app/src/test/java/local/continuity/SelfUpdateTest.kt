package local.continuity

import org.junit.Assert.*
import org.junit.Test

class SelfUpdateTest {
    private val installed = UpdateIdentity("local.continuity", 9L, setOf("original"))

    @Test fun onlyNewerSamePackageAndSigner() {
        val next = installed.copy(version = 10L)
        assertTrue(installed.accepts(next))
        assertFalse(installed.accepts(installed))
        assertFalse(installed.accepts(next.copy(version = 8L)))
        assertFalse(installed.accepts(next.copy(name = "local.other")))
        assertFalse(installed.accepts(next.copy(signers = setOf("other"))))
        assertFalse(installed.accepts(next.copy(signers = setOf("original", "other"))))
        assertFalse(installed.copy(signers = emptySet()).accepts(next.copy(signers = emptySet())))
    }
}
