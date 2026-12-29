package com.costorah.phone

import com.costorah.phone.data.Challenges
import com.costorah.phone.data.CloudApi
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class ChallengesTest {
    @Test
    fun approvalChallengeMatchesTheLaptop() {
        val hash = Challenges.approval("device-a", "req-b", "aa".repeat(32), "approve")
        assertEquals("19d5261584dd7614573ae481da1d75087b68088009d1f6ac6bfe44514250746e", hash.toHex())
    }

    @Test
    fun undoChallengeSortsOffers() {
        val a = Challenges.undo("device-a", 1_700_000_000, listOf("offer2", "offer1"))
        val b = Challenges.undo("device-a", 1_700_000_000, listOf("offer1", "offer2"))
        assertArrayEquals(a, b)
        assertEquals("ab539bfce6abeaeab82e38e111547c18e9353c5ab7aac3e3ac05bb90dba2678c", a.toHex())
    }

    @Test
    fun killOffChallengeMatchesTheLaptop() {
        val hash = Challenges.killOff("acc_1", 2)
        assertEquals("9271b7faa346298ca4dcb04d05e4af01165a5e365305d2f9b0e9bf2a4d2543df", hash.toHex())
    }

    @Test
    fun originIsNormalized() {
        assertEquals("https://app.costorah.com", CloudApi.normalizeOrigin("https://app.costorah.com/"))
        assertEquals("http://127.0.0.1:8787", CloudApi.normalizeOrigin("http://127.0.0.1:8787"))
    }

    private fun ByteArray.toHex() = joinToString("") { "%02x".format(it) }
}
