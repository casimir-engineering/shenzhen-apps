package com.example.friendssample

import android.app.Application
import app.shenzhen.friends.plugin.FriendsConfig
import app.shenzhen.friends.plugin.FriendsHost

class SampleApp : Application() {
    override fun onCreate() {
        super.onCreate()
        // Once, before the first activity: the name people see for this app, and its link scheme.
        FriendsHost.install(this, FriendsConfig(appName = "Friends Sample", linkScheme = "friendssample"))
    }
}
