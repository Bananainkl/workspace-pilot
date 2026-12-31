package com.workspacepilot.app.runtime

import android.app.ActivityManager
import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import com.workspacepilot.app.tablet.TabletCapabilitiesPlugin
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * Manages optional on-device engine packs (Codex ARM64 & Hermes Agent Python venv)
 * hosted inside Workspace Pilot's managed PRoot Ubuntu 24.04 rootfs, enforcing Snapdragon 8 Elite
 * RAM-aware concurrency budgets.
 *
 * Channel: `dsh/engines`
 */
class MultiEnginePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var appContext: Context
    private var channel: MethodChannel? = null
    private val executor = Executors.newSingleThreadExecutor()
    private val processes = ConcurrentHashMap<String, Process>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        stopAll()
        channel?.setMethodCallHandler(null)
        channel = null
        executor.shutdownNow()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "inventory" -> result.success(buildInventory())
            "stopEngine" -> {
                val engine = call.argument<String>("engine").orEmpty()
                stopEngine(engine)
                result.success(true)
            }
            "startEngine" -> {
                val engine = call.argument<String>("engine").orEmpty()
                val port = call.argument<Int>("port") ?: defaultPortFor(engine)
                executor.execute {
                    val outcome = try {
                        startEngine(engine, port)
                    } catch (e: Throwable) {
                        mapOf("ok" to false, "error" to (e.message ?: "spawn_failed"))
                    }
                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                        runCatching { result.success(outcome) }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun rootfsDir(): File = File(appContext.filesDir, "runtime/rootfs")

    private fun packRoot(engine: String): File = File(rootfsDir(), "opt/workspace-pilot-engines/$engine")

    private fun isPackInstalled(engine: String): Boolean = when (engine) {
        "dsh" -> rootfsDir().exists()
        "codex" -> File(packRoot("codex"), "codex").exists()
        "hermes" -> File(packRoot("hermes"), "venv/bin/hermes").exists()
        else -> false
    }

    private fun isRunning(engine: String): Boolean {
        val proc = processes[engine] ?: return false
        return proc.isAlive
    }

    private fun totalRamGb(): Int {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return 8
        val info = ActivityManager.MemoryInfo()
        am.getMemoryInfo(info)
        return kotlin.math.ceil(info.totalMem.toDouble() / (1024.0 * 1024.0 * 1024.0)).toInt().coerceAtLeast(4)
    }

    private fun buildInventory(): Map<String, Any?> {
        val ramGb = totalRamGb()
        val concurrencyLimit = TabletCapabilitiesPlugin.recommendedEngineConcurrency(ramGb)
        return mapOf(
            "totalRamGb" to ramGb,
            "concurrencyLimit" to concurrencyLimit,
            "engines" to listOf("dsh", "codex", "hermes").map { id ->
                mapOf(
                    "id" to id,
                    "installed" to isPackInstalled(id),
                    "running" to isRunning(id),
                    "defaultPort" to defaultPortFor(id),
                    "packPath" to packRoot(id).absolutePath,
                )
            },
        )
    }

    private fun startEngine(engine: String, port: Int): Map<String, Any?> {
        if (engine != "codex" && engine != "hermes") {
            return mapOf("ok" to false, "error" to "unsupported_engine")
        }
        if (!isPackInstalled(engine)) {
            return mapOf("ok" to false, "error" to "pack_not_installed")
        }
        if (isRunning(engine)) {
            return mapOf("ok" to true, "endpoint" to endpointFor(engine, port))
        }
        val activeExtras = processes.values.count { it.isAlive }
        val limit = TabletCapabilitiesPlugin.recommendedEngineConcurrency(totalRamGb())
        // Reserve 1 slot for the baseline DSH engine when running on 8GB RAM tablets.
        if (activeExtras + 1 >= limit && limit <= 1) {
            stopAll()
        }
        val scriptName = if (engine == "codex") "launch-codex-app-server.sh" else "launch-hermes-gateway.sh"
        val script = File(packRoot(engine), scriptName)
        if (!script.exists()) {
            return mapOf("ok" to false, "error" to "launcher_missing")
        }
        return try {
            val pb = ProcessBuilder("/system/bin/sh", script.absolutePath)
            val env = pb.environment()
            if (engine == "codex") {
                env["CODEX_PORT"] = port.toString()
            } else {
                env["HERMES_PORT"] = port.toString()
            }
            val logFile = File(appContext.cacheDir, "bla-engine-$engine.log")
            pb.redirectInput(ProcessBuilder.Redirect.from(File("/dev/null")))
            pb.redirectErrorStream(true)
            pb.redirectOutput(ProcessBuilder.Redirect.to(logFile))
            val process = pb.start()
            processes[engine] = process
            mapOf("ok" to true, "endpoint" to endpointFor(engine, port))
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "spawn_failed"))
        }
    }

    private fun stopEngine(engine: String) {
        val proc = processes.remove(engine) ?: return
        runCatching {
            proc.destroy()
            if (!proc.waitFor(1500, java.util.concurrent.TimeUnit.MILLISECONDS)) {
                proc.destroyForcibly()
            }
        }
    }

    private fun stopAll() {
        val snapshot = ArrayList(processes.values)
        processes.clear()
        for (proc in snapshot) {
            runCatching {
                proc.destroy()
                if (!proc.waitFor(1500, java.util.concurrent.TimeUnit.MILLISECONDS)) {
                    proc.destroyForcibly()
                }
            }
        }
    }

    companion object {
        const val CHANNEL = "workspace_pilot/engines"

        private fun defaultPortFor(engine: String): Int = when (engine) {
            "codex" -> 4500
            "hermes" -> 18789
            else -> 3080
        }

        private fun endpointFor(engine: String, port: Int): String = when (engine) {
            "codex" -> "ws://127.0.0.1:$port"
            else -> "http://127.0.0.1:$port"
        }
    }
}
