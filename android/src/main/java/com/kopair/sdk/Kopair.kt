package com.kopair.sdk

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

class KopairException(val status: Int, val code: String) : IOException("kopair: $code ($status)")

data class VisitorContext(val visitorId: String, val sessionId: String)

class Decision internal constructor(
    val variant: String,
    val decisionId: String,
    internal val visitor: String,
    internal val owner: Kopair
)

data class Receipt(val accepted: Int, val conversions: Int = 0)

internal interface Store {
    fun read(): String?
    fun write(value: String)
}

private class AppStore(private val preferences: SharedPreferences) : Store {
    override fun read() = preferences.getString("identity", null)
    override fun write(value: String) { preferences.edit().putString("identity", value).apply() }
}

private val opaqueId = Regex("[a-zA-Z0-9_.:-]{1,128}")
private val eventName = Regex("[a-zA-Z][a-zA-Z0-9_.:-]{0,79}")
private val experimentKey = Regex("[a-z][a-z0-9_-]{0,63}")
private const val IDLE_MS = 30 * 60 * 1000L
private fun uuid() = UUID.randomUUID().toString()
private fun validateKey(key: String): String {
    require(Regex("(kp_test_)?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}").matches(key) ||
        Regex("kp_mobile_[a-f0-9]{64}").matches(key)) { "Expected the site's kopair publishable key" }
    return key
}

/** Share one instance per app and site. Call stopLocal when finished. */
class Kopair internal constructor(
    private val key: String,
    private val storage: Store,
    private val now: () -> Long,
    autoRefresh: Boolean = true,
    private val refreshInterval: Int = 60,
    private val post: suspend (String, String, JSONObject) -> JSONObject
) {
    /** Pass the public UUID from the website tag. */
    @JvmOverloads constructor(context: Context, publishableKey: String, autoRefresh: Boolean = true, refreshInterval: Int = 60) : this(
        validateKey(publishableKey),
        AppStore(context.applicationContext.getSharedPreferences("kopair_$publishableKey", Context.MODE_PRIVATE)),
        System::currentTimeMillis, autoRefresh, refreshInterval, ::sendRequest
    )

    private val state = runCatching { JSONObject(storage.read() ?: "{}") }.getOrElse { JSONObject() }
    init {
        validateKey(key)
        require(refreshInterval in 0..2_147_483) { "Invalid refreshInterval in seconds" }
        if (state.remove("units") != null) storage.write(state.toString())
        if (!state.optString("visitor").matches(opaqueId)) reset()
    }

    val visitorId: String @Synchronized get() = state.getString("visitor")
    val sessionId: String @Synchronized get() {
        val timestamp = now()
        if (!state.optString("session").matches(opaqueId) ||
            (!state.optBoolean("manual") && timestamp - state.optLong("last") !in 0 until IDLE_MS)) {
            state.put("session", uuid()).put("manual", false)
        }
        state.put("last", timestamp)
        storage.write(state.toString())
        return state.getString("session")
    }

    /** Snapshot for forwarding an exact visit to your backend, if needed. */
    @Synchronized fun getContext() = VisitorContext(visitorId, sessionId)

    @Synchronized fun setSession(id: String?) {
        require(id == null || id.matches(opaqueId))
        state.put("session", id ?: uuid()).put("manual", id != null).put("last", now())
        storage.write(state.toString())
    }

    @Synchronized fun reset() {
        state.put("visitor", uuid()).put("identified", false)
        setSession(null)
    }

    /** Set a known visitor without linking the previous account. */
    @Synchronized fun setVisitor(id: String) {
        require(id.matches(opaqueId))
        if (id != visitorId) setSession(null)
        state.put("visitor", id).put("identified", true)
        storage.write(state.toString())
    }

    /** Link the anonymous visitor at login. A switch between accounts starts a fresh session. */
    suspend fun identify(id: String) {
        require(id.matches(opaqueId))
        val before = synchronized(this) {
            if (id == visitorId || state.optBoolean("identified")) {
                setVisitor(id)
                return
            }
            getContext()
        }
        receipt(post(key, "identify", JSONObject().put("visitor_id", id)
            .put("anonymous_id", before.visitorId).put("session_id", before.sessionId)))
        synchronized(this) {
            check(visitorId == before.visitorId) { "Visitor changed while signing in" }
            state.put("visitor", id).put("identified", true)
            storage.write(state.toString())
        }
    }

    private var snapshot: Snapshot? = null
    private var polling: Job? = null
    private var revision = 0L

    private var firstLoad: CompletableDeferred<Unit>? = null

    init {
        if (autoRefresh) beginPolling()
    }

    @Synchronized private fun beginPolling() {
        if (firstLoad != null) return
        val started = CompletableDeferred<Unit>()
        firstLoad = started
        polling = CoroutineScope(Dispatchers.IO).launch {
            while (true) {
                try { refreshLocal() }
                catch (e: CancellationException) { throw e }
                catch (_: Exception) { /* Keep the previous snapshot until expiry. */ }
                finally { started.complete(Unit) }
                if (refreshInterval == 0) break
                delay(refreshInterval * 1000L)
            }
        }
    }

    suspend fun ready(): Boolean {
        synchronized(this) { if (snapshot == null) firstLoad else null }?.await()
        return synchronized(this) { snapshot?.fresh(now()) == true }
    }

    /** Resume automatic refresh after stopLocal(). */
    suspend fun startLocal() {
        beginPolling()
        ready()
    }

    suspend fun refreshLocal() {
        val job = kotlin.coroutines.coroutineContext[Job]
        val request = synchronized(this) {
            if (job?.isCancelled == true) return
            ++revision
        }
        val loaded = now()
        try {
            val next = Snapshot(loaded, post(key, "config", JSONObject()))
            synchronized(this) { if (request == revision) snapshot = next }
        } catch (e: KopairException) {
            synchronized(this) {
                if (request == revision && e.status in listOf(401,403,404)) snapshot = null
            }
            throw e
        }
    }

    @Synchronized fun stopLocal() {
        revision++
        firstLoad?.complete(Unit)
        firstLoad = null
        polling?.cancel()
        polling = null
        snapshot = null
    }

    @Synchronized fun getVariant(experiment: String, path: String = "/", variant: String? = null,
                                  context: Map<String,String> = emptyMap()): Decision? =
        snapshot?.decide(this, now(), experiment, visitorId, path, variant, context)

    suspend fun getVariantRemote(
        experiment: String,
        path: String = "/",
        variant: String? = null,
        context: Map<String, String> = emptyMap()
    ): Decision? {
        require(experiment.matches(experimentKey) && (variant == null || variant.matches(Regex("[A-H]"))))
        val owner = visitorId
        val payload = JSONObject().put("visitor_id", owner).put("experiment", experiment)
            .put("path", path).put("context", JSONObject(context))
        if (variant != null) payload.put("variant", variant)
        val response = post(key, "decide", payload)
        if (owner != visitorId) return null
        if (response.has("variant") && response.has("decision_id") &&
            response.isNull("variant") && response.isNull("decision_id")) return null
        val letter = response.opt("variant") as? String
        val token = response.opt("decision_id") as? String
        if (letter == null || !letter.matches(Regex("[A-H]")) || token.isNullOrBlank()) invalidResponse()
        return Decision(letter, token, owner, this)
    }

    /** Only confirm after this visitor actually sees the variant, including A. */
    suspend fun exposure(decision: Decision): Receipt {
        require(decision.owner === this && decision.visitor == visitorId) { "Stale decision" }
        return receipt(post(key, "exposure", JSONObject().put("decision_id", decision.decisionId)))
    }

    suspend fun track(event: String, eventId: String = uuid(), experiment: String? = null): Receipt {
        require(event.matches(eventName) && eventId.matches(opaqueId))
        require(experiment == null || experiment.matches(experimentKey))
        val payload = synchronized(this) {
            JSONObject().put("visitor_id", visitorId).put("session_id", sessionId)
                .put("event", event).put("event_id", eventId)
        }
        if (experiment != null) payload.put("experiment", experiment)
        return receipt(post(key, "track", payload))
    }

    private fun receipt(response: JSONObject): Receipt {
        val accepted = response.opt("accepted") as? Int ?: invalidResponse()
        val conversions = if (response.has("conversions")) response.opt("conversions") as? Int ?: invalidResponse() else 0
        if (accepted < 0 || conversions < 0 || response.opt("rejected") != 0) invalidResponse()
        return Receipt(accepted, conversions)
    }
}

private fun invalidResponse(): Nothing = throw KopairException(200, "invalid_response")

private suspend fun sendRequest(key: String, action: String, body: JSONObject): JSONObject =
    withContext(Dispatchers.IO) {
        val conn = URL("https://kopair.com/api/v1/mobile/android/$action").openConnection() as HttpURLConnection
        try {
            conn.instanceFollowRedirects = false
            conn.connectTimeout = 3000
            conn.readTimeout = 5000
            conn.useCaches = false
            conn.requestMethod = "POST"
            conn.doOutput = true
            conn.setRequestProperty("Authorization", "Bearer $key")
            conn.setRequestProperty("Content-Type", "application/json")
            val data = body.toString().toByteArray(Charsets.UTF_8)
            conn.setFixedLengthStreamingMode(data.size)
            conn.outputStream.use { it.write(data) }
            val status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            val json = runCatching { JSONObject(text) }.getOrNull()
            if (status !in 200..299) throw KopairException(status, json?.optString("error") ?: "http_error")
            json ?: invalidResponse()
        } finally {
            conn.disconnect()
        }
    }
