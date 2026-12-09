package com.example.shenzhenfriends

import android.app.Application
import app.shenzhen.friends.plugin.FriendsConfig
import app.shenzhen.friends.plugin.FriendsHost

class ExampleApp : Application() {
    override fun onCreate() {
        super.onCreate()
        // Once, before the first activity: the name people see for this app, and its link scheme.
        FriendsHost.install(this, FriendsConfig(appName = "Shenzhen Friends example", linkScheme = "friendsexample"))
    }
}
