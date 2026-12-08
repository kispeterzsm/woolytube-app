package com.woolytube.woolytube

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.telephony.PhoneStateListener
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat

/**
 * Tells Dart when the phone starts ringing, a call is answered and every call
 * has ended, for "Pause while the phone rings". It runs in the app process
 * next to the media service, so it keeps working with the screen locked and
 * the activity closed. Android ends the process when the permission is
 * revoked, so a revoke is noticed at the next [start].
 *
 * Android reports the current state once as soon as the listener is
 * registered. The default TelephonyManager hears the call state of the whole
 * device, so calls on either SIM are seen. Changes come from Telecom for all
 * SIMs; only the first report on registration is the default SIM's state.
 *
 * [onState] gets "ringing", "offhook" or "idle", on the main thread.
 */
class CallStateMonitor(
    private val context: Context,
    private val onState: (String) -> Unit
) {
    /** A TelephonyCallback (API 31+) or a PhoneStateListener while watching. */
    private var listener: Any? = null

    /**
     * Whether calls may be watched. Below API 31 the call state needs no
     * permission.
     */
    fun hasPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_PHONE_STATE
        ) == PackageManager.PERMISSION_GRANTED
    }

    /** Returns "started", "noPermission" or "unavailable". */
    fun start(): String {
        if (listener != null) return "started"
        val telephony = context.getSystemService(TelephonyManager::class.java)
        if (telephony == null || !canMakeCalls()) return "unavailable"
        if (!hasPermission()) return "noPermission"
        return try {
            listener = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                registerCallback(telephony)
            } else {
                registerListener(telephony)
            }
            "started"
        } catch (e: SecurityException) {
            Log.w("WoolyTube", "Cannot watch the call state: ${e.message}")
            "noPermission"
        }
    }

    fun stop() {
        val current = listener ?: return
        listener = null
        val telephony = context.getSystemService(TelephonyManager::class.java) ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                current is TelephonyCallback
            ) {
                telephony.unregisterTelephonyCallback(current)
            } else if (current is PhoneStateListener) {
                @Suppress("DEPRECATION")
                telephony.listen(current, PhoneStateListener.LISTEN_NONE)
            }
        } catch (e: Exception) {
            Log.w("WoolyTube", "Could not stop watching the call state: ${e.message}")
        }
    }

    private fun canMakeCalls(): Boolean {
        val feature = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            PackageManager.FEATURE_TELEPHONY_CALLING
        } else {
            PackageManager.FEATURE_TELEPHONY
        }
        return context.packageManager.hasSystemFeature(feature)
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun registerCallback(telephony: TelephonyManager): TelephonyCallback {
        val callback = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
            override fun onCallStateChanged(state: Int) = report(state)
        }
        telephony.registerTelephonyCallback(ContextCompat.getMainExecutor(context), callback)
        return callback
    }

    /** Created on the main thread (channel handlers run there). */
    @Suppress("DEPRECATION")
    private fun registerListener(telephony: TelephonyManager): PhoneStateListener {
        val phoneListener = object : PhoneStateListener() {
            @Deprecated("Deprecated in Java")
            override fun onCallStateChanged(state: Int, phoneNumber: String?) = report(state)
        }
        telephony.listen(phoneListener, PhoneStateListener.LISTEN_CALL_STATE)
        return phoneListener
    }

    private fun report(state: Int) {
        onState(
            when (state) {
                TelephonyManager.CALL_STATE_RINGING -> "ringing"
                TelephonyManager.CALL_STATE_OFFHOOK -> "offhook"
                else -> "idle"
            }
        )
    }
}
