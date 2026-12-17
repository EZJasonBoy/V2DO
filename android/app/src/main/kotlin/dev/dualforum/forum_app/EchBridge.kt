package dev.dualforum.forum_app

import android.util.Base64
import org.json.JSONObject
import android.os.SystemClock

object EchBridge {
    init { System.loadLibrary("v2do_ech") }
    @JvmStatic external fun request(input: String): String?

    fun call(url: String, method: String, headers: Map<String, String>, body: ByteArray, network: Long, diagnostic: Boolean = false): JSONObject {
        val input = JSONObject().put("url", url).put("method", method)
            .put("network", network).put("diagnostic", diagnostic)
            .put("headers", JSONObject(headers)).put("body", Base64.encodeToString(body, Base64.NO_WRAP))
        val output = request(input.toString()) ?: throw IllegalStateException("ECH 引擎没有返回结果")
        return JSONObject(output)
    }

    fun check(host: String, userAgent: String, network: Long): Map<String, Any> {
        val start = SystemClock.elapsedRealtime()
        val result = mutableMapOf<String, Any>()
        val linux = host == "linux.do"
        fun probe(path: String): JSONObject {
            val headers = mapOf("User-Agent" to userAgent, "Accept" to
                if (path.endsWith(".json")) "application/json" else "*/*")
            return call("https://$host$path", "GET", headers, ByteArray(0), network, diagnostic = true)
        }
        fun text(reply: JSONObject) = String(Base64.decode(reply.optString("body"), Base64.DEFAULT), Charsets.UTF_8)
        fun failure(reply: JSONObject): String? {
            val code = reply.optInt("status")
            return when {
                reply.optString("error").isNotEmpty() -> reply.optString("stage", "failed")
                code == 403 && text(reply).let { it.contains("cf-chl-") || it.contains("Just a moment") } -> "challenge"
                code != 200 -> "HTTP $code"
                else -> null
            }
        }
        val trace = probe("/cdn-cgi/trace")
        val confirmed = trace.optBoolean("ech") && text(trace).lineSequence().any { it.trim() == "sni=encrypted" }
        result["trace"] = failure(trace) ?: if (confirmed) "ok" else "trace"
        if (trace.optBoolean("ech")) {
            result["source"] = if (trace.optBoolean("atlas")) "Atlas" else "DNS"
            result["protocol"] = trace.optString("protocol")
            if (trace.optInt("status") != 429) {
                val page = probe(if (linux) "/latest.json" else "/?tab=all")
                result["feed"] = failure(page) ?: run {
                    val content = text(page)
                    val valid = if (linux) {
                        runCatching {
                            JSONObject(content).getJSONObject("topic_list").getJSONArray("topics").length() > 0
                        }.getOrDefault(false)
                    } else Regex("""href=["']/t/[0-9]+""").containsMatchIn(content)
                    when {
                        valid -> "ok"
                        content.contains("cf-chl-") || content.contains("Just a moment") -> "challenge"
                        else -> "invalid"
                    }
                }
                if (page.optBoolean("ech")) {
                    result["feedSource"] = if (page.optBoolean("atlas")) "Atlas" else "DNS"
                }
            }
        }
        result["ms"] = SystemClock.elapsedRealtime() - start
        return result
    }
}
