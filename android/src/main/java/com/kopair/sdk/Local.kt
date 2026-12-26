package com.kopair.sdk

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

// Murmur3 x86_32 on ASCII IDs and salts, seed zero.
private fun hash32(input: String): UInt {
    var h = 0
    for (offset in input.indices step 4) {
        val length = minOf(input.length - offset, 4)
        var k = 0
        for (i in 0 until length) k = k or (input[offset + i].code shl (8 * i))
        h = h xor ((k * 0xcc9e2d51.toInt()).rotateLeft(15) * 0x1b873593)
        if (length == 4) h = h.rotateLeft(13) * 5 + 0xe6546b64.toInt()
    }
    h = h xor input.length
    h = (h xor (h ushr 16)) * 0x85ebca6b.toInt()
    h = (h xor (h ushr 13)) * 0xc2b2ae35.toInt()
    return (h xor (h ushr 16)).toUInt()
}

private val uuidFormat = Regex("[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}")
internal fun unit(client: String, visitor: String): String {
    if (uuidFormat.matches(visitor)) return visitor.lowercase()
    val hex = (0..3).joinToString("") {
        hash32("kp:unit:$it|$client|visitor|$visitor").toString(16).padStart(8, '0')
    }
    return listOf(hex.take(8), hex.substring(8,12), hex.substring(12,16), hex.substring(16,20),
        hex.substring(20)).joinToString("-")
}

private fun JSONArray.objects() = (0 until length()).map { getJSONObject(it) }

private fun matches(rule: JSONObject, context: Map<String, String>): Boolean {
    return when (rule.optString("op")) {
        "all" -> rule.getJSONArray("conditions").objects().all { matches(it, context) }
        "any" -> rule.getJSONArray("conditions").objects().any { matches(it, context) }
        else -> {
            val values = rule.getJSONArray("values")
            (0 until values.length()).any { values.getString(it) == context[rule.getString("field")] }
        }
    }
}

private val fields = setOf("language","country","viewport","referrer","utm_source","utm_medium","utm_campaign")
private val badPath = Regex("""^//|[\s\\*{}:?#%\x00-\x1f]""")

internal class Snapshot(private val loaded: Long, private val data: JSONObject) {
    val clientId: String get() = data.getString("client_id")
    private val experiments = data.getJSONObject("experiments")

    init {
        require(data.getInt("version") == 1 && data.getString("client_id").isNotEmpty() &&
            data.getLong("issued_at") > 0)
        for (key in experiments.keys()) {
            val x = experiments.getJSONObject(key)
            require(x.getInt("ttl") in 1..900 && x.getString("grant").isNotEmpty() &&
                x.getString("salt").isNotEmpty() && x.getString("id").isNotEmpty() &&
                x.getJSONArray("paths").length() > 0 && x.getJSONArray("variants").length() in 2..8)
            x.getJSONArray("rules")
        }
    }

    fun fresh(now: Long) = now - loaded in 0 until 900_000L

    fun decide(owner: Kopair, now: Long, key: String, visitor: String, path: String,
               variant: String?, context: Map<String,String>): Decision? {
        val x = experiments.optJSONObject(key) ?: return null
        val paths = x.getJSONArray("paths")
        val age = (now - loaded) / 1000
        if (now < loaded || age >= x.getLong("ttl") ||
            (0 until paths.length()).none { path.startsWith(paths.getString(it)) }) return null
        val external = x.getBoolean("external")
        require(external == (variant != null) && path.toByteArray().size <= 500 && !badPath.containsMatchIn(path))
        val c = context.filterKeys { it in fields }
        if (!x.getJSONArray("rules").objects().all { matches(it, c) }) return null
        val uid = unit(clientId, visitor)
        val bucket = (hash32("kp:v2|$uid|" + x.getString("salt")) % 10000u).toInt()
        val v = x.getJSONArray("variants").objects().firstOrNull {
            if (external) variant == it.getString("label") else bucket < it.getInt("until")
        } ?: return null
        val label = v.getString("label")
        val display = JSONObject().put("e", x.getString("id")).put("u", uid).put("v", label)
            .put("p", path).put("n", UUID.randomUUID().toString()).put("g", x.getString("grant"))
            .put("t", data.getLong("issued_at")).put("age", age).put("c", JSONObject(c))
        return Decision(label, "l1.$display", visitor, owner)
    }
}
