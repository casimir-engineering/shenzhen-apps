// Copyright 2019-2024 Tauri Programme within The Commons Conservancy
// SPDX-License-Identifier: Apache-2.0
// SPDX-License-Identifier: MIT
//
// The part of Tauri's PluginManager (tauri 2.12.5, mobile/android) that Friends' Kotlin half uses, for an app without
// Tauri: the result launchers each activity registers when it is created (registerForActivityResult must come before
// the activity is started), and the system's permission dialog and other activities started through them. As in
// Tauri, one request of each kind is out at a time. SZFriends.attach registers an activity; its destruction removes it.
// A Friends home serving only guests (ADR 0030) has no activity: a launch then waits while `needActivity` asks the
// guest in front to open the home's HomeActivity, whose attach runs it; `idle` says when nothing waits any more.

package app.tauri.plugin

import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResult
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts

object PluginManager {
    fun interface RequestPermissionsCallback {
        fun onResult(permissions: Map<String, Boolean>)
    }

    fun interface ActivityResultCallback {
        fun onResult(result: ActivityResult)
    }

    private class ResultLaunchers(
        val startActivityForResult: ActivityResultLauncher<Intent>,
        val requestPermissions: ActivityResultLauncher<Array<String>>
    )

    /** Insertion ordered: when the current activity goes, the newest one left takes over. */
    private val launchers = LinkedHashMap<ComponentActivity, ResultLaunchers>()
    private var current: ComponentActivity? = null
    private var requestPermissionsCallback: RequestPermissionsCallback? = null
    private var startActivityForResultCallback: ActivityResultCallback? = null

    /** Asks for an activity to launch from when none is attached; true when one is on its way. */
    @JvmStatic
    var needActivity: (() -> Boolean)? = null

    /** A result came back and no launch waits: an activity opened only for launches may close. */
    @JvmStatic
    var idle: (() -> Unit)? = null

    private val waiting = ArrayList<(ResultLaunchers) -> Unit>()
    private var outstanding = 0

    /** Whether a launch waits for an activity or for its result. */
    fun busy(): Boolean = waiting.isNotEmpty() || outstanding > 0

    /** In the activity's onCreate: its launchers, and it launches from now on. */
    fun attach(activity: ComponentActivity) {
        if (launchers.containsKey(activity)) return
        launchers[activity] = ResultLaunchers(
            activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
                outstanding = maxOf(0, outstanding - 1)
                startActivityForResultCallback?.onResult(result)
                if (!busy()) idle?.invoke()
            },
            activity.registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
                outstanding = maxOf(0, outstanding - 1)
                requestPermissionsCallback?.onResult(result)
                if (!busy()) idle?.invoke()
            }
        )
        current = activity
        val ready = launchers[activity]!!
        val queued = ArrayList(waiting)
        waiting.clear()
        queued.forEach { body -> outstanding++; body(ready) }
    }

    fun detach(activity: ComponentActivity) {
        launchers.remove(activity)
        if (current == activity) current = launchers.keys.lastOrNull()
    }

    /** Launches from the current activity, or once one is attached when `needActivity` brings one. */
    private fun launch(body: (ResultLaunchers) -> Unit) {
        launchers[current]?.let { ready ->
            outstanding++
            return body(ready)
        }
        if (needActivity?.invoke() != true) throw IllegalStateException("no activity to launch from")
        waiting.add(body)
    }

    fun startActivityForResult(intent: Intent, callback: ActivityResultCallback) {
        startActivityForResultCallback = callback
        launch { it.startActivityForResult.launch(intent) }
    }

    fun requestPermissions(permissionStrings: Array<String>, callback: RequestPermissionsCallback) {
        requestPermissionsCallback = callback
        launch { it.requestPermissions.launch(permissionStrings) }
    }
}
