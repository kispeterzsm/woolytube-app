package com.woolytube.woolytube

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Rect
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel

/**
 * The app's own platform channels, scoped to the Flutter engine rather than
 * to MainActivity.
 *
 * The app engine is audio_service's cached engine and outlives the activity.
 * Handlers installed by the activity kept the destroyed activity reachable
 * and called into it; these handlers only hold the application context and
 * reach the activity through [MainActivity.current] when one is alive.
 *
 * The call-state channel lives here too, so "Pause while the phone rings"
 * keeps working with the screen locked and the activity closed.
 *
 * The audio-route channel lives here too, so an unplug pauses playback
 * whether or not WoolyTube holds audio focus, and Dart can ask whether
 * headphones are connected.
 */
class WoolyTubeAppPlugin : FlutterPlugin {
    companion object {
        private const val BACKGROUND_CHANNEL = "com.woolytube/background"
        private const val APP_UPDATE_CHANNEL = "com.woolytube/app_update"
        const val PLAYBACK_CHANNEL = "com.woolytube/playback"
        const val CALL_STATE_CHANNEL = "com.woolytube/call_state"
        const val AUDIO_ROUTE_CHANNEL = "com.woolytube/audio_route"
    }

    private var backgroundChannel: MethodChannel? = null
    private var appUpdateChannel: MethodChannel? = null

    /** Dart's picture-in-picture handler (PictureInPictureService). */
    var playbackChannel: MethodChannel? = null
        private set

    /** Dart's call-state watcher (PlatformPhoneCallStates). */
    private var callStateChannel: MethodChannel? = null
    private var callStateMonitor: CallStateMonitor? = null

    /** Dart's becoming-noisy listener (PlatformBecomingNoisyEvents). */
    private var audioRouteChannel: MethodChannel? = null
    private var noisyReceiver: BroadcastReceiver? = null

    private var scope: CoroutineScope? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context: Context = binding.applicationContext
        val pluginScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        scope = pluginScope
        val installer = AppUpdateInstaller(context)

        backgroundChannel = MethodChannel(binding.binaryMessenger, BACKGROUND_CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "scheduleAutoUpdate" -> {
                        val arguments = call.arguments as? Map<*, *>
                        val allowMobileData =
                            arguments?.get("allowMobileData") as? Boolean ?: false
                        try {
                            AutoUpdateWorker.schedule(context, allowMobileData)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("SCHEDULE_ERROR", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }

        appUpdateChannel = MethodChannel(binding.binaryMessenger, APP_UPDATE_CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "downloadAndInstallApk" ->
                        installer.downloadAndInstall(
                            call.arguments as? Map<*, *>,
                            result,
                            pluginScope
                        )
                    "getSupportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                    else -> result.notImplemented()
                }
            }
        }

        playbackChannel = MethodChannel(binding.binaryMessenger, PLAYBACK_CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "updatePictureInPicture" -> {
                        PipState.update(call.arguments as? Map<*, *>)
                        MainActivity.current?.applyPictureInPictureState()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        val monitor = CallStateMonitor(context) { state ->
            callStateChannel?.invokeMethod("callStateChanged", state)
        }
        callStateMonitor = monitor
        callStateChannel = MethodChannel(binding.binaryMessenger, CALL_STATE_CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> result.success(monitor.start())
                    "stop" -> {
                        monitor.stop()
                        result.success(null)
                    }
                    "hasPermission" -> result.success(monitor.hasPermission())
                    else -> result.notImplemented()
                }
            }
        }

        // audio_session only hears ACTION_AUDIO_BECOMING_NOISY while it holds
        // audio focus, which it never does with "Pause when other apps play
        // sound" off; this receiver makes an unplug pause playback (and
        // cancel a resume after a call) either way. The broadcast is
        // protected and sent by the system, which passes the not-exported
        // check, as for MainActivity's picture-in-picture actions.
        // Android drops the broadcast while nothing plays and no app holds
        // focus, as during a vibrate or silent ring that paused playback;
        // "hasHeadsetOutput" covers that case before a resume after a call.
        audioRouteChannel = MethodChannel(binding.binaryMessenger, AUDIO_ROUTE_CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasHeadsetOutput" -> result.success(hasHeadsetOutput(context))
                    else -> result.notImplemented()
                }
            }
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                // Runs on the main thread, where invokeMethod belongs.
                if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                    audioRouteChannel?.invokeMethod("becomingNoisy", null)
                }
            }
        }
        ContextCompat.registerReceiver(
            context,
            receiver,
            IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        noisyReceiver = receiver
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        backgroundChannel?.setMethodCallHandler(null)
        appUpdateChannel?.setMethodCallHandler(null)
        playbackChannel?.setMethodCallHandler(null)
        callStateMonitor?.stop()
        callStateChannel?.setMethodCallHandler(null)
        callStateMonitor = null
        callStateChannel = null
        noisyReceiver?.let {
            try {
                binding.applicationContext.unregisterReceiver(it)
            } catch (e: IllegalArgumentException) {
                // Never registered.
            }
        }
        noisyReceiver = null
        audioRouteChannel?.setMethodCallHandler(null)
        audioRouteChannel = null
        backgroundChannel = null
        appUpdateChannel = null
        playbackChannel = null
        scope?.cancel()
        scope = null
    }
}

/**
 * The outputs whose loss Android reports as ACTION_AUDIO_BECOMING_NOISY:
 * headphones, Bluetooth audio, USB audio and the like. HDMI and docks are
 * left out, as they are rarely private listening.
 *
 * Constants newer than minSdk are compile-time ints that older phones
 * simply never report.
 */
@SuppressLint("InlinedApi")
private val HEADSET_OUTPUT_TYPES = setOf(
    AudioDeviceInfo.TYPE_WIRED_HEADSET,
    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
    AudioDeviceInfo.TYPE_LINE_ANALOG,
    AudioDeviceInfo.TYPE_LINE_DIGITAL,
    AudioDeviceInfo.TYPE_USB_HEADSET,
    AudioDeviceInfo.TYPE_USB_DEVICE,
    AudioDeviceInfo.TYPE_USB_ACCESSORY,
    AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
    AudioDeviceInfo.TYPE_HEARING_AID,
    AudioDeviceInfo.TYPE_BLE_HEADSET,
    AudioDeviceInfo.TYPE_BLE_SPEAKER,
    AudioDeviceInfo.TYPE_BLE_BROADCAST,
)

/**
 * Whether headphones or another output from [HEADSET_OUTPUT_TYPES] is
 * connected, for "Pause while the phone rings": during a vibrate or silent
 * ring nothing plays and nothing may hold audio focus, and Android then drops
 * ACTION_AUDIO_BECOMING_NOISY, so Dart compares the outputs before resuming.
 * Null when Android cannot tell.
 */
private fun hasHeadsetOutput(context: Context): Boolean? {
    val audioManager = context.getSystemService(AudioManager::class.java) ?: return null
    return try {
        audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .any { it.type in HEADSET_OUTPUT_TYPES }
    } catch (e: RuntimeException) {
        null
    }
}

/**
 * What Dart last said about picture-in-picture. Kept outside the activity so
 * a recreated activity starts with the current state.
 */
object PipState {
    @Volatile
    var videoActive = false
        private set

    @Volatile
    var playing = false
        private set

    @Volatile
    var aspectRatio = 16.0 / 9.0
        private set

    /** Where the video is drawn, in window pixels, when Dart knows it. */
    @Volatile
    var sourceRect: Rect? = null
        private set

    fun update(args: Map<*, *>?) {
        videoActive = args?.get("videoActive") as? Boolean ?: false
        playing = args?.get("playing") as? Boolean ?: false
        aspectRatio = (args?.get("aspectRatio") as? Number)?.toDouble()
            ?.takeIf { it.isFinite() && it > 0.0 }
            ?: 16.0 / 9.0
        sourceRect = (args?.get("sourceRect") as? Map<*, *>)?.let { rect ->
            val left = (rect["left"] as? Number)?.toInt()
            val top = (rect["top"] as? Number)?.toInt()
            val right = (rect["right"] as? Number)?.toInt()
            val bottom = (rect["bottom"] as? Number)?.toInt()
            if (left == null || top == null || right == null || bottom == null) {
                null
            } else {
                Rect(left, top, right, bottom).takeUnless { it.isEmpty }
            }
        }
    }

    fun disableVideo() {
        videoActive = false
    }
}
