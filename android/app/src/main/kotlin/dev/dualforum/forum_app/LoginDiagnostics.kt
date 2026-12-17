package dev.dualforum.forum_app

import android.content.Context
import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLException

class RequestTiming(val queueMs: Long) {
    var echMs = -1L
    var configMs = 0L
    var connectMs = 0L
    var systemConnectMs = -1L
    var reused = false
}

// Store only event codes, numeric timings and fixed route labels. Never persist
// request headers, response content, exception messages, identities or URLs.
class LoginDiagnostics(context: Context) {
    private val storage = context.getSharedPreferences("linux_login_diagnostics", Context.MODE_PRIVATE)
    private val entries = runCatching {
        JSONArray(storage.getString("recent", "[]") ?: "[]")
    }.getOrElse { JSONArray() }
    private val stages = setOf("start", "account", "feed", "topic", "recover", "probe", "flush",
        "manual", "web", "confirm", "state", "retry", "cooldown", "webPage", "notifications", "other", "access",
        "link", "queue", "home", "daily")
    private val results = setOf("begin", "ok", "guest", "signedIn", "unknown", "challenge", "denied",
        "limited", "timeout", "invalid", "network", "tls", "dns", "failed", "mismatch", "retained",
        "unverified", "login", "cancelled", "redirect", "http", "tcp", "atlas", "waiting",
        "mobile","wifi","vpn","online","offline","changed")
    private val routes = setOf("system", "ech", "fallback", "recent", "webview")

    @Synchronized
    fun record(stage: String, outcome: String, route: String = "", status: Int = 0,
               elapsed: Long = 0, attempt: Int = 0, host: String = "", timing: RequestTiming? = null) {
        if (stage !in stages) return
        runCatching {
            val event = JSONObject().put("time", System.currentTimeMillis())
                .put("stage", stage).put("result", if (outcome in results) outcome else "unknown")
            if (route in routes) event.put("route", route)
            if (status in 100..599) event.put("status", status)
            if (elapsed > 0) event.put("ms", elapsed)
            if (attempt in 1..99) event.put("attempt", attempt)
            if (host == "www.v2ex.com") event.put("site","v2")
            if (host == "linux.do") event.put("site","ld")
            if (timing != null) {
                event.put("queue",timing.queueMs)
                if (timing.echMs >= 0) event.put("echMs",timing.echMs)
                if (timing.configMs > 0) event.put("configMs",timing.configMs)
                if (timing.connectMs > 0) event.put("connectMs",timing.connectMs)
                if (timing.reused) event.put("reused",true)
                if (timing.systemConnectMs >= 0) event.put("systemMs",timing.systemConnectMs)
            }
            entries.put(event)
            while (entries.length() > 300) entries.remove(0)
            storage.edit().putString("recent", entries.toString()).apply()
        }
    }

    @Synchronized
    fun read(): String = entries.toString()

    fun request(uri: URI, method: String, started: Long, route: String, status: Int = 0,
                content: String = "", failure: Throwable? = null, timing: RequestTiming? = null) {
        if (uri.host !in setOf("www.v2ex.com","linux.do") || method != "GET") return
        val v2 = uri.host == "www.v2ex.com"
        val stage = if (v2) when {
            uri.path == "/" && uri.query == null -> "home"
            uri.path == "/" || uri.path == "/recent" || uri.path.startsWith("/go/") -> "feed"
            uri.path.startsWith("/mission/daily") -> "daily"
            uri.path.startsWith("/t/") -> "topic"
            uri.path == "/notifications" -> "notifications"
            failure != null || status >= 400 -> "other"
            else -> return
        } else when (uri.path) {
            "/session/current.json" -> "account"
            "/latest.json", "/hot.json", "/new.json", "/unread.json", "/unseen.json", "/top.json" -> "feed"
            else -> when {
                uri.path.startsWith("/t/") -> "topic"
                uri.path.startsWith("/c/") || uri.path.startsWith("/tag/") -> "feed"
                uri.path.startsWith("/notifications") -> "notifications"
                status >= 400 || failure != null -> "other"
                else -> return
            }
        }
        val outcome = when {
            failure is SSLException -> "tls"
            failure is SocketTimeoutException -> "timeout"
            failure is UnknownHostException -> "dns"
            failure is java.net.ConnectException || failure is java.net.NoRouteToHostException -> "tcp"
            failure != null -> "network"
            status == 429 -> "limited"
            content.trimStart().startsWith("<") && (content.contains("cf-chl-") || content.contains("<title>Just a moment") || content.contains("challenge-platform/")) -> "challenge"
            status == 401 -> "guest"
            status == 403 -> "denied"
            status in 300..399 -> "redirect"
            status !in 200..299 -> "http"
            v2 && stage == "feed" -> if (content.contains("topic-link") || content.contains("TopicsNode") || content.contains("<h1")) "ok" else "invalid"
            stage == "feed" -> runCatching {
                if (JSONObject(content).optJSONObject("topic_list")?.optJSONArray("topics") != null) "ok" else "invalid"
            }.getOrDefault("invalid")
            stage == "account" -> runCatching {
                val json = JSONObject(content)
                when {
                    !json.optJSONObject("current_user")?.optString("username").isNullOrBlank() -> "signedIn"
                    json.has("current_user") && json.isNull("current_user") -> "guest"
                    else -> "invalid"
                }
            }.getOrDefault("invalid")
            else -> "ok"
        }
        record(stage, outcome, route, status, SystemClock.elapsedRealtime() - started, host = uri.host, timing = timing)
    }
}
