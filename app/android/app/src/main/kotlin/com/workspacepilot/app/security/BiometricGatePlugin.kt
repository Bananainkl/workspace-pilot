package com.workspacepilot.app.security

import android.app.KeyguardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Android Biometric / Device Credential gate (modeled after `Hy4ri/hermes-mobile`)
 * using framework APIs directly (API 28+ BiometricPrompt, zero extra Gradle dependency).
 *
 * Channel: `dsh/biometric`
 */
class BiometricGatePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var appContext: Context
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        activeSignal?.cancel()
        activeSignal = null
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> result.success(isBiometricOrCredentialAvailable())
            "authenticate" -> {
                val title = call.argument<String>("title") ?: "Workspace Pilot 安全验证"
                val subtitle = call.argument<String>("subtitle") ?: "请验证指纹或设备锁屏密码以继续"
                authenticate(title, subtitle, result)
            }
            else -> result.notImplemented()
        }
    }

    private fun isBiometricOrCredentialAvailable(): Boolean {
        val kg = appContext.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        val secureLock = kg?.isDeviceSecure == true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bm = appContext.getSystemService(Context.BIOMETRIC_SERVICE) as? BiometricManager
            val can = bm?.canAuthenticate(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
            return can == BiometricManager.BIOMETRIC_SUCCESS || secureLock
        }
        return secureLock
    }

    private fun authenticate(title: String, subtitle: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            result.success(mapOf("authenticated" to false, "reason" to "unsupported_sdk"))
            return
        }
        val settled = AtomicBoolean(false)
        fun finish(authenticated: Boolean, reason: String? = null) {
            if (settled.compareAndSet(false, true)) {
                result.success(
                    mapOf(
                        "authenticated" to authenticated,
                        if (reason != null) "reason" to reason else "reason" to "ok",
                    ),
                )
            }
        }
        try {
            val host = com.workspacepilot.app.MainActivity.current?.get()
                ?.takeIf { !it.isFinishing && !it.isDestroyed } ?: appContext
            val builder = BiometricPrompt.Builder(host)
                .setTitle(title)
                .setSubtitle(subtitle)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setAllowedAuthenticators(
                    BiometricManager.Authenticators.BIOMETRIC_STRONG or
                        BiometricManager.Authenticators.DEVICE_CREDENTIAL,
                )
            } else {
                @Suppress("DEPRECATION")
                builder.setNegativeButton("取消", appContext.mainExecutor) { _, _ -> finish(false, "cancelled") }
            }
            activeSignal?.cancel()
            val signal = CancellationSignal()
            activeSignal = signal
            val prompt = builder.build()
            prompt.authenticate(
                signal,
                appContext.mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(res: BiometricPrompt.AuthenticationResult?) {
                        if (activeSignal === signal) activeSignal = null
                        finish(true, "ok")
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                        if (activeSignal === signal) activeSignal = null
                        finish(false, errString?.toString() ?: "error_$errorCode")
                    }

                    override fun onAuthenticationFailed() {
                        // Framework allows retries until lockout or cancellation.
                    }
                },
            )
        } catch (e: Exception) {
            activeSignal = null
            finish(false, e.message ?: "prompt_failed")
        }
    }

    private var activeSignal: CancellationSignal? = null

    companion object {
        const val CHANNEL = "workspace_pilot/biometric"
    }
}
