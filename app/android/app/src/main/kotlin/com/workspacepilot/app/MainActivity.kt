package com.workspacepilot.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.HandoffActivityData
import android.app.HandoffActivityDataRequestInfo
import android.app.HandoffActivityParams
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.Settings
import androidx.annotation.RequiresApi
import android.view.Display
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import com.workspacepilot.app.companion.CompanionAssistant
import com.workspacepilot.app.launch.LaunchScreen
import com.workspacepilot.app.launch.LaunchThemeSync
import com.workspacepilot.app.remote.RemoteBackgroundService
import com.workspacepilot.app.runtime.AndroidBackgroundProtection
import com.workspacepilot.app.runtime.LaunchStart
import com.workspacepilot.app.tablet.DragDropPlugin
import com.workspacepilot.app.tablet.TabletCapabilitiesPlugin
import com.workspacepilot.app.text.CachedTextActions
import java.lang.ref.WeakReference
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    private var appChannel: MethodChannel? = null
    private val assistantMain = Handler(Looper.getMainLooper())
    private var assistantYield: MethodChannel.Result? = null
    private val assistantYieldTimeout = Runnable { finishAssistantYield(false) }

    /** The selection toolbar's text actions, asked of the engine once (see [CachedTextActions]). */
    private var textActions: CachedTextActions? = null

    /**
     * One engine per process, outliving this activity: swiping the app away from recents keeps
     * Dart running, and with it the event subscriptions behind turn-finished / needs-you
     * notifications. Plugins are registered once, with the engine.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine = WorkspacePilotFlutterEngine.getOrCreate(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    /**
     * This activity's own <meta-data> (normal theme, Flutter deep linking off), whichever launcher
     * alias opened it: Flutter reads it for getComponentName(), which is the alias — that has
     * none of it, and is disabled once the user picks another 桌面图标 (icons/).
     */
    override fun getMetaData(): Bundle? =
        packageManager.getActivityInfo(ComponentName(this, MainActivity::class.java), PackageManager.GET_META_DATA).metaData

    override fun onCreate(savedInstanceState: Bundle?) {
        // 「打开 App 时自动启动」: DSH boots while Flutter starts, not after its first frame.
        LaunchStart.onActivityCreate(this)
        // 启动画面: the first activity of a cold start hands the system's launch window to Dart's.
        LaunchScreen.onActivityCreate(this, coldDart = FlutterEngineCache.getInstance().get(ENGINE_ID) == null)
        // Recreated, or reopened from recents: the launch intent is an old notification tap or
        // link that was handled back then. Don't let the plugins route it again.
        if (savedInstanceState != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) {
            intent.action = Intent.ACTION_MAIN
            intent.replaceExtras(Bundle())
        }
        super.onCreate(savedInstanceState)
        // Android 15-17 full edge-to-edge: transparent system bars, no OEM scrim, full cutout flow.
        @Suppress("DEPRECATION")
        run {
            window.statusBarColor = Color.TRANSPARENT
            window.navigationBarColor = Color.TRANSPARENT
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            }
        }
        current = WeakReference(this)
        // After LaunchScreen read what this launch's splash showed: the next ones show the icon
        // (and launch screen) chosen now (Android 13+).
        LaunchThemeSync.sync(this)
        // Xiaomi Pad 8 Pro / HyperOS 3: accept cross-window & HyperConnect drag-and-drop.
        DragDropPlugin.attach(this, window.decorView)
        // Android 17 (API 37): opt into Continue On / Handoff across Pixel phone & tablet taskbars.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.CINNAMON_BUN) {
            Api37Handoff.enable(this)
        }
        syncTabletWindowState("create")
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // Light / dark: a custom launch screen's plain splash colour (the page's) may change with it.
        LaunchThemeSync.sync(this)
        // The language: other apps' text actions are named in it.
        textActions?.forget()
        syncTabletWindowState("config")
        applyRefreshRate()
    }

    override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration) {
        super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
        syncTabletWindowState("multi_window")
        applyRefreshRate()
    }

    private fun currentActivityDisplay(): Display? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay
        }

    private fun syncTabletWindowState(reason: String) {
        val displayId = currentActivityDisplay()?.displayId ?: Display.DEFAULT_DISPLAY
        TabletCapabilitiesPlugin.notifyWindowState(isInMultiWindowMode, displayId, reason)
    }

    override fun onStart() {
        super.onStart()
        RemoteBackgroundService.onHostStarted(applicationContext)
        AndroidBackgroundProtection.get(this).setAppVisible(true)
    }

    override fun onStop() {
        RemoteBackgroundService.onHostStopped()
        AndroidBackgroundProtection.get(this).setAppVisible(false)
        super.onStop()
        finishAssistantYield(true)
    }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        val action = ev.actionMasked
        if (
            (action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_POINTER_DOWN) &&
            inForeground &&
            refreshMode != "system" &&
            !framesActive
        ) {
            framesActive = true
            applyRefreshRate()
        }
        return super.dispatchTouchEvent(ev)
    }

    override fun onResume() {
        super.onResume()
        com.workspacepilot.app.companion.CompanionNotices.get(this).refreshBinding()
        com.workspacepilot.app.phone.background.BackgroundControl.get(applicationContext).restoreKeptChannel()
        inForeground = true
        // Another app may have been changed meanwhile.
        textActions?.forget()
        // Coming back counts as activity: the first frames may not be scheduled yet.
        framesActive = true
        syncTabletWindowState("resume")
        applyRefreshRate()
    }

    /**
     * The window's preferred display mode, from the in-app refresh-rate setting.
     *
     * `preferredDisplayModeId = 0` means "no preference": the system picks, and its own
     * refresh-rate setting and power saving still decide. Apps that never ask stay at 60 or
     * 90 Hz on some 120/144 Hz devices (OriginOS, HyperOS, ColorOS); once an app does ask,
     * those systems show their per-app switch as an in-app setting – hence the setting in 设置 › 性能.
     *
     * Uses the display hosting this Activity (API 30+) so USB-C DP Alt Mode external monitors
     * on Xiaomi Pad 8 Pro vote against the active monitor's supported modes instead of the
     * internal display's modes.
     *
     * auto: fastest mode while Flutter is producing frames, released after the last one.
     * max: pinned. system: never declared.
     */
    private fun applyRefreshRate() {
        val view = flutterSurfaceView(findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID))
        // Android 15-17 (API 35-37) Adaptive Refresh Rate (ARR): vote HIGH while active or in max
        // mode, and NO_PREFERENCE (never NORMAL, which explicitly votes 60 Hz) when idle in auto.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            val category = when {
                refreshMode == "max" -> View.REQUESTED_FRAME_RATE_CATEGORY_HIGH
                refreshMode == "system" -> View.REQUESTED_FRAME_RATE_CATEGORY_DEFAULT
                framesActive -> View.REQUESTED_FRAME_RATE_CATEGORY_HIGH
                else -> View.REQUESTED_FRAME_RATE_CATEGORY_NO_PREFERENCE
            }
            Api35Arr.apply(view ?: window.decorView, category)
        }
        // Keep preferredDisplayModeId pinned across foreground auto mode so idle/touch transitions
        // never re-trigger WindowManagerService.relayoutWindow(); let Surface.setFrameRate drive VRR.
        val pinWindowHigh = inForeground && refreshMode != "system"
        val wantHigh = refreshMode == "max" || (refreshMode != "system" && framesActive)
        val display = if (pinWindowHigh) currentActivityDisplay() else null
        val now = display?.mode
        val sameResModes = if (display != null && now != null) {
            display.supportedModes.filter {
                it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight
            }
        } else {
            emptyList()
        }
        val want = if (pinWindowHigh && sameResModes.isNotEmpty()) {
            val prefer120 = display != null && hyperOs120FallbackDisplayId == display.displayId
            val mode120 = sameResModes.filter { it.refreshRate in 115f..125f }.maxByOrNull { it.refreshRate }
            if (prefer120 && mode120 != null) {
                mode120
            } else {
                sameResModes.maxByOrNull { it.refreshRate }
            }
        } else {
            null
        }
        val target = want?.modeId ?: 0
        if (window.attributes.preferredDisplayModeId != target) {
            window.attributes = window.attributes.apply { preferredDisplayModeId = target }
        }
        assistantMain.removeCallbacks(verifyDisplayModeRunnable)
        if (
            pinWindowHigh &&
            Build.MANUFACTURER.equals("Xiaomi", ignoreCase = true) &&
            want != null &&
            want.refreshRate > 125f &&
            sameResModes.any { it.refreshRate in 115f..125f }
        ) {
            assistantMain.postDelayed(verifyDisplayModeRunnable, 450L)
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || view == null) return
        if (view !== votedView) {
            votedView?.holder?.removeCallback(votedSurfaceCallback)
            votedView = view
            // Coming back from the background, onResume runs before the surface is made again.
            view.holder.addCallback(votedSurfaceCallback)
        }
        val surface = view.holder.surface
        if (surface.isValid) {
            val surfaceRate = if (wantHigh && want != null) want.refreshRate else 0f
            surface.setFrameRate(surfaceRate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
        }
    }

    private fun verifyHyperOsDisplayMode() {
        if (!inForeground || refreshMode == "system") return
        val display = currentActivityDisplay() ?: return
        val activeHz = display.mode.refreshRate
        if (activeHz < 115f && hyperOs120FallbackDisplayId != display.displayId) {
            hyperOs120FallbackDisplayId = display.displayId
            applyRefreshRate()
        }
    }

    @RequiresApi(Build.VERSION_CODES.CINNAMON_BUN)
    override fun onHandoffActivityDataRequested(
        requestInfo: HandoffActivityDataRequestInfo,
    ): HandoffActivityData = Api37Handoff.buildData(this, handoffSessionId, handoffSessionTitle)

    /** Flutter's SurfaceView, which [applyRefreshRate] also votes on. */
    private var votedView: SurfaceView? = null
    private val votedSurfaceCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) = applyRefreshRate()
        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
        override fun surfaceDestroyed(holder: SurfaceHolder) {}
    }
    private var hyperOs120FallbackDisplayId: Int = Display.INVALID_DISPLAY
    private val verifyDisplayModeRunnable = Runnable { verifyHyperOsDisplayMode() }

    private fun flutterSurfaceView(view: View?): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                flutterSurfaceView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    override fun onPause() {
        inForeground = false
        framesActive = false
        assistantMain.removeCallbacks(verifyDisplayModeRunnable)
        applyRefreshRate()
        super.onPause()
    }

    private fun finishAssistantYield(stopped: Boolean) {
        assistantMain.removeCallbacks(assistantYieldTimeout)
        assistantYield?.success(stopped)
        assistantYield = null
    }

    /** Per activity: the handler acts on this activity, so it goes with it (see [cleanUpFlutterEngine]). */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        textActions = CachedTextActions.install(flutterEngine)
        appChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace_pilot/app")
        appChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "getTimeZoneId" -> result.success(TimeZone.getDefault().id)
                "companionAssistantStatus" -> result.success(mapOf(
                    "selected" to CompanionAssistant.selected(this),
                    "sharePage" to CompanionAssistant.sharePage(this),
                    "calendarAllowed" to (checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED),
                ))
                "requestCompanionCalendar" -> {
                    requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), CALENDAR_PERMISSION_REQUEST)
                    result.success(null)
                }
                "openCompanionPermissions" -> {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
                    result.success(null)
                }
                "configureCompanionAssistantPage" -> {
                    CompanionAssistant.setSharePage(this, (call.arguments as? Boolean) ?: false)
                    result.success(null)
                }
                "openCompanionAssistantSettings" -> result.success(CompanionAssistant.openSettings(this))
                "yieldCompanionAssistant" -> {
                    if (!inForeground) {
                        result.success(true)
                    } else {
                        finishAssistantYield(false)
                        assistantYield = result
                        if (moveTaskToBack(true)) assistantMain.postDelayed(assistantYieldTimeout, 2_000)
                        else finishAssistantYield(false)
                    }
                }
                "initializePairingScanner" -> {
                    try {
                        com.workspacepilot.app.mlkit.MlKitRuntime.initialize(applicationContext)
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("scanner_initialization_failed", "The barcode scanner could not be initialized", null)
                    }
                }
                // A browser sign-in finished (a Custom Tab on top of this task): clearing down
                // to this activity closes the tab and shows the app again.
                // 设置 → 性能 → 刷新率: auto | max | system, and whether Flutter is drawing.
                "setRefreshRateMode" -> {
                    when (call.argument<String>("mode")) {
                        "auto", "max", "system" -> refreshMode = call.argument<String>("mode")!!
                    }
                    applyRefreshRate()
                    result.success(null)
                }
                "setFrameActive" -> {
                    framesActive = call.argument<Boolean>("active") ?: framesActive
                    applyRefreshRate()
                    result.success(null)
                }
                "bringToFront" -> {
                    startActivity(
                        Intent(this, MainActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    )
                    result.success(null)
                }
                "setHandoffSession" -> {
                    handoffSessionId = call.argument<String>("sessionId")?.takeIf { it.isNotBlank() }
                    handoffSessionTitle = call.argument<String>("title")?.takeIf { it.isNotBlank() }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        assistantMain.removeCallbacks(verifyDisplayModeRunnable)
        finishAssistantYield(false)
        votedView?.holder?.removeCallback(votedSurfaceCallback)
        votedView = null
        appChannel?.setMethodCallHandler(null)
        appChannel = null
        textActions = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        assistantMain.removeCallbacks(verifyDisplayModeRunnable)
        finishAssistantYield(false)
        votedView?.holder?.removeCallback(votedSurfaceCallback)
        votedView = null
        if (current?.get() === this) {
            current = null
        }
        super.onDestroy()
    }

    // Back on the home screen sends the app to the background instead of finishing the activity
    // (Android 12's default for launcher roots): coming back finds it as it was.
    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)

    /** Flutter produced a frame recently (see RefreshRateService): auto mode follows it. */
    private var framesActive = true

    companion object {
        private const val ENGINE_ID = "dsh-main"
        private const val CALENDAR_PERMISSION_REQUEST = 441

        /** 设置 › 性能 › 刷新率; the Flutter side owns the stored choice. */
        private var refreshMode = "auto"

        /** The app is on screen (resumed). */
        @Volatile var inForeground = false
            private set

        /** The activity now, for what needs one later (the splash theme of the next launches). */
        @Volatile var current: WeakReference<MainActivity>? = null
            private set

        /** Active conversation metadata advertised to Android 17 Handoff / Continue On. */
        @Volatile private var handoffSessionId: String? = null
        @Volatile private var handoffSessionTitle: String? = null
    }

    @RequiresApi(Build.VERSION_CODES.VANILLA_ICE_CREAM)
    private object Api35Arr {
        private var lastView: WeakReference<View>? = null
        private var lastCategory: Float = Float.NaN

        fun apply(target: View, category: Float) {
            if (lastView?.get() === target && lastCategory == category) return
            lastView = WeakReference(target)
            lastCategory = category
            runCatching { target.requestedFrameRate = category }
        }
    }

    @RequiresApi(Build.VERSION_CODES.CINNAMON_BUN)
    private object Api37Handoff {
        @SuppressLint("NewApi")
        fun enable(activity: MainActivity) {
            runCatching {
                activity.setHandoffEnabled(true, HandoffActivityParams.Builder().build())
            }
        }

        @SuppressLint("NewApi")
        fun buildData(activity: MainActivity, sessionId: String?, title: String?): HandoffActivityData {
            val extras = PersistableBundle().apply {
                sessionId?.let { putString("sessionId", it) }
                title?.let { putString("title", it) }
            }
            val builder = HandoffActivityData.Builder(ComponentName(activity, MainActivity::class.java))
                .setExtras(extras)
            sessionId?.let { id ->
                builder.setFallbackUri(Uri.parse("workspacepilot://session/${Uri.encode(id)}"))
            }
            return builder.build()
        }
    }
}
