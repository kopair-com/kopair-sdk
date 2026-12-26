package com.kopair.sdk

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

private class Memory : Store {
    var value: String? = null
    override fun read() = value
    override fun write(value: String) { this.value = value }
}

class KopairTest {
    private val key = "c504df30-a2a7-40ed-942d-97c35fb4617f"
    private val storage = Memory()
    private var time = 1000L
    private val sent = mutableListOf<Pair<String, JSONObject>>()

    private fun client() = Kopair(key, storage, { time }, autoRefresh = false) { k, action, body ->
        assertEquals(key, k)
        sent += action to body
        when (action) {
            "decide" -> if (body.getString("experiment") == "absent")
                JSONObject("""{"variant":null,"decision_id":null}""")
            else JSONObject("""{"variant":"B","decision_id":"signed"}""")
            else -> JSONObject("""{"accepted":1,"rejected":0,"conversions":0}""")
        }
    }

    @Test fun publishableKeyCompatibility() {
        Kopair("kp_test_" + key, storage, { time }, autoRefresh = false) { _, _, _ -> JSONObject() }
        Kopair("kp_mobile_" + "a".repeat(64), storage, { time }, autoRefresh = false) { _, _, _ -> JSONObject() }
        for (bad in listOf("kp_live_" + "b".repeat(48), key + "x", "kp_mobile_bad", "")) {
            assertThrows(IllegalArgumentException::class.java) {
                Kopair(bad, storage, { time }, autoRefresh = false) { _, _, _ -> JSONObject() }
            }
        }
    }

    @Test fun siteIdentityEventsAndExpiry() = runBlocking {
        val kp = client()
        val guest = kp.visitorId
        val first = kp.sessionId
        time += 1_800_000
        val current = kp.getContext()
        assertNotEquals(first, current.sessionId)
        assertEquals(guest, current.visitorId)
        kp.identify("user_123")
        assertEquals(current.sessionId, sent.single().second.getString("session_id"))
        assertEquals(VisitorContext("user_123", current.sessionId), kp.getContext())
        assertEquals("identify", sent.single().first)
        assertEquals(guest, sent.single().second.getString("anonymous_id"))
        kp.setSession("s_1")
        time += 3_600_000
        val restored = client()
        assertEquals("user_123", restored.visitorId)
        assertEquals("s_1", restored.sessionId)
        val receipt = restored.track("checkout_started", eventId = "checkout_42")
        assertEquals(1, receipt.accepted)
        assertEquals("track", sent.last().first)
        val payload = sent.last().second
        assertEquals("user_123", payload.getString("visitor_id"))
        assertEquals("s_1", payload.getString("session_id"))
        assertEquals("checkout_42", payload.getString("event_id"))
        assertFalse(payload.has("experiment"))
        restored.setSession(null)
        assertNotEquals("s_1", restored.sessionId)
        restored.identify("user_2")
        assertEquals(2, sent.size)
        restored.reset()
        assertNotEquals("user_2", restored.visitorId)
    }

    @Test fun confirmedDisplayAndFallback() = runBlocking {
        val kp = client()
        assertNull(kp.getVariantRemote("absent"))
        val choice = checkNotNull(kp.getVariantRemote("checkout", "/checkout", "B", mapOf("language" to "en")))
        assertEquals("B", choice.variant)
        assertEquals(2, sent.size)
        assertEquals("en", sent.last().second.getJSONObject("context").getString("language"))
        kp.exposure(choice)
        assertEquals("exposure", sent.last().first)
        assertEquals("signed", sent.last().second.getString("decision_id"))
        kp.reset()
        assertTrue(runCatching { kp.exposure(choice) }.exceptionOrNull() is IllegalArgumentException)
    }

    @Test fun signInUsesCurrentVisitor() = runBlocking {
        val fixture = java.io.File("../tests/config.json").readText()
        storage.value = JSONObject().put("visitor","de65f47a-0c5c-974f-d0e1-70029a2cfced").toString()
        val kp = Kopair(key, storage, { time }, autoRefresh = false) { _, action, body ->
            when (action) {
                "config" -> JSONObject(fixture)
                "decide" -> {
                    assertEquals(setOf("visitor_id","experiment","path","context"),body.keys().asSequence().toSet())
                    assertEquals("a",body.getString("visitor_id"))
                    JSONObject("""{"variant":"A","decision_id":"signed"}""")
                }
                else -> JSONObject("""{"accepted":1,"rejected":0}""")
            }
        }
        kp.refreshLocal()
        fun choice() = kp.getVariant("checkout","/pay",context=mapOf("country" to "DE"))!!
        assertEquals("B",choice().variant)
        kp.exposure(choice())
        kp.identify("a")
        assertEquals("A",choice().variant)
        assertEquals("A",kp.getVariantRemote("checkout","/pay",context=mapOf("country" to "DE"))?.variant)
        kp.reset()
        kp.setVisitor("a")
        assertEquals("A",choice().variant)
        kp.stopLocal()
    }

    @Test fun localConfiguration() = runBlocking {
        val fixture = java.io.File("../tests/config.json").readText()
        var calls = 0
        val kp = Kopair(key, storage, { time }, refreshInterval = 0) { _, action, body ->
            assertEquals(0,body.length())
            assertEquals("config", action)
            calls++
            JSONObject(fixture)
        }
        assertTrue(kp.ready())
        kp.setVisitor("user_123")
        val de = mapOf("country" to "DE")
        repeat(100) {
            val d = kp.getVariant("checkout","/pay", context = de)!!
            assertEquals("B",d.variant)
            assertTrue(d.decisionId.contains("de65f47a-0c5c-974f-d0e1-70029a2cfced"))
        }
        assertEquals(1,calls)
        assertNull(kp.getVariant("checkout","/pay"))
        kp.setVisitor("a")
        assertEquals("A",kp.getVariant("checkout","/pay", context = mapOf("viewport" to "mobile","language" to "ru"))?.variant)
        time += 900_000
        assertNull(kp.getVariant("checkout","/pay", context = de))
        kp.refreshLocal()
        assertNotNull(kp.getVariant("checkout","/pay", context = de))
        kp.stopLocal()
        assertNull(kp.getVariant("checkout","/pay", context = de))
    }

    @Test fun invalidInputAndResponses() = runBlocking {
        assertThrows(IllegalArgumentException::class.java) {
            Kopair("kp_secret_" + "a".repeat(64), storage, { time }, autoRefresh = false) { _, _, _ -> JSONObject() }
        }
        assertThrows(IllegalArgumentException::class.java) {
            Kopair(key, storage, { time }, refreshInterval = -1) { _, _, _ -> JSONObject() }
        }
        assertTrue(runCatching { client().identify("person@example.org") }.isFailure)
        val malformed = Kopair(key, storage, { time }, autoRefresh = false) { _, _, _ -> JSONObject() }
        assertTrue(runCatching { malformed.getVariantRemote("bad") }.exceptionOrNull() is KopairException)
        val denied = Kopair(key, storage, { time }, autoRefresh = false) { _, _, _ -> throw KopairException(403, "server_only") }
        assertEquals(403, (runCatching { denied.track("purchase") }.exceptionOrNull() as KopairException).status)
    }
}
