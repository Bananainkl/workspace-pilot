package com.workspacepilot.app.web

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.app.Dialog
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.ViewGroup
import android.view.Window
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import com.workspacepilot.app.MainActivity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.security.SecureRandom
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Native Android embedded browser server for Workspace Pilot's AI Agent.
 *
 * Keeps all AI webpage browsing inside an isolated on-device Chromium WebView
 * instead of launching external system Chrome, while letting the user pop open
 * the live WebView sheet at any time to inspect or take over logins/CAPTCHAs.
 */
class AgentBrowserPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private lateinit var appContext: Context
    private var channel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = ThreadPoolExecutor(
        2,
        8,
        30L,
        TimeUnit.SECONDS,
        LinkedBlockingQueue(32),
    ).apply { allowCoreThreadTimeOut(true) }
    private val acceptThread = java.util.concurrent.atomic.AtomicReference<Thread?>(null)
    private val running = AtomicBoolean(false)
    private val browserOpLock = ReentrantLock()

    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var authToken: String = ""
    private var webView: WebView? = null
    private var webViewContext: MutableContextWrapper? = null
    private var sheetDialog: Dialog? = null
    private var hostActivity: Activity? = null
    private val currentUrl = AtomicReference<String>("")
    private val currentTitle = AtomicReference<String>("")
    @Volatile
    private var pageLoadLatch: CountDownLatch? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        startServer()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        hostActivity = binding.activity
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        hostActivity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        dismissInteractiveSheetOnMain()
        hostActivity = null
    }

    override fun onDetachedFromActivity() {
        dismissInteractiveSheetOnMain()
        hostActivity = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        running.set(false)
        try {
            serverSocket?.close()
        } catch (_: Exception) {}
        serverSocket = null
        acceptThread.getAndSet(null)?.interrupt()
        mainHandler.post {
            sheetDialog?.dismiss()
            sheetDialog = null
            webView?.let { wv ->
                (wv.parent as? ViewGroup)?.removeView(wv)
                runCatching { wv.destroy() }
            }
            webView = null
            webViewContext?.baseContext = appContext
            webViewContext = null
        }
        ioExecutor.shutdownNow()
    }

    private fun dismissInteractiveSheetOnMain() {
        mainHandler.post {
            runCatching { sheetDialog?.dismiss() }
            sheetDialog = null
            webViewContext?.baseContext = appContext
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> {
                showInteractiveSheet()
                result.success(true)
            }
            "status" -> {
                result.success(
                    mapOf(
                        "port" to (serverSocket?.localPort ?: 0),
                        "url" to currentUrl.get(),
                        "title" to currentTitle.get(),
                        "active" to currentUrl.get().isNotEmpty(),
                    ),
                )
            }
            "syncConfig" -> {
                writeConfigMarker()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun startServer() {
        if (!running.compareAndSet(false, true)) return
        val bytes = ByteArray(24)
        SecureRandom().nextBytes(bytes)
        authToken = bytes.joinToString("") { "%02x".format(it) }
        val t = Thread({
            try {
                val ss = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
                serverSocket = ss
                writeConfigMarker()
                while (running.get() && !ss.isClosed) {
                    val client = try {
                        ss.accept()
                    } catch (_: Exception) {
                        break
                    }
                    try {
                        ioExecutor.execute { handleClient(client) }
                    } catch (_: RejectedExecutionException) {
                        runCatching {
                            sendJson(client, 503, JSONObject().put("error", "busy"))
                        }
                        runCatching { client.close() }
                    }
                }
            } catch (_: Throwable) {
                running.set(false)
            }
        }, "bla-agent-browser-accept").apply { isDaemon = true }
        acceptThread.set(t)
        t.start()
    }

    private fun writeConfigMarker() {
        val port = serverSocket?.localPort ?: return
        if (port <= 0 || authToken.isEmpty()) return
        val json = JSONObject()
            .put("port", port)
            .put("token", authToken)
            .toString()

        // Only write into an already-installed PRoot rootfs; never mkdirs() runtime/rootfs before
        // RuntimeInstaller activates the bundle, or activateRuntimeUpdate mistakes it for an upgrade.
        val targets = buildList {
            val runtimeBase = File(appContext.filesDir, "runtime")
            val runtimeRootfs = File(runtimeBase, "rootfs")
            if (runtimeRootfs.isDirectory && File(runtimeBase, "rootfs.version").isFile) {
                add(File(runtimeRootfs, "root/.dsh/dsh-app/$CONFIG_NAME"))
            }
            val legacyRootfs = File(appContext.filesDir, "rootfs")
            if (legacyRootfs.isDirectory) {
                add(File(legacyRootfs, "root/.dsh/dsh-app/$CONFIG_NAME"))
            }
            add(File(appContext.filesDir, "dsh-app/$CONFIG_NAME"))
        }
        for (file in targets) {
            try {
                file.parentFile?.mkdirs()
                val tmp = File(file.parentFile, "$CONFIG_NAME.tmp-${System.nanoTime()}")
                tmp.writeText(json)
                if (!tmp.renameTo(file)) {
                    file.writeText(json)
                    tmp.delete()
                }
            } catch (_: Exception) {}
        }
        activeMarkerWriter = ::writeConfigMarker
    }

    private fun handleClient(socket: Socket) {
        try {
            socket.use { s ->
                s.soTimeout = 25_000
                val parsed = parseHttpRequest(s.getInputStream())
                if (parsed == null) {
                    sendJson(s, 400, JSONObject().put("error", "bad_request"))
                    return
                }
                if (parsed.contentLengthTooLarge) {
                    sendJson(s, 413, JSONObject().put("error", "payload_too_large"))
                    return
                }
                val bearer = parsed.headers["authorization"]
                    ?.takeIf { it.startsWith("Bearer ", ignoreCase = true) }
                    ?.substring(7)?.trim() ?: ""
                if (authToken.isEmpty() || bearer != authToken) {
                    sendJson(s, 401, JSONObject().put("error", "unauthorized"))
                    return
                }
                val payload = try {
                    JSONObject(parsed.body.ifBlank { "{}" })
                } catch (_: Exception) {
                    JSONObject()
                }

                if (parsed.method != "POST") {
                    sendJson(s, 405, JSONObject().put("error", "method_not_allowed"))
                    return
                }

                val response = when (parsed.path) {
                    "/open" -> browserOpLock.withLock { handleOpen(payload) }
                    "/read" -> browserOpLock.withLock { handleRead(payload) }
                    "/click" -> browserOpLock.withLock { handleClick(payload) }
                    "/type" -> browserOpLock.withLock { handleType(payload) }
                    "/scroll" -> browserOpLock.withLock { handleScroll(payload) }
                    "/back" -> browserOpLock.withLock { handleBack() }
                    "/request_user" -> handleRequestUser(payload)
                    "/show" -> {
                        showInteractiveSheet(null, null)
                        JSONObject().put("ok", true).put("url", currentUrl.get()).put("title", currentTitle.get())
                    }
                    else -> JSONObject().put("error", "not_found")
                }
                val code = if (response.has("error")) 400 else 200
                sendJson(s, code, response)
            }
        } catch (_: Throwable) {
            // Never let socket timeouts/resets/broken pipes escape Executor.execute and kill the Android process.
        }
    }

    private fun sendJson(socket: Socket, status: Int, body: JSONObject) {
        runCatching {
            val bytes = body.toString().toByteArray(Charsets.UTF_8)
            val statusText = when (status) {
                200 -> "OK"
                400 -> "Bad Request"
                401 -> "Unauthorized"
                405 -> "Method Not Allowed"
                413 -> "Payload Too Large"
                503 -> "Service Unavailable"
                else -> "Error"
            }
            val header = "HTTP/1.1 $status $statusText\r\n" +
                "Content-Type: application/json; charset=utf-8\r\n" +
                "Content-Length: ${bytes.size}\r\n" +
                "Connection: close\r\n\r\n"
            val out = socket.getOutputStream()
            out.write(header.toByteArray(Charsets.US_ASCII))
            out.write(bytes)
            out.flush()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun ensureWebViewOnMain(): WebView {
        webView?.let { return it }
        val wrapper = webViewContext ?: MutableContextWrapper(appContext).also { webViewContext = it }
        val wv = WebView(wrapper).apply {
            layoutParams = ViewGroup.LayoutParams(1080, 1920)
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.databaseEnabled = true
            settings.useWideViewPort = true
            settings.loadWithOverviewMode = true
            settings.cacheMode = WebSettings.LOAD_DEFAULT
            settings.userAgentString = "Mozilla/5.0 (Linux; Android 17) AppleWebKit/537.36 (KHTML, like Gecko) Workspace Pilot/3.7.1 Mobile Safari/537.36"
            webChromeClient = object : WebChromeClient() {
                override fun onJsAlert(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean {
                    val dialog = sheetDialog
                    val act = hostActivity ?: MainActivity.current?.get()
                    if (dialog == null || !dialog.isShowing || act == null || !MainActivity.inForeground || act.isFinishing || act.isDestroyed) {
                        result?.confirm()
                        return true
                    }
                    val settled = AtomicBoolean(false)
                    runCatching {
                        AlertDialog.Builder(dialog.context)
                            .setTitle(url?.takeIf { it.isNotBlank() } ?: "网页提示")
                            .setMessage(message ?: "")
                            .setPositiveButton("确定") { _, _ -> if (settled.compareAndSet(false, true)) result?.confirm() }
                            .setOnCancelListener { if (settled.compareAndSet(false, true)) result?.cancel() }
                            .setOnDismissListener { if (settled.compareAndSet(false, true)) result?.cancel() }
                            .show()
                    }.onFailure {
                        if (settled.compareAndSet(false, true)) result?.cancel()
                    }
                    return true
                }

                override fun onJsConfirm(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean {
                    val dialog = sheetDialog
                    val act = hostActivity ?: MainActivity.current?.get()
                    if (dialog == null || !dialog.isShowing || act == null || !MainActivity.inForeground || act.isFinishing || act.isDestroyed) {
                        result?.cancel()
                        return true
                    }
                    val settled = AtomicBoolean(false)
                    runCatching {
                        AlertDialog.Builder(dialog.context)
                            .setTitle(url?.takeIf { it.isNotBlank() } ?: "网页确认")
                            .setMessage(message ?: "")
                            .setPositiveButton("确定") { _, _ -> if (settled.compareAndSet(false, true)) result?.confirm() }
                            .setNegativeButton("取消") { _, _ -> if (settled.compareAndSet(false, true)) result?.cancel() }
                            .setOnCancelListener { if (settled.compareAndSet(false, true)) result?.cancel() }
                            .setOnDismissListener { if (settled.compareAndSet(false, true)) result?.cancel() }
                            .show()
                    }.onFailure {
                        if (settled.compareAndSet(false, true)) result?.cancel()
                    }
                    return true
                }

                override fun onJsPrompt(
                    view: WebView?,
                    url: String?,
                    message: String?,
                    defaultValue: String?,
                    result: JsPromptResult?,
                ): Boolean {
                    val dialog = sheetDialog
                    val act = hostActivity ?: MainActivity.current?.get()
                    if (dialog == null || !dialog.isShowing || act == null || !MainActivity.inForeground || act.isFinishing || act.isDestroyed) {
                        result?.cancel()
                        return true
                    }
                    val settled = AtomicBoolean(false)
                    val input = android.widget.EditText(dialog.context).apply {
                        setText(defaultValue ?: "")
                    }
                    runCatching {
                        AlertDialog.Builder(dialog.context)
                            .setTitle(url?.takeIf { it.isNotBlank() } ?: "网页输入")
                            .setMessage(message ?: "")
                            .setView(input)
                            .setPositiveButton("确定") { _, _ -> if (settled.compareAndSet(false, true)) result?.confirm(input.text?.toString() ?: "") }
                            .setNegativeButton("取消") { _, _ -> if (settled.compareAndSet(false, true)) result?.cancel() }
                            .setOnCancelListener { if (settled.compareAndSet(false, true)) result?.cancel() }
                            .setOnDismissListener { if (settled.compareAndSet(false, true)) result?.cancel() }
                            .show()
                    }.onFailure {
                        if (settled.compareAndSet(false, true)) result?.cancel()
                    }
                    return true
                }
            }
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val uri = request.url?.toString() ?: return true
                    val lower = uri.lowercase()
                    if (!request.isForMainFrame && (lower == "about:blank" || lower == "about:srcdoc")) {
                        return false
                    }
                    return !isAllowedHttpUrl(uri)
                }

                override fun onPageFinished(view: WebView, url: String) {
                    currentUrl.set(url)
                    currentTitle.set(view.title ?: "")
                    pageLoadLatch?.countDown()
                    notifyFlutterState(url, view.title ?: "")
                }

                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    (view.parent as? ViewGroup)?.removeView(view)
                    if (webView === view) {
                        webView = null
                    }
                    runCatching { sheetDialog?.dismiss() }
                    sheetDialog = null
                    webViewContext?.baseContext = appContext
                    runCatching { view.destroy() }
                    pageLoadLatch?.countDown()
                    return true
                }
            }
        }
        webView = wv
        return wv
    }

    private fun handleOpen(payload: JSONObject): JSONObject {
        val url = payload.optString("url", "").trim()
        if (!isAllowedHttpUrl(url)) {
            return JSONObject().put("error", "Only public http/https URLs are allowed in the built-in browser.")
        }
        val waitMs = payload.optLong("waitMs", 900L).coerceIn(150L, 4000L)
        val latch = CountDownLatch(1)
        pageLoadLatch = latch
        mainHandler.post {
            val wv = ensureWebViewOnMain()
            currentUrl.set(url)
            wv.loadUrl(url)
        }
        latch.await(15, TimeUnit.SECONDS)
        try {
            Thread.sleep(waitMs)
        } catch (_: InterruptedException) {}
        return readPageSnapshot(payload.optInt("maxChars", 8000))
    }

    private fun handleRead(payload: JSONObject): JSONObject {
        if (currentUrl.get().isEmpty()) {
            return JSONObject().put("error", "No page is currently open. Call browser_open first.")
        }
        return readPageSnapshot(payload.optInt("maxChars", 8000))
    }

    private fun handleClick(payload: JSONObject): JSONObject {
        if (currentUrl.get().isEmpty()) {
            return JSONObject().put("error", "No page is currently open.")
        }
        val selector = payload.optString("selector", "").trim()
        val text = payload.optString("text", "").trim()
        if (selector.isEmpty() && text.isEmpty()) {
            return JSONObject().put("error", "Provide either selector or text to click.")
        }
        val js = """
            (function() {
              var target = null;
              var sel = ${JSONObject.quote(selector)};
              var txt = ${JSONObject.quote(text)}.toLowerCase();
              if (sel) { try { target = document.querySelector(sel); } catch (_) {} }
              if (!target && txt) {
                var els = document.querySelectorAll('a, button, [role="button"], input[type="submit"]');
                for (var i = 0; i < els.length; i++) {
                  var s = (els[i].innerText || els[i].value || els[i].getAttribute('aria-label') || '').trim().toLowerCase();
                  if (s.indexOf(txt) >= 0) { target = els[i]; break; }
                }
              }
              if (!target) return JSON.stringify({clicked: false});
              target.scrollIntoView({block: 'center'});
              target.click();
              return JSON.stringify({clicked: true, label: (target.innerText || target.value || '').trim().slice(0, 80)});
            })();
        """.trimIndent()
        val raw = evalJs(js, 5000) ?: "{\"clicked\":false}"
        val clickedOk = try {
            val unquoted = if (raw.startsWith("\"") && raw.endsWith("\"")) {
                JSONObject("{\"v\":$raw}").getString("v")
            } else {
                raw
            }
            JSONObject(unquoted).optBoolean("clicked", false)
        } catch (_: Exception) {
            false
        }
        if (!clickedOk) {
            return JSONObject().put("error", "未在当前网页找到匹配的可点击元素。")
        }
        try {
            Thread.sleep(600)
        } catch (_: InterruptedException) {}
        val snapshot = readPageSnapshot(payload.optInt("maxChars", 6000))
        snapshot.put("clickResult", raw)
        return snapshot
    }

    private fun handleType(payload: JSONObject): JSONObject {
        if (currentUrl.get().isEmpty()) {
            return JSONObject().put("error", "No page is currently open.")
        }
        val selector = payload.optString("selector", "").trim()
        val label = payload.optString("label", "").trim()
        val text = payload.optString("text", "")
        val submit = payload.optBoolean("submit", false)
        val js = """
            (function() {
              var el = null;
              var sel = ${JSONObject.quote(selector)};
              var lbl = ${JSONObject.quote(label)}.toLowerCase();
              var val = ${JSONObject.quote(text)};
              if (sel) { try { el = document.querySelector(sel); } catch (_) {} }
              if (!el && lbl) {
                var inputs = document.querySelectorAll('input, textarea, [contenteditable="true"]');
                for (var i = 0; i < inputs.length; i++) {
                  var c = inputs[i];
                  var ph = (c.getAttribute('placeholder') || '').toLowerCase();
                  var aria = (c.getAttribute('aria-label') || '').toLowerCase();
                  var name = (c.getAttribute('name') || '').toLowerCase();
                  if (ph.indexOf(lbl) >= 0 || aria.indexOf(lbl) >= 0 || name.indexOf(lbl) >= 0) {
                    el = c;
                    break;
                  }
                }
              }
              if (!el) return JSON.stringify({ok: false, reason: 'not_found'});
              var t = (el.getAttribute('type') || '').toLowerCase();
              var ac = (el.getAttribute('autocomplete') || '').toLowerCase();
              if (t === 'password' || ac.indexOf('one-time-code') >= 0 || ac.indexOf('cc-') >= 0) {
                return JSON.stringify({ok: false, reason: 'sensitive'});
              }
              el.focus();
              if (el.isContentEditable) {
                el.innerText = val;
              } else {
                var proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
                var desc = Object.getOwnPropertyDescriptor(proto, 'value');
                if (desc && desc.set) { desc.set.call(el, val); } else { el.value = val; }
              }
              el.dispatchEvent(new Event('input', {bubbles: true}));
              el.dispatchEvent(new Event('change', {bubbles: true}));
              if (${if (submit) "true" else "false"}) {
                if (el.form && typeof el.form.submit === 'function') {
                  try { el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit(); } catch (_) {}
                }
              }
              return JSON.stringify({ok: true});
            })();
        """.trimIndent()
        val raw = evalJs(js, 5000) ?: ""
        if (raw.contains("sensitive")) {
            return JSONObject().put(
                "error",
                "检测到密码或敏感输入框，已拒绝自动填写。请调用 browser_request_user 让用户在内置协助面板中亲自输入。",
            )
        }
        if (raw.contains("not_found")) {
            return JSONObject().put("error", "未在当前网页找到匹配的输入框。")
        }
        try {
            Thread.sleep(if (submit) 900L else 450L)
        } catch (_: InterruptedException) {}
        return readPageSnapshot(payload.optInt("maxChars", 6000))
    }

    private fun handleScroll(payload: JSONObject): JSONObject {
        if (currentUrl.get().isEmpty()) {
            return JSONObject().put("error", "No page is currently open.")
        }
        val pixels = payload.optInt("pixels", 700).coerceIn(-3000, 3000)
        evalJs("window.scrollBy(0, $pixels); 'ok';", 3000)
        try {
            Thread.sleep(250)
        } catch (_: InterruptedException) {}
        return readPageSnapshot(payload.optInt("maxChars", 6000))
    }

    private fun handleBack(): JSONObject {
        val latch = CountDownLatch(1)
        var wentBack = false
        mainHandler.post {
            val wv = webView
            if (wv != null && wv.canGoBack()) {
                wv.goBack()
                wentBack = true
            }
            latch.countDown()
        }
        latch.await(3, TimeUnit.SECONDS)
        if (wentBack) {
            try {
                Thread.sleep(500)
            } catch (_: InterruptedException) {}
        }
        return readPageSnapshot(6000).put("wentBack", wentBack)
    }

    private fun readPageSnapshot(maxChars: Int): JSONObject {
        val clamped = maxChars.coerceIn(500, 20_000)
        val js = """
            (function() {
              var title = document.title || '';
              var url = window.location.href || '';
              var text = (document.body && document.body.innerText ? document.body.innerText : '')
                .replace(/\n{3,}/g, '\n\n').trim().slice(0, $clamped);
              var links = [];
              var anchors = document.querySelectorAll('a[href]');
              for (var i = 0; i < anchors.length && links.length < 24; i++) {
                var href = anchors[i].href;
                var label = (anchors[i].innerText || '').trim().replace(/\s+/g, ' ').slice(0, 80);
                if (href && (href.startsWith('http://') || href.startsWith('https://')) && label) {
                  links.push({text: label, url: href});
                }
              }
              return JSON.stringify({url: url, title: title, text: text, links: links});
            })();
        """.trimIndent()
        val raw = evalJs(js, 6000)
        if (raw.isNullOrBlank()) {
            return JSONObject()
                .put("url", currentUrl.get())
                .put("title", currentTitle.get())
                .put("text", "")
                .put("links", JSONArray())
        }
        return try {
            val unquoted = if (raw.startsWith("\"") && raw.endsWith("\"")) {
                JSONObject("{\"v\":$raw}").getString("v")
            } else {
                raw
            }
            JSONObject(unquoted)
        } catch (_: Exception) {
            JSONObject()
                .put("url", currentUrl.get())
                .put("title", currentTitle.get())
                .put("text", raw.take(clamped))
                .put("links", JSONArray())
        }
    }

    private fun evalJs(script: String, timeoutMs: Long): String? {
        val ref = AtomicReference<String?>(null)
        val latch = CountDownLatch(1)
        mainHandler.post {
            val wv = ensureWebViewOnMain()
            wv.evaluateJavascript(script) { value ->
                ref.set(value)
                latch.countDown()
            }
        }
        latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        return ref.get()
    }

    private fun handleRequestUser(payload: JSONObject): JSONObject {
        val activeActivity = hostActivity ?: MainActivity.current?.get()
        if (activeActivity == null || !MainActivity.inForeground || activeActivity.isFinishing || activeActivity.isDestroyed) {
            return JSONObject()
                .put("ok", false)
                .put("resumed", false)
                .put("error", "Workspace Pilot 当前处于后台，无法弹出前台网页交互窗口；请回到前台后重试。")
        }
        val reason = payload.optString("reason", "").trim()
            .ifEmpty { "请完成网页登录或验证，完成后点击右上角交回 AI" }
        val handoffLatch = CountDownLatch(1)
        val shownDialog = showInteractiveSheet(reason, handoffLatch)
        val completed = handoffLatch.await(300, TimeUnit.SECONDS)
        if (!completed) {
            mainHandler.post {
                val target = shownDialog.get()
                if (target != null && sheetDialog === target) {
                    runCatching { target.dismiss() }
                    sheetDialog = null
                    webViewContext?.baseContext = appContext
                }
            }
            return JSONObject()
                .put("ok", false)
                .put("resumed", false)
                .put("error", "等待用户协助操作超时（5 分钟），请重试。")
        }
        try {
            Thread.sleep(350)
        } catch (_: InterruptedException) {}
        return readPageSnapshot(payload.optInt("maxChars", 7500))
            .put("handoffCompleted", true)
    }

    private fun showInteractiveSheet(reason: String? = null, handoffLatch: CountDownLatch? = null): AtomicReference<Dialog?> {
        val createdRef = AtomicReference<Dialog?>(null)
        mainHandler.post {
            val activity = hostActivity ?: MainActivity.current?.get()
            if (activity == null || !MainActivity.inForeground || activity.isFinishing || activity.isDestroyed) {
                handoffLatch?.countDown()
                return@post
            }
            val wv = ensureWebViewOnMain()
            (wv.parent as? ViewGroup)?.removeView(wv)
            webViewContext?.baseContext = activity
            runCatching { sheetDialog?.dismiss() }

            val dialog = Dialog(activity, android.R.style.Theme_DeviceDefault_NoActionBar_Fullscreen)
            dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)

            val root = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setBackgroundColor(Color.parseColor("#141720"))
            }
            val bar = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(24, 96, 24, 24)
                setBackgroundColor(Color.parseColor("#1D2230"))
            }
            val label = TextView(activity).apply {
                text = currentTitle.get().ifBlank { currentUrl.get().ifBlank { "AI 内置浏览器" } }
                setTextColor(Color.WHITE)
                textSize = 15f
                maxLines = 1
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            }
            val closeBtn = Button(activity).apply {
                text = if (handoffLatch != null) "完成并交回 AI" else "完成"
                setOnClickListener { dialog.dismiss() }
            }
            bar.addView(label)
            bar.addView(closeBtn)
            root.addView(bar)

            if (!reason.isNullOrBlank()) {
                val banner = TextView(activity).apply {
                    text = "AI 请求协助：$reason"
                    setTextColor(Color.parseColor("#EDF1FE"))
                    setBackgroundColor(Color.parseColor("#2F3340"))
                    textSize = 13f
                    setPadding(24, 16, 24, 16)
                }
                root.addView(banner)
            }

            val container = FrameLayout(activity).apply {
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    0,
                    1f,
                )
            }
            container.addView(
                wv,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                ),
            )
            root.addView(container)
            dialog.setContentView(root)
            dialog.setOnDismissListener {
                (wv.parent as? ViewGroup)?.removeView(wv)
                webViewContext?.baseContext = appContext
                if (sheetDialog === dialog) sheetDialog = null
                handoffLatch?.countDown()
            }
            sheetDialog = dialog
            createdRef.set(dialog)
            runCatching { dialog.show() }.onFailure {
                webViewContext?.baseContext = appContext
                if (sheetDialog === dialog) sheetDialog = null
                handoffLatch?.countDown()
            }
        }
        return createdRef
    }

    private fun notifyFlutterState(url: String, title: String) {
        mainHandler.post {
            channel?.invokeMethod(
                "onAgentBrowserState",
                mapOf("url" to url, "title" to title, "active" to url.isNotEmpty()),
            )
        }
    }

    data class ParsedHttpRequest(
        val method: String,
        val path: String,
        val headers: Map<String, String>,
        val body: String,
        val contentLengthTooLarge: Boolean = false,
    )

    companion object {
        const val CHANNEL = "workspace_pilot/agent_browser"
        const val CONFIG_NAME = "agent-browser.json"
        const val MAX_HEADER_BYTES = 16 * 1024
        const val MAX_BODY_BYTES = 512 * 1024
        @Volatile private var activeMarkerWriter: (() -> Unit)? = null

        fun resyncActiveMarker() {
            activeMarkerWriter?.invoke()
        }

        /**
         * Reads HTTP/1.1 headers as raw ASCII bytes up to `\r\n\r\n`, then reads EXACTLY
         * `Content-Length` raw bytes and decodes as UTF-8 so multi-byte CJK/Emoji payloads
         * never block waiting for `CharArray(contentLength)` chars.
         */
        fun parseHttpRequest(
            rawInput: InputStream,
            maxHeaderBytes: Int = MAX_HEADER_BYTES,
            maxBodyBytes: Int = MAX_BODY_BYTES,
        ): ParsedHttpRequest? {
            val input = if (rawInput is BufferedInputStream) rawInput else BufferedInputStream(rawInput, 8192)
            val headerBuf = ByteArrayOutputStream(512)
            var matched = 0
            while (headerBuf.size() < maxHeaderBytes) {
                val b = input.read()
                if (b < 0) return null
                headerBuf.write(b)
                matched = when {
                    matched == 0 && b == '\r'.code -> 1
                    matched == 1 && b == '\n'.code -> 2
                    matched == 2 && b == '\r'.code -> 3
                    matched == 3 && b == '\n'.code -> 4
                    b == '\r'.code -> 1
                    else -> 0
                }
                if (matched == 4) break
            }
            if (matched != 4) return null
            val headerText = String(headerBuf.toByteArray(), Charsets.US_ASCII)
            val lines = headerText.split("\r\n")
            val requestLine = lines.firstOrNull()?.trim().orEmpty()
            val parts = requestLine.split(" ")
            if (parts.size < 2) return null
            val method = parts[0].trim()
            val path = parts[1].trim()

            val headers = LinkedHashMap<String, String>()
            for (i in 1 until lines.size) {
                val line = lines[i]
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon > 0) {
                    val name = line.substring(0, colon).trim().lowercase()
                    val value = line.substring(colon + 1).trim()
                    headers[name] = value
                }
            }

            val contentLength = headers["content-length"]?.toIntOrNull() ?: 0
            if (contentLength < 0) return null
            if (contentLength > maxBodyBytes) {
                return ParsedHttpRequest(method, path, headers, "", contentLengthTooLarge = true)
            }
            val body = if (contentLength == 0) {
                ""
            } else {
                val bodyBytes = ByteArray(contentLength)
                var totalRead = 0
                while (totalRead < contentLength) {
                    val n = input.read(bodyBytes, totalRead, contentLength - totalRead)
                    if (n <= 0) break
                    totalRead += n
                }
                String(bodyBytes, 0, totalRead, Charsets.UTF_8)
            }
            return ParsedHttpRequest(method, path, headers, body)
        }

        private val CANONICAL_IPV4_RE = Regex("^(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})$")
        private val NUMERIC_OR_HEX_HOST_RE = Regex("^(?:0x[0-9a-f]+|\\d+)(?:\\.(?:0x[0-9a-f]+|\\d+))*$", RegexOption.IGNORE_CASE)

        private fun isPrivateIpv4Octets(a: Int, b: Int, c: Int, d: Int): Boolean {
            if (a !in 0..255 || b !in 0..255 || c !in 0..255 || d !in 0..255) return true
            if (a == 0 || a == 10 || a == 127) return true
            if (a == 100 && b in 64..127) return true // RFC 6598 CGNAT / Tailscale
            if (a == 169 && b == 254) return true // Link-local
            if (a == 172 && b in 16..31) return true
            if (a == 192 && b == 168) return true
            if (a == 192 && b == 0 && (c == 0 || c == 2)) return true
            if (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) return true
            if (a == 203 && b == 0 && c == 113) return true
            return a >= 224 // Multicast / reserved / broadcast
        }

        fun isAllowedHttpUrl(raw: String): Boolean {
            val uri = try {
                URI(raw.trim())
            } catch (_: Exception) {
                return false
            }
            val scheme = uri.scheme?.lowercase() ?: return false
            if (scheme != "http" && scheme != "https") return false
            val host = uri.host?.lowercase()?.trim()?.removePrefix("[")?.removeSuffix("]")?.trimEnd('.') ?: return false
            if (host.isEmpty() || host == "localhost" || host.endsWith(".localhost") || host.endsWith(".local") || host.endsWith(".internal")) return false
            if (host.contains(':')) {
                val addr = try {
                    InetAddress.getByName(host)
                } catch (_: Exception) {
                    return false
                }
                if (addr.isLoopbackAddress || addr.isAnyLocalAddress || addr.isLinkLocalAddress || addr.isSiteLocalAddress || addr.isMulticastAddress) {
                    return false
                }
                val bytes = addr.address
                if (bytes.size == 4) {
                    return !isPrivateIpv4Octets(
                        bytes[0].toInt() and 0xFF,
                        bytes[1].toInt() and 0xFF,
                        bytes[2].toInt() and 0xFF,
                        bytes[3].toInt() and 0xFF,
                    )
                }
                if (bytes.size == 16) {
                    val b0 = bytes[0].toInt() and 0xFF
                    val b1 = bytes[1].toInt() and 0xFF
                    val b2 = bytes[2].toInt() and 0xFF
                    val b3 = bytes[3].toInt() and 0xFF
                    val b4 = bytes[4].toInt() and 0xFF
                    val b5 = bytes[5].toInt() and 0xFF
                    if (b0 == 0xFC || b0 == 0xFD) return false // fc00::/7 ULA
                    if (b0 == 0x20 && b1 == 0x01 && b2 == 0x0D && b3 == 0xB8) return false // documentation
                    val nat64WellKnown = b0 == 0x00 && b1 == 0x64 && b2 == 0xFF && b3 == 0x9B &&
                        bytes.sliceArray(4..11).all { it.toInt() == 0 }
                    val nat64Local = b0 == 0x00 && b1 == 0x64 && b2 == 0xFF && b3 == 0x9B && b4 == 0x00 && b5 == 0x01
                    if (nat64WellKnown || nat64Local) return false // NAT64
                    val v4MappedOrCompat = bytes.sliceArray(0..9).all { it.toInt() == 0 } &&
                        ((bytes[10].toInt() and 0xFF == 0xFF && bytes[11].toInt() and 0xFF == 0xFF) ||
                            (bytes[10].toInt() == 0 && bytes[11].toInt() == 0))
                    val v4Translated = bytes.sliceArray(0..7).all { it.toInt() == 0 } &&
                        bytes[8].toInt() and 0xFF == 0xFF && bytes[9].toInt() and 0xFF == 0xFF &&
                        bytes[10].toInt() == 0 && bytes[11].toInt() == 0
                    if (v4MappedOrCompat || v4Translated) {
                        return !isPrivateIpv4Octets(
                            bytes[12].toInt() and 0xFF,
                            bytes[13].toInt() and 0xFF,
                            bytes[14].toInt() and 0xFF,
                            bytes[15].toInt() and 0xFF,
                        )
                    }
                    if (b0 == 0x20 && b1 == 0x02) { // 6to4
                        return !isPrivateIpv4Octets(b2, b3, b4, b5)
                    }
                }
                return true
            }
            if (NUMERIC_OR_HEX_HOST_RE.matches(host)) {
                val m = CANONICAL_IPV4_RE.matchEntire(host) ?: return false
                val octets = m.groupValues.drop(1)
                if (octets.any { it.length > 1 && it.startsWith("0") }) return false // reject octal ambiguity
                val nums = octets.map { it.toIntOrNull() ?: return false }
                return !isPrivateIpv4Octets(nums[0], nums[1], nums[2], nums[3])
            }
            return true
        }
    }
}
