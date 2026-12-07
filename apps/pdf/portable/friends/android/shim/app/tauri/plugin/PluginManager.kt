// Copyright 2019-2024 Tauri Programme within The Commons Conservancy
// SPDX-License-Identifier: Apache-2.0
// SPDX-License-Identifier: MIT
//
// The part of Tauri's PluginManager (tauri 2.12.5, mobile/android) that Friends' Kotlin half uses, for an app without
// Tauri: the result launchers each activity registers when it is created (registerForActivityResult must come before
// the activity is started), and the system's permission dialog and other activities started through them. As in
// Tauri, one request of each kind is out at a time. SZFriends.attach registers an activity; its destruction removes it.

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

    /** In the activity's onCreate: its launchers, and it launches from now on. */
    fun attach(activity: ComponentActivity) {
        if (launchers.containsKey(activity)) return
        launchers[activity] = ResultLaunchers(
            activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
                startActivityForResultCallback?.onResult(result)
            },
            activity.registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
                requestPermissionsCallback?.onResult(result)
            }
        )
        current = activity
    }

    fun detach(activity: ComponentActivity) {
        launchers.remove(activity)
        if (current == activity) current = launchers.keys.lastOrNull()
    }

    private val currentLaunchers: ResultLaunchers
        get() = launchers[current] ?: throw IllegalStateException("no activity to launch from")

    fun startActivityForResult(intent: Intent, callback: ActivityResultCallback) {
        startActivityForResultCallback = callback
        currentLaunchers.startActivityForResult.launch(intent)
    }

    fun requestPermissions(permissionStrings: Array<String>, callback: RequestPermissionsCallback) {
        requestPermissionsCallback = callback
        currentLaunchers.requestPermissions.launch(permissionStrings)
    }
}
