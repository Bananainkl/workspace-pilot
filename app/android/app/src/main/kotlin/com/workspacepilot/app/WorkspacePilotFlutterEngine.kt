package com.workspacepilot.app

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import com.workspacepilot.app.files.FilesPlugin
import com.workspacepilot.app.links.LinksPlugin
import com.workspacepilot.app.notify.NotifyPlugin
import com.workspacepilot.app.phone.PhonePlugin
import com.workspacepilot.app.remote.RemoteBackgroundService
import com.workspacepilot.app.runtime.RuntimePlugin
import com.workspacepilot.app.share.SharePlugin
import com.workspacepilot.app.shortcuts.ShortcutsPlugin
import com.workspacepilot.app.update.UpdatePlugin
import com.workspacepilot.app.voice.VoicePlugin

/** Activity and the companion service own leases on this same process engine. */
object WorkspacePilotFlutterEngine {
    const val ENGINE_ID = "dsh-main"

    @Synchronized
    fun getOrCreate(context: Context): FlutterEngine {
        val cache = FlutterEngineCache.getInstance()
        cache.get(ENGINE_ID)?.let { return it }
        val appContext = context.applicationContext
        return FlutterEngine(appContext).also { engine ->
            val runtime = RuntimePlugin()
            engine.plugins.add(runtime)
            engine.plugins.add(PhonePlugin())
            engine.plugins.add(NotifyPlugin())
            engine.plugins.add(FilesPlugin())
            engine.plugins.add(LinksPlugin())
            engine.plugins.add(UpdatePlugin())
            engine.plugins.add(VoicePlugin())
            engine.plugins.add(SharePlugin())
            engine.plugins.add(ShortcutsPlugin())
            engine.plugins.add(com.workspacepilot.app.diagnostics.DiagnosticsPlugin())
            engine.plugins.add(com.workspacepilot.app.media.MediaPlugin())
            engine.plugins.add(com.workspacepilot.app.media.MediaVideoPlugin())
            engine.plugins.add(com.workspacepilot.app.icons.LauncherIconPlugin())
            engine.plugins.add(com.workspacepilot.app.theme.DynamicColorPlugin())
            engine.plugins.add(com.workspacepilot.app.feel.FeelPlugin())
            engine.plugins.add(com.workspacepilot.app.performance.PerformancePlugin())
            engine.plugins.add(com.workspacepilot.app.pet.PetOverlayPlugin())
            engine.plugins.add(com.workspacepilot.app.islands.IslandsPlugin())
            engine.plugins.add(com.workspacepilot.app.nativemedia.NativeMediaPlugin())
            engine.plugins.add(com.workspacepilot.app.nativefiles.NativeFilesPlugin())
            engine.plugins.add(com.workspacepilot.app.web.WebFilesPlugin())
            engine.plugins.add(com.workspacepilot.app.web.AgentBrowserPlugin())
            engine.plugins.add(com.workspacepilot.app.launch.LaunchPlugin())
            engine.plugins.add(com.workspacepilot.app.launch.LaunchClipPlugin())
            engine.plugins.add(com.workspacepilot.app.icons.PictureShortcutPlugin())
            engine.plugins.add(com.workspacepilot.app.usage.UsagePlugin())
            engine.plugins.add(com.workspacepilot.app.companion.CompanionVoicePlugin())
            engine.plugins.add(com.workspacepilot.app.speech.SpeechPlugin())
            engine.plugins.add(com.workspacepilot.app.companion.CompanionWidgetPlugin())
            engine.plugins.add(com.workspacepilot.app.companion.CompanionReminderPlugin())
            engine.plugins.add(com.workspacepilot.app.companion.CompanionMapPlugin())
            engine.plugins.add(com.workspacepilot.app.companion.CompanionEmbeddingPlugin())
            engine.plugins.add(com.workspacepilot.app.companion.CompanionNoticesPlugin())
            engine.plugins.add(com.workspacepilot.app.companion.CompanionAlwaysOnPlugin())
            engine.plugins.add(com.workspacepilot.app.tablet.TabletCapabilitiesPlugin())
            engine.plugins.add(com.workspacepilot.app.tablet.DragDropPlugin())
            engine.plugins.add(com.workspacepilot.app.runtime.MultiEnginePlugin())
            engine.plugins.add(com.workspacepilot.app.security.BiometricGatePlugin())
            // A disconnect can arrive after MainActivity has detached from this cached engine.
            MethodChannel(
                engine.dartExecutor.binaryMessenger, "com.workspacepilot.app/remote_background",
            ).setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestRemoteLocation" -> runtime.requestRemoteLocation(result)
                    "setRemoteActive", "setRemoteAudio", "setRemoteLocation" -> {
                        val enabled = call.arguments as? Boolean
                        if (enabled == null) {
                            result.error("bad_args", "Expected a boolean", null)
                        } else {
                            when (call.method) {
                                "setRemoteActive" -> RemoteBackgroundService.setRemoteActive(appContext, enabled)
                                "setRemoteAudio" -> RemoteBackgroundService.setRemoteAudio(enabled)
                                "setRemoteLocation" -> RemoteBackgroundService.setRemoteLocation(enabled)
                            }
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
            engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
            cache.put(ENGINE_ID, engine)
        }
    }

}
