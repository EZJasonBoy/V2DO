package dev.dualforum.forum_app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.webkit.CookieManager
import android.webkit.WebSettings
import android.os.SystemClock
import java.net.HttpURLConnection
import java.net.URI
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val diagnostics by lazy { LoginDiagnostics(applicationContext) }
    private var saveResult: MethodChannel.Result? = null
    private var saveBytes: ByteArray? = null
    private fun saveImage(bytes: ByteArray?, result: MethodChannel.Result) {
        if (bytes == null || bytes.isEmpty() || bytes.size > 64 * 1024 * 1024) {
            result.error("SAVE_IMAGE", "图片无效或超过 64 MB", null); return
        }
        if (saveResult != null) { result.error("BUSY", "正在保存图片", null); return }
        saveResult = result
        executor.execute {
            try {
                val options = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                val mime = options.outMimeType ?: throw IllegalArgumentException("无法识别图片格式")
                val suffix = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) ?: "img"
                val name = "V2DO_${System.currentTimeMillis()}.$suffix"
                if (android.os.Build.VERSION.SDK_INT >= 29) {
                    val values = android.content.ContentValues().apply {
                        put(android.provider.MediaStore.Images.Media.DISPLAY_NAME, name)
                        put(android.provider.MediaStore.Images.Media.MIME_TYPE, mime)
                        put(android.provider.MediaStore.Images.Media.RELATIVE_PATH, "Pictures/V2DO")
                        put(android.provider.MediaStore.Images.Media.IS_PENDING, 1)
                    }
                    val uri = contentResolver.insert(android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                        ?: throw IllegalStateException("无法创建图片")
                    try {
                        (contentResolver.openOutputStream(uri) ?: throw IllegalStateException("无法写入图片")).use { it.write(bytes) }
                        values.clear()
                        values.put(android.provider.MediaStore.Images.Media.IS_PENDING, 0)
                        contentResolver.update(uri, values, null, null)
                    } catch (e: Exception) { contentResolver.delete(uri, null, null); throw e }
                    runOnUiThread { saveResult = null; result.success("相册 V2DO") }
                } else runOnUiThread {
                    saveBytes = bytes
                    try {
                        startActivityForResult(android.content.Intent(android.content.Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(android.content.Intent.CATEGORY_OPENABLE)
                            type = mime
                            putExtra(android.content.Intent.EXTRA_TITLE, name)
                        }, 3108)
                    } catch (e: Exception) { saveBytes = null; saveResult = null; result.error("SAVE_IMAGE", e.message, null) }
                }
            } catch (e: Exception) { runOnUiThread { saveResult = null; result.error("SAVE_IMAGE", e.message, null) } }
        }
    }
    private var recoveryView: android.webkit.WebView? = null
    private var closeRecovery: (() -> Unit)? = null
    private var recoveryId = 0
    private fun refreshLinuxSession(result: MethodChannel.Result, id: Int) {
        if (recoveryView != null) {
            result.success(false); return
        }
        val view = android.webkit.WebView(this)
        val started = SystemClock.elapsedRealtime()
        diagnostics.record("recover", "begin", "webview")
        recoveryView = view
        recoveryId = id
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        var finished = false
        var closed = false
        fun close() {
            if (closed) return
            closed = true
            handler.removeCallbacksAndMessages(null)
            if (recoveryView === view) {
                recoveryView = null
                closeRecovery = null
            }
            view.stopLoading()
            view.destroy()
        }
        closeRecovery = {
            if (!finished) {
                finished = true
                result.success("cancelled")
            }
            close()
        }
        fun finish(status: String, reason: String = status) {
            if (finished) return
            finished = true
            diagnostics.record("recover", if (status == "signedIn") "waiting" else reason,
                "webview", elapsed = SystemClock.elapsedRealtime() - started)
            handler.removeCallbacksAndMessages(null)
            // Keep the official page alive until the original native GET has
            // been checked. The watchdog also covers a detached Flutter engine.
            if (status == "signedIn") handler.postDelayed({ close() }, 35000)
            else close()
            executor.execute {
                val flushed = try { CookieManager.getInstance().flush(); true } catch (_: Exception) { false }
                diagnostics.record("flush", if (flushed) "ok" else "failed", "webview")
                runOnUiThread {
                    if (!flushed) close()
                    result.success(when {
                        status == "limited" -> "limited"
                        !flushed -> "unknown"
                        status == "signedIn" && !closed -> "ready"
                        status == "signedIn" -> "cancelled"
                        else -> status
                    })
                }
            }
        }
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = true
        var navigation = 0
        var pageLoaded = false
        view.webViewClient = object : android.webkit.WebViewClient() {
            override fun shouldOverrideUrlLoading(v: android.webkit.WebView, r: android.webkit.WebResourceRequest): Boolean = r.url.scheme != "https" || r.url.host != "linux.do"
            override fun onPageStarted(v: android.webkit.WebView, url: String, icon: android.graphics.Bitmap?) {
                navigation++
            }
            override fun onPageFinished(v: android.webkit.WebView, url: String) {
                if (finished || !url.startsWith("https://linux.do/")) return
                pageLoaded = true
                val page = ++navigation
                val probe = """
                    (() => {
                      if (location.origin !== 'https://linux.do') return 'unknown';
                      if (window.__v2doStatus) {
                        const status = window.__v2doStatus;
                        if (status !== 'pending') delete window.__v2doStatus;
                        return status === 'pending' ? status : status + ':' + window.__v2doHttp;
                      }
                      window.__v2doStatus = 'pending';
                      window.__v2doHttp = 0;
                      fetch('/session/current.json', {
                        credentials: 'same-origin', cache: 'no-store',
                        headers: {'Accept':'application/json', 'X-Requested-With':'XMLHttpRequest'}
                      }).then(async response => {
                        window.__v2doHttp = response.status;
                        if (response.status === 429) return 'limited';
                        if (response.status === 403) return 'denied';
                        const data = await response.json();
                        if (response.ok && data?.current_user?.username) return 'signedIn';
                        if ((response.ok && data?.current_user === null) ||
                            (response.status === 404 && data?.error_type === 'not_found') ||
                            (response.status === 401 && data?.errors)) return 'guest';
                        return 'unknown';
                      }).then(status => window.__v2doStatus = status)
                        .catch(() => window.__v2doStatus = 'unknown');
                      return 'pending';
                    })()
                """.trimIndent()
                var guestChecks = 0
                var attempt = 0
                fun checkAccount() {
                    if (finished || page != navigation) return
                    v.evaluateJavascript(probe) { answer ->
                        if (finished || page != navigation) return@evaluateJavascript
                        val value = answer.orEmpty().trim('"')
                        val outcome = value.substringBefore(':')
                        if (outcome != "pending") {
                            diagnostics.record("probe", outcome, "webview",
                                value.substringAfter(':', "").toIntOrNull() ?: 0,
                                SystemClock.elapsedRealtime() - started, ++attempt)
                        }
                        when (outcome) {
                            "signedIn" -> finish("signedIn")
                            "limited" -> finish("limited")
                            "pending" -> handler.postDelayed({ checkAccount() }, 300)
                            else -> {
                                guestChecks = if (outcome == "guest") guestChecks + 1 else 0
                                if (guestChecks >= 2) finish("guest")
                                else if (attempt >= 3) finish("unknown", outcome)
                                else handler.postDelayed({ checkAccount() }, if (attempt == 1) 2200L else 4400L)
                            }
                        }
                    }
                }
                handler.postDelayed({ checkAccount() }, 800)
            }
            override fun onReceivedError(v: android.webkit.WebView, r: android.webkit.WebResourceRequest, e: android.webkit.WebResourceError) {
                if (r.isForMainFrame) finish("network")
            }
            override fun onReceivedHttpError(v: android.webkit.WebView, r: android.webkit.WebResourceRequest, response: android.webkit.WebResourceResponse) {
                if (r.isForMainFrame && response.statusCode == 429) finish("limited")
            }
        }
        // A system route that cannot open the first page should not spend
        // the full session-probe budget waiting for an unreachable host.
        handler.postDelayed({ if (!pageLoaded) finish("timeout") }, 8500)
        handler.postDelayed({ finish("timeout") }, 18000)
        view.loadUrl("https://linux.do/login")
    }
    private var pickerResult: MethodChannel.Result? = null
    private fun networkId(): Long {
        val manager = getSystemService(android.net.ConnectivityManager::class.java)
        return manager.activeNetwork?.networkHandle ?: 0L
    }

    private val echChecks = Executors.newFixedThreadPool(2)
    private val v2Reads = Executors.newFixedThreadPool(3)
    private val linuxReads = Executors.newFixedThreadPool(3)
    private val routeHints = RouteHints()
    private var monitor: NetworkMonitor? = null
    override fun onResume() {
        super.onResume()
        monitor?.sample()
    }
    override fun onDestroy() {
        monitor?.stop()
        monitor = null
        v2Reads.shutdown()
        linuxReads.shutdown()
        imageExecutor.shutdown()
        closeRecovery?.invoke()
        echChecks.shutdownNow()
        super.onDestroy()
    }

    private val executor = Executors.newFixedThreadPool(3)
    private val imageExecutor = Executors.newFixedThreadPool(3)
    private lateinit var userAgent: String
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        userAgent = WebSettings.getDefaultUserAgent(this)
        diagnostics.record("start", "begin")
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dualforum/session")
        monitor = NetworkMonitor(getSystemService(android.net.ConnectivityManager::class.java)) { kind ->
            routeHints.reset()
            diagnostics.record("link", kind)
            channel.invokeMethod("networkChanged", kind)
        }.also { it.start() }
        channel.setMethodCallHandler { call, result ->
            if (call.method == "updateDevice") {
                result.success(mapOf("abis" to android.os.Build.SUPPORTED_ABIS.toList(), "supported" to (packageName == "dev.dualforum.forum_app.release")))
                return@setMethodCallHandler
            }
            if (call.method == "installUpdate") {
                val url = call.argument<String>("url") ?: ""
                val version = call.argument<String>("version") ?: ""
                val digest = call.argument<String>("digest") ?: ""
                val size = call.argument<Number>("size")?.toLong() ?: 0L
                executor.execute {
                    try {
                        val status = UpdateInstaller.install(this, url, version, digest, size)
                        runOnUiThread { result.success(status) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("UPDATE", e.message ?: "更新失败，请稍后重试", null) }
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method == "updateInstallPermission") {
                val intent = android.content.Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, android.net.Uri.parse("package:$packageName"))
                startActivity(intent)
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "resetApplication") {
                try {
                    val manager = getSystemService(android.content.Context.ACTIVITY_SERVICE) as android.app.ActivityManager
                    if (!manager.clearApplicationUserData()) result.error("RESET", "系统未能重置应用，请重试", null)
                } catch (_: Exception) { result.error("RESET", "重置失败，请重试", null) }
                return@setMethodCallHandler
            }
            if (call.method == "saveImage") { saveImage(call.argument<ByteArray>("bytes"), result); return@setMethodCallHandler }
            if (call.method == "clearImgurSession") {
                try {
                    val manager = CookieManager.getInstance()
                    val hosts = listOf("imgur.com", "www.imgur.com", "api.imgur.com")
                    val operations = mutableListOf<Pair<String, String>>()
                    for (host in hosts) {
                        val url = "https://$host/"
                        val names = (manager.getCookie(url) ?: "").split(';').mapNotNull {
                            val name = it.trim().substringBefore('=')
                            name.takeIf { n -> n.isNotEmpty() }
                        }.distinct()
                        for (name in names) {
                            operations.add(url to "$name=; Max-Age=0; Path=/; Secure")
                            operations.add(url to "$name=; Max-Age=0; Path=/; Domain=.imgur.com; Secure")
                        }
                    }
                    if (operations.isEmpty()) { result.success(null); return@setMethodCallHandler }
                    var pending = operations.size
                    for ((url, cookie) in operations) manager.setCookie(url, cookie) {
                        pending--
                        if (pending == 0) { manager.flush(); result.success(null) }
                    }
                } catch (e: Exception) { result.error("IMGUR_LOGOUT", "清除 Imgur 登录状态失败", null) }
                return@setMethodCallHandler
            }
            if (call.method == "loginDiagnostics") {
                result.success(diagnostics.read())
                return@setMethodCallHandler
            }
            if (call.method == "loginEvent") {
                diagnostics.record(call.argument<String>("stage").orEmpty(),
                    call.argument<String>("result").orEmpty(), call.argument<String>("route").orEmpty(),
                    call.argument<Int>("status") ?: 0, call.argument<Number>("ms")?.toLong() ?: 0,
                    call.argument<Int>("attempt") ?: 0)
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "refreshLinuxSession") {
                refreshLinuxSession(result, call.argument<Int>("id") ?: 0)
                return@setMethodCallHandler
            }
            if (call.method == "closeLinuxSessionView") {
                if (call.argument<Int>("id") == recoveryId) closeRecovery?.invoke()
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "flushWebCookies") {
                executor.execute {
                    val saved = runCatching { CookieManager.getInstance().flush() }.isSuccess
                    diagnostics.record("flush", if (saved) "ok" else "failed", "webview")
                    runOnUiThread { result.success(saved) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "pickImage") {
                if (pickerResult != null) { result.error("BUSY", "图片选择器已经打开", null); return@setMethodCallHandler }
                pickerResult = result
                try {
                    startActivityForResult(android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT).apply {
                        type = "image/*"
                        addCategory(android.content.Intent.CATEGORY_OPENABLE)
                    }, 3107)
                } catch (_: Exception) { pickerResult = null; result.error("PICKER", "无法打开系统图片选择器", null) }
                return@setMethodCallHandler
            }
            if (call.method == "readerDirectory") {
                result.success(noBackupFilesDir.absolutePath)
                return@setMethodCallHandler
            }
            if (call.method == "getPreferences") {
                result.success(getSharedPreferences("exdo_settings", MODE_PRIVATE).all)
                return@setMethodCallHandler
            }
            if (call.method == "setPreferences") {
                val values = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                val edit = getSharedPreferences("exdo_settings", MODE_PRIVATE).edit()
                for ((key, value) in values) when (key) {
                    "theme" -> if (value is String && value in setOf("system", "light", "dark")) edit.putString("theme", value)
                    "accent" -> if (value is Number) edit.putInt("accent", value.toInt())
                    "accentChosen" -> if (value is Boolean) edit.putBoolean("accentChosen", value)
                    "autoUpdate" -> if (value is Boolean) edit.putBoolean("autoUpdate", value)
                    "echV2", "echLinux" -> if (value is String && value in setOf("system", "prefer", "strict")) edit.putString(key.toString(), value)
                    "language" -> if (value is String && value in setOf("zh", "en")) edit.putString("language", value)
                    "imgurClientId" -> if (value is String && (value.isEmpty() || value.matches(Regex("[a-zA-Z0-9]{8,64}")))) edit.putString("imgurClientId", value)
                    "lastUpdateCheck" -> if (value is Number) edit.putLong("lastUpdateCheck", value.toLong())
                    "v2exKnownBlocks" -> if (value is String && value.length <= 262144) edit.putString("v2exKnownBlocks", value)
                    "recentVisits" -> if (value is String && value.length <= 524288) edit.putString("recentVisits", value)
                    "knownAccounts" -> if (value is String && value.length <= 16384) edit.putString("knownAccounts", value)
                    "startForum" -> if (value is Number && value.toInt() in 0..1) edit.putInt("startForum", value.toInt())
                    "fontSize" -> if (value is Number && value.toInt() in 0..3) edit.putInt("fontSize", value.toInt())
                }
                edit.apply()
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "echCheckHost") {
                val host = call.argument<String>("host")
                if (host != "www.v2ex.com" && host != "linux.do") {
                    result.error("host", "Unknown diagnostic host", null)
                    return@setMethodCallHandler
                }
                echChecks.execute {
                    val report = try {
                        EchBridge.check(host, userAgent, networkId())
                    } catch (_: Exception) {
                        mapOf("trace" to "failed")
                    } catch (_: LinkageError) {
                        mapOf("trace" to "failed")
                    }
                    runOnUiThread { result.success(report) }
                }
                return@setMethodCallHandler
            }
            if (call.method != "request") { result.notImplemented(); return@setMethodCallHandler }
            val address = call.argument<String>("url") ?: ""
            val uri = try { URI(address) } catch (_: Exception) { null }
            val method = call.argument<String>("method") ?: "GET"
            val imgurRequest = uri?.host == "api.imgur.com" && ((method == "GET" && uri.path == "/3/account/me") || (method == "POST" && uri.path == "/3/upload"))
            if (uri == null || uri.scheme != "https" || (uri.host !in setOf("www.v2ex.com", "linux.do") && !imgurRequest) || uri.port !in setOf(-1, 443) || method !in setOf("GET", "POST", "PUT", "DELETE") || (method == "DELETE" && (uri.host != "linux.do" || !(uri.path.startsWith("/session/") || uri.path.matches(Regex("/(bookmarks|post_actions)/[0-9]+\\.json"))))) || (method == "PUT" && (uri.host != "linux.do" || uri.path != "/notifications/mark-read.json"))) {
                result.error("INVALID_REQUEST", "Unsupported forum request", null); return@setMethodCallHandler
            }
            val cookies = CookieManager.getInstance().getCookie(address)
            val body = call.argument<String>("body")
            val requestBytes = call.argument<ByteArray>("bodyBytes")
            if (requestBytes != null && (method != "POST" || !((uri.host == "linux.do" && uri.path == "/uploads.json") || (imgurRequest && uri.path == "/3/upload")) || requestBytes.size > 26 * 1024 * 1024)) {
                result.error("INVALID_UPLOAD", "图片上传请求无效或超过 25 MB", null); return@setMethodCallHandler
            }
            val binary = call.argument<Boolean>("binary") == true && method == "GET"
            val extraHeaders = call.argument<Map<String, String>>("headers") ?: emptyMap()
            val started = SystemClock.elapsedRealtime()
            val reads = method == "GET" && !binary && !imgurRequest
            val worker = when {
                binary -> imageExecutor
                !reads -> executor
                uri.host == "linux.do" -> linuxReads
                else -> v2Reads
            }
            val queuedNetwork = if (reads) networkId() else 0L
            worker.execute {
                val dispatched = SystemClock.elapsedRealtime()
                val timing = RequestTiming(dispatched - started)
                val network = networkId()
                if (reads && (queuedNetwork != network || timing.queueMs > 12000)) {
                    val offline = queuedNetwork != network
                    diagnostics.record("queue", if (offline) "changed" else "timeout", host = uri.host, timing = timing)
                    runOnUiThread { result.error("NETWORK", if (offline) "网络已切换，请重试" else "网络请求排队超时，请重试", null) }
                    return@execute
                }
                val prefs = getSharedPreferences("exdo_settings", MODE_PRIVATE)
                val legacy = if (prefs.getBoolean("echEnabled", false)) "strict" else "system"
                val mode = prefs.getString(if (uri.host == "linux.do") "echLinux" else "echV2", legacy)
                val useRecent = reads && mode == "prefer" && routeHints.preferSystem(network, uri.host)
                if (!imgurRequest && mode != "system" && !useRecent) {
                    var errorStage = "failed"
                    try {
                        val headers = mutableMapOf("User-Agent" to userAgent)
                        if (!cookies.isNullOrEmpty()) headers["Cookie"] = cookies
                        for ((key, value) in extraHeaders) {
                            if (key.lowercase() in setOf("accept", "content-type", "x-csrf-token", "x-requested-with", "referer", "origin", "user-agent")) headers[key] = value
                        }
                        val payload = requestBytes ?: (body ?: "").toByteArray(Charsets.UTF_8)
                        val reply = EchBridge.call(address, method, headers, payload, network)
                        timing.echMs = SystemClock.elapsedRealtime() - dispatched
                        timing.configMs = reply.optLong("configMs")
                        timing.connectMs = reply.optLong("connectMs")
                        timing.reused = reply.optBoolean("reused")
                        if (reply.optString("error").isNotEmpty()) {
                            errorStage = reply.optString("stage", "failed")
                            if (reads) diagnostics.record("retry", errorStage, "ech",
                                elapsed = SystemClock.elapsedRealtime() - started, host = uri.host, timing = timing)
                            // Only switch networks before a request could have reached the forum.
                            if (mode != "prefer" || !reply.optBoolean("beforeSend")) {
                                throw IllegalStateException("ECH failed")
                            }
                        } else {
                            val bytes = android.util.Base64.decode(reply.optString("body"), android.util.Base64.DEFAULT)
                            val status = reply.getInt("status")
                            val location = reply.optString("location")
                            val jsonCookies = reply.optJSONArray("cookies")
                            val responseCookies = if (jsonCookies == null) emptyList() else (0 until jsonCookies.length()).map { jsonCookies.getString(it) }
                            val content = if (binary) "" else String(bytes, Charsets.UTF_8)
                            if (reads) {
                                routeHints.clear(network, uri.host)
                                diagnostics.request(uri, method, started, "ech", status, content, timing = timing)
                            }
                            runOnUiThread {
                                val response = mapOf("status" to status, "body" to content, "bytes" to if (binary) bytes else null, "location" to location, "retryAfter" to reply.optString("retryAfter"))
                                if (responseCookies.isEmpty()) result.success(response)
                                else {
                                    val pending = java.util.concurrent.atomic.AtomicInteger(responseCookies.size)
                                    val manager = CookieManager.getInstance()
                                    for (cookie in responseCookies) manager.setCookie(address, cookie) {
                                        if (pending.decrementAndGet() == 0) { executor.execute { manager.flush() }; result.success(response) }
                                    }
                                }
                            }
                            return@execute
                        }
                    } catch (failure: Throwable) {
                        if (reads) diagnostics.request(uri, method, started, "ech", failure = failure, timing = timing)
                        val message = when (errorStage) {
                            "dns" -> "安全 DNS 查询失败"
                            "tls" -> "ECH 握手失败"
                            "atlas" -> "备用路由不可用"
                            "tcp" -> "TCP 连接失败"
                            "timeout" -> "ECH 连接超时，请检查网络"
                            else -> "ECH 连接失败，请检查网络或切换连接模式"
                        }
                        runOnUiThread { result.error("ECH_NETWORK", if (method == "GET") message else "ECH 请求结果未确认，请先刷新核对，避免重复发送", null) }
                        return@execute
                    }
                }
                var connection: HttpURLConnection? = null
                val route = if (useRecent) "recent" else if (mode == "prefer") "fallback" else "system"
                val systemStart = SystemClock.elapsedRealtime()
                try {
                    connection = uri.toURL().openConnection() as HttpURLConnection
                    connection.instanceFollowRedirects = false
                    connection.requestMethod = method
                    connection.connectTimeout = if (reads) 6000 else 20000
                    connection.readTimeout = if (reads) 12000 else if (requestBytes != null) 120000 else 30000
                    connection.setRequestProperty("User-Agent", userAgent)
                    if (!cookies.isNullOrEmpty()) connection.setRequestProperty("Cookie", cookies)
                    for ((key, value) in extraHeaders) {
                        if (key.lowercase() in setOf("accept", "content-type", "x-csrf-token", "x-requested-with", "referer", "origin", "user-agent")) connection.setRequestProperty(key, value)
                    }
                    if (method == "POST" || method == "PUT") {
                        connection.doOutput = true
                        val payload = requestBytes ?: (body ?: "").toByteArray(Charsets.UTF_8)
                        connection.setFixedLengthStreamingMode(payload.size)
                        connection.outputStream.use { it.write(payload) }
                    }
                    if (reads) {
                        connection.connect()
                        timing.systemConnectMs = SystemClock.elapsedRealtime() - systemStart
                    }
                    val status = connection.responseCode
                    val stream = if (status >= 400) connection.errorStream else connection.inputStream
                    val bytes = if (binary) stream?.use { it.readBytes() } else null
                    val content = if (binary) "" else stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: ""
                    val location = connection.getHeaderField("Location") ?: ""
                    val response = mapOf("status" to status, "body" to content, "bytes" to bytes,
                        "location" to location, "retryAfter" to (connection.getHeaderField("Retry-After") ?: ""))
                    if (reads) {
                        if (route == "fallback" && status in 200..299 && !content.contains("cf-chl-")) {
                            routeHints.remember(network, uri.host)
                        } else if (useRecent && status !in 200..299) routeHints.clear(network, uri.host)
                        diagnostics.request(uri, method, started, route, status, content, timing = timing)
                    }
                    val setCookies = connection.headerFields.entries.filter { it.key?.equals("Set-Cookie", true) == true }.flatMap { it.value }
                    runOnUiThread {
                        val manager = CookieManager.getInstance()
                        if (setCookies.isNotEmpty()) {
                            val pending = java.util.concurrent.atomic.AtomicInteger(setCookies.size)
                            for (cookie in setCookies) manager.setCookie(address, cookie) {
                                if (pending.decrementAndGet() == 0) {
                                    executor.execute { manager.flush() }
                                    result.success(response)
                                }
                            }
                        } else result.success(response)
                    }
                } catch (failure: Exception) {
                    if (reads) {
                        if (useRecent) routeHints.clear(network, uri.host)
                        diagnostics.request(uri, method, started, route, failure = failure, timing = timing)
                    }
                    val message = when {
                        method != "GET" -> "发送结果未确认，请先刷新帖子核对，避免重复发送"
                        networkId() == 0L -> "网络不可用，请检查网络连接"
                        failure is java.net.UnknownHostException -> "域名解析失败，请检查网络或 DNS"
                        failure is javax.net.ssl.SSLException -> "安全连接失败，请检查网络和系统时间"
                        failure is java.net.SocketTimeoutException -> if (timing.systemConnectMs < 0) "连接超时，请检查网络或代理" else "网站响应超时，请稍后重试"
                        failure is java.net.ConnectException || failure is java.net.NoRouteToHostException -> "无法连接网站，请检查网络或代理"
                        else -> "网络请求失败，请重试"
                    }
                    runOnUiThread { result.error("NETWORK", message, null) }
                } finally { connection?.disconnect() }
            }
        }
    }
    @Deprecated("Activity result API retained for FlutterActivity compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 3108) {
            val result = saveResult ?: return
            val bytes = saveBytes
            saveResult = null; saveBytes = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null || bytes == null) { result.success(null); return }
            executor.execute {
                try {
                    (contentResolver.openOutputStream(uri) ?: throw IllegalStateException("无法写入图片")).use { it.write(bytes) }
                    runOnUiThread { result.success("所选位置") }
                } catch (e: Exception) { runOnUiThread { result.error("SAVE_IMAGE", e.message, null) } }
            }
            return
        }
        if (requestCode != 3107) return
        val result = pickerResult ?: return
        pickerResult = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) { result.success(null); return }
        executor.execute {
            try {
                val mime = contentResolver.getType(uri) ?: "application/octet-stream"
                if (!mime.startsWith("image/")) throw IllegalArgumentException("请选择图片文件")
                val bytes = contentResolver.openInputStream(uri)?.use { input ->
                    val out = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(8192)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (out.size() + count > 25 * 1024 * 1024) throw IllegalArgumentException("V2DO 单张图片最大 25 MB，论坛还可能有更小的限制")
                        out.write(buffer, 0, count)
                    }
                    out.toByteArray()
                } ?: throw IllegalArgumentException("无法读取所选图片")
                val suffix = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) ?: "jpg"
                runOnUiThread { result.success(mapOf("bytes" to bytes, "mime" to mime, "name" to "image.$suffix")) }
            } catch (e: Exception) { runOnUiThread { result.error("IMAGE", e.message ?: "读取图片失败", null) } }
        }
    }
}

