package com.workspacepilot.app.tablet

import android.app.ActivityManager
import android.content.Context
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.hardware.input.InputManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.view.Display
import android.view.InputDevice
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CopyOnWriteArraySet
import kotlin.math.max
import kotlin.math.min

/**
 * Exposes Xiaomi Pad 8 Pro / Android tablet hardware & HyperOS 3 windowing capabilities to Dart.
 *
 * Channel: `dsh/tablet` (MethodChannel) + `dsh/tablet/events` (EventChannel).
 *
 * Reports:
 * - Physical form factor (screen ratio, logical dp, Xiaomi Pad 8 Pro 3:2 detection)
 * - Windowing mode (fullscreen / split / HyperOS Workstation freeform multi-window)
 * - Active display id, refresh rate, and external USB-C DP Alt Mode displays
 * - Connected hardware keyboard, trackpad/mouse, and Focus Pen / stylus presence
 * - Total RAM tier (GB) for on-device multi-engine concurrency budgeting
 */
class TabletCapabilitiesPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var appContext: Context
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var displayManager: DisplayManager? = null
    private var inputManager: InputManager? = null

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = emitSnapshot("display_added")
        override fun onDisplayRemoved(displayId: Int) = emitSnapshot("display_removed")
        override fun onDisplayChanged(displayId: Int) = emitSnapshot("display_changed")
    }

    private val inputListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) = emitSnapshot("input_added")
        override fun onInputDeviceRemoved(deviceId: Int) = emitSnapshot("input_removed")
        override fun onInputDeviceChanged(deviceId: Int) = emitSnapshot("input_changed")
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(binding.binaryMessenger, EVENTS_CHANNEL).also {
            it.setStreamHandler(this)
        }
        displayManager = appContext.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        inputManager = appContext.getSystemService(Context.INPUT_SERVICE) as? InputManager
        displayManager?.registerDisplayListener(displayListener, mainHandler)
        inputManager?.registerInputDeviceListener(inputListener, mainHandler)
        activeInstances.add(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        activeInstances.remove(this)
        displayManager?.unregisterDisplayListener(displayListener)
        inputManager?.unregisterInputDeviceListener(inputListener)
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        methodChannel = null
        eventChannel = null
        sink = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        emitSnapshot("initial")
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getCapabilities" -> result.success(buildSnapshot("query"))
            else -> result.notImplemented()
        }
    }

    private fun emitSnapshot(reason: String) {
        val target = sink ?: return
        val payload = buildSnapshot(reason)
        mainHandler.post { target.success(payload) }
    }

    private fun buildSnapshot(reason: String): Map<String, Any?> {
        val res = appContext.resources
        val config = res.configuration
        val dm = res.displayMetrics
        val displays = displayManager?.displays ?: emptyArray()
        val externalDisplays = displays
            .filter { it.displayId != Display.DEFAULT_DISPLAY }
            .map { d ->
                val mode = d.mode
                mapOf(
                    "displayId" to d.displayId,
                    "name" to (d.name ?: "External"),
                    "widthPx" to mode.physicalWidth,
                    "heightPx" to mode.physicalHeight,
                    "refreshRate" to mode.refreshRate.toDouble(),
                )
            }

        val currentDisplay = displays.firstOrNull { it.displayId == currentDisplayId }
            ?: displays.firstOrNull { it.displayId == Display.DEFAULT_DISPLAY }
        val currentMode = currentDisplay?.mode
        val maxRefreshRate = currentDisplay?.supportedModes
            ?.filter {
                currentMode == null ||
                    (it.physicalWidth == currentMode.physicalWidth && it.physicalHeight == currentMode.physicalHeight)
            }
            ?.maxOfOrNull { it.refreshRate.toDouble() }
            ?: (currentMode?.refreshRate?.toDouble() ?: 60.0)

        val peripherals = probePeripherals()
        val ramGb = readTotalMemoryGb(appContext)
        val manufacturer = Build.MANUFACTURER.orEmpty()
        val model = Build.MODEL.orEmpty()
        val isHyperOs = isXiaomiHyperOs()
        val aspectRatio = aspectRatio(dm)
        val isThreeByTwo = aspectRatio in 1.44..1.56
        val isXiaomiPad8Pro = manufacturer.equals("Xiaomi", ignoreCase = true) &&
            (model.contains("Pad 8 Pro", ignoreCase = true) ||
                model.contains("25091RP04", ignoreCase = true) ||
                (isThreeByTwo && maxRefreshRate >= 140.0 && dm.widthPixels.coerceAtLeast(dm.heightPixels) >= 3100))

        return mapOf(
            "reason" to reason,
            "manufacturer" to manufacturer,
            "model" to model,
            "device" to Build.DEVICE.orEmpty(),
            "sdkInt" to Build.VERSION.SDK_INT,
            "isHyperOs" to isHyperOs,
            "isXiaomiPad8Pro" to isXiaomiPad8Pro,
            "isThreeByTwo" to isThreeByTwo,
            "aspectRatio" to aspectRatio,
            "inMultiWindow" to inMultiWindowMode,
            "inWorkstationFreeform" to (inMultiWindowMode && isHyperOs),
            "activeDisplayId" to currentDisplayId,
            "currentRefreshRate" to (currentMode?.refreshRate?.toDouble() ?: 60.0),
            "maxRefreshRate" to maxRefreshRate,
            "externalDisplays" to externalDisplays,
            "hasHardwareKeyboard" to (config.keyboard != Configuration.KEYBOARD_NOKEYS || peripherals.hasKeyboard),
            "hasTrackpadOrMouse" to peripherals.hasPointer,
            "hasStylus" to peripherals.hasStylus,
            "totalRamGb" to ramGb,
            "recommendedLocalEngineConcurrency" to recommendedEngineConcurrency(ramGb),
        )
    }

    private data class PeripheralState(
        val hasKeyboard: Boolean,
        val hasPointer: Boolean,
        val hasStylus: Boolean,
    )

    private fun probePeripherals(): PeripheralState {
        var keyboard = false
        var pointer = false
        var stylus = false
        val ids = InputDevice.getDeviceIds()
        for (id in ids) {
            val dev = InputDevice.getDevice(id) ?: continue
            if (dev.isVirtual) continue
            val sources = dev.sources
            if (dev.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC) {
                keyboard = true
            }
            if ((sources and InputDevice.SOURCE_MOUSE) == InputDevice.SOURCE_MOUSE ||
                (sources and InputDevice.SOURCE_TOUCHPAD) == InputDevice.SOURCE_TOUCHPAD
            ) {
                pointer = true
            }
            if ((sources and InputDevice.SOURCE_STYLUS) == InputDevice.SOURCE_STYLUS ||
                (sources and InputDevice.SOURCE_BLUETOOTH_STYLUS) == InputDevice.SOURCE_BLUETOOTH_STYLUS
            ) {
                stylus = true
            }
        }
        return PeripheralState(keyboard, pointer, stylus)
    }

    companion object {
        const val CHANNEL = "workspace_pilot/tablet"
        const val EVENTS_CHANNEL = "workspace_pilot/tablet/events"

        private val activeInstances = CopyOnWriteArraySet<TabletCapabilitiesPlugin>()

        @Volatile
        private var inMultiWindowMode: Boolean = false

        @Volatile
        private var currentDisplayId: Int = Display.DEFAULT_DISPLAY

        /** Called by [com.workspacepilot.app.MainActivity] on window/config/display transitions. */
        fun notifyWindowState(inMultiWindow: Boolean, displayId: Int, reason: String) {
            inMultiWindowMode = inMultiWindow
            currentDisplayId = displayId
            for (plugin in activeInstances) {
                plugin.emitSnapshot(reason)
            }
        }

        internal fun aspectRatio(dm: DisplayMetrics): Double {
            val longSide = max(dm.widthPixels, dm.heightPixels).coerceAtLeast(1)
            val shortSide = min(dm.widthPixels, dm.heightPixels).coerceAtLeast(1)
            return longSide.toDouble() / shortSide.toDouble()
        }

        internal fun recommendedEngineConcurrency(totalRamGb: Int): Int = when {
            totalRamGb >= 12 -> 2
            else -> 1
        }

        private fun readTotalMemoryGb(context: Context): Int {
            val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return 8
            val memInfo = ActivityManager.MemoryInfo()
            am.getMemoryInfo(memInfo)
            val gib = memInfo.totalMem.toDouble() / (1024.0 * 1024.0 * 1024.0)
            return kotlin.math.ceil(gib).toInt().coerceAtLeast(4)
        }

        private fun isXiaomiHyperOs(): Boolean {
            if (!Build.MANUFACTURER.equals("Xiaomi", ignoreCase = true) &&
                !Build.BRAND.equals("Xiaomi", ignoreCase = true) &&
                !Build.BRAND.equals("Redmi", ignoreCase = true)
            ) {
                return false
            }
            return try {
                val clazz = Class.forName("android.os.SystemProperties")
                val get = clazz.getMethod("get", String::class.java, String::class.java)
                val osName = (get.invoke(null, "ro.mi.os.version.name", "") as? String).orEmpty()
                val miuiName = (get.invoke(null, "ro.miui.ui.version.name", "") as? String).orEmpty()
                osName.isNotEmpty() || miuiName.isNotEmpty()
            } catch (_: Exception) {
                true
            }
        }
    }
}
