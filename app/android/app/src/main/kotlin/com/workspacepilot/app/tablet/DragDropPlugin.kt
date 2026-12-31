package com.workspacepilot.app.tablet

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.view.DragEvent
import android.view.View
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors

/**
 * Receives cross-window and Xiaomi HyperConnect drag-and-drop payloads (files, images, text)
 * on the root Flutter view and forwards staged paths + hover coordinates to Dart.
 *
 * Channel: `dsh/drag_drop/events` (EventChannel).
 */
class DragDropPlugin : FlutterPlugin, EventChannel.StreamHandler {
    private lateinit var appContext: Context
    private var eventChannel: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        eventChannel = EventChannel(binding.binaryMessenger, EVENTS_CHANNEL).also {
            it.setStreamHandler(this)
        }
        activeInstances.add(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        activeInstances.remove(this)
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        sink = null
        ioExecutor.shutdownNow()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    private fun emit(event: Map<String, Any?>) {
        val target = sink ?: return
        mainHandler.post { target.success(event) }
    }

    private fun handleDrop(activity: Activity, event: DragEvent) {
        val clip = event.clipData ?: return
        val permissions = runCatching { activity.requestDragAndDropPermissions(event) }.getOrNull()
        val items = try {
            collectClipItems(clip)
        } catch (_: Throwable) {
            runCatching { permissions?.release() }
            return
        }
        val x = event.x.toDouble()
        val y = event.y.toDouble()
        val density = activity.resources.displayMetrics.density.toDouble().coerceAtLeast(1.0)

        ioExecutor.execute {
            try {
                val stagedFiles = mutableListOf<Map<String, Any?>>()
                val texts = mutableListOf<String>()
                for (item in items) {
                    if (item.uri != null) {
                        stageUri(item.uri)?.let { stagedFiles.add(it) }
                    } else if (!item.text.isNullOrBlank()) {
                        texts.add(item.text)
                    }
                }
                emit(
                    mapOf(
                        "type" to "drop",
                        "x" to (x / density),
                        "y" to (y / density),
                        "files" to stagedFiles,
                        "texts" to texts,
                    ),
                )
            } catch (_: Throwable) {
                // Ignore malformed cross-window drops instead of crashing the host process.
            } finally {
                runCatching { permissions?.release() }
            }
        }
    }

    private data class RawClipItem(val uri: Uri?, val text: String?)

    private fun collectClipItems(clip: ClipData): List<RawClipItem> {
        val out = mutableListOf<RawClipItem>()
        for (i in 0 until clip.itemCount) {
            val item = clip.getItemAt(i)
            out.add(RawClipItem(uri = item.uri, text = item.text?.toString()))
        }
        return out
    }

    private fun stageUri(uri: Uri): Map<String, Any?>? {
        val resolver = appContext.contentResolver
        val mime = resolver.getType(uri) ?: "application/octet-stream"
        val displayName = resolveDisplayName(uri) ?: "dropped-${UUID.randomUUID().toString().take(8)}"
        val safeName = displayName.replace(Regex("[/\\\\:*?\"<>|\\r\\n]"), "_").take(120)
        val stagingDir = File(appContext.cacheDir, "workspace_pilot_drag_drop").apply { mkdirs() }
        pruneStagingDir(stagingDir)
        val target = File(stagingDir, "${System.currentTimeMillis()}-$safeName")
        return try {
            var copiedBytes = 0L
            resolver.openInputStream(uri)?.use { input ->
                FileOutputStream(target).use { output ->
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        copiedBytes += read
                        if (copiedBytes > MAX_DROP_FILE_BYTES) {
                            output.close()
                            target.delete()
                            return null
                        }
                        output.write(buffer, 0, read)
                    }
                }
            } ?: return null
            mapOf(
                "path" to target.absolutePath,
                "name" to safeName,
                "mimeType" to mime,
                "sizeBytes" to copiedBytes,
            )
        } catch (_: Exception) {
            target.delete()
            null
        }
    }

    private fun pruneStagingDir(dir: File) {
        runCatching {
            val cutoff = System.currentTimeMillis() - 24L * 60L * 60L * 1000L
            val files = dir.listFiles()?.filter { it.isFile }?.sortedByDescending { it.lastModified() } ?: return
            for ((idx, file) in files.withIndex()) {
                if (idx >= 8 || file.lastModified() < cutoff) {
                    file.delete()
                }
            }
        }
    }

    private fun resolveDisplayName(uri: Uri): String? {
        return try {
            appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        } catch (_: Exception) {
            uri.lastPathSegment
        }
    }

    companion object {
        const val EVENTS_CHANNEL = "workspace_pilot/drag_drop/events"
        private const val MAX_DROP_FILE_BYTES = 64L * 1024L * 1024L

        private val activeInstances = CopyOnWriteArraySet<DragDropPlugin>()

        /** Attaches the cross-window drag listener to the Activity's root view. */
        fun attach(activity: Activity, rootView: View) {
            val density = activity.resources.displayMetrics.density.toDouble().coerceAtLeast(1.0)
            rootView.setOnDragListener { _, event ->
                when (event.action) {
                    DragEvent.ACTION_DRAG_STARTED -> {
                        broadcast(mapOf("type" to "started"))
                        true
                    }
                    DragEvent.ACTION_DRAG_ENTERED -> {
                        broadcast(
                            mapOf(
                                "type" to "entered",
                                "x" to (event.x.toDouble() / density),
                                "y" to (event.y.toDouble() / density),
                            ),
                        )
                        true
                    }
                    DragEvent.ACTION_DRAG_LOCATION -> {
                        broadcast(
                            mapOf(
                                "type" to "location",
                                "x" to (event.x.toDouble() / density),
                                "y" to (event.y.toDouble() / density),
                            ),
                        )
                        true
                    }
                    DragEvent.ACTION_DRAG_EXITED -> {
                        broadcast(mapOf("type" to "exited"))
                        true
                    }
                    DragEvent.ACTION_DROP -> {
                        val plugin = activeInstances.firstOrNull()
                        if (plugin != null) {
                            plugin.handleDrop(activity, event)
                            true
                        } else {
                            false
                        }
                    }
                    DragEvent.ACTION_DRAG_ENDED -> {
                        broadcast(mapOf("type" to "ended", "result" to event.result))
                        true
                    }
                    else -> false
                }
            }
        }

        private fun broadcast(payload: Map<String, Any?>) {
            for (plugin in activeInstances) {
                plugin.emit(payload)
            }
        }
    }
}
