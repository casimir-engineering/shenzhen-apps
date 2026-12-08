// This app's core as the phone's Friends home sees it (ADR 0030): HomeService finds this object by name
// (FriendsHome.core), so a home started by a guest's bind, with no activity and before the app's own code ran,
// still starts its core and serves the guest. The app's own start (SZFriends.start) comes through here too, so the
// account is settled once per process before the core first opens it.

package app.shenzhen.friends.embed

import android.content.Context
import android.util.Log
import androidx.activity.ComponentActivity
import app.shenzhen.friends.home.FriendsHome
import app.shenzhen.friends.home.HomeService
import app.shenzhen.friends.home.Settle
import org.json.JSONObject

object HomeCore : FriendsHome.Core {
    private const val TAG = "SZFriends.Home"
    private const val PREFERENCES = "szfriends_home"
    private const val CONFIG = "config"

    private val lock = Any()
    private var settled = false

    /** The core was started (the app's start, or a boot for a guest) in this process. */
    @Volatile
    private var located = false

    /** The core was stopped for good in this process: its account moved to another app or was put aside. */
    @Volatile
    var halted = false
        private set

    internal fun context(): Context =
        FriendsHome.appContext ?: throw IllegalStateException("Friends has no context in this process yet")

    /** What the app last said about itself (SZFriends.Config), for a start without it. */
    internal fun saveConfig(context: Context, json: String) {
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit().putString(CONFIG, json).apply()
    }

    private fun savedConfig(context: Context): String =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(CONFIG, null)
            ?: JSONObject().put("appName", FriendsHome.label(context, context.packageName)).put("linkScheme", "")
                .toString()

    private fun loadLibrary() {
        if (!SZFriends.loaded) {
            System.loadLibrary("szfriends_android")
            SZFriends.loaded = true
        }
    }

    /** Before this process's core first opens the account: the phone's one account, settled here when home. */
    private fun settle(context: Context) {
        if (settled) return
        settled = true
        if (FriendsHome.role(context) == FriendsHome.Role.Home) {
            PluginManagerHooks.install()
            Settle.run(context)
        }
    }

    /** The app's own start, in this process (home or standalone). Blocking: on a worker thread. */
    internal fun startOwn(config: String, bridge: Bridge): Boolean = synchronized(lock) {
        if (halted) return false
        val context = context()
        settle(context)
        loadLibrary()
        val started = SZFriendsNative.start(config, bridge)
        if (started) located = true
        started
    }

    override fun serve(socket: android.os.ParcelFileDescriptor): Boolean {
        synchronized(lock) {
            if (halted) return false
            if (!located) {
                val context = context()
                settle(context)
                loadLibrary()
                if (!SZFriendsNative.boot(savedConfig(context), SZFriends.bridge(context))) return false
                located = true
                SZFriendsNative.foreground(HomeService.Presence.inFront())
                Log.i(TAG, "Friends started for another app on this phone")
            }
        }
        return SZFriendsNative.serve(socket.detachFd())
    }

    override fun foreground(inFront: Boolean) {
        if (located && !halted) SZFriendsNative.foreground(inFront)
    }

    override fun running(): Boolean = located && !halted

    override fun halt() {
        synchronized(lock) {
            if (halted) return
            halted = true
            if (located) SZFriendsNative.halt()
        }
        SZFriends.halted()
    }

    override fun activity(activity: ComponentActivity) {
        SZFriends.attachHomeActivity(activity)
    }
}

/** The shim's launches, when no activity of this home is there: the guest in front opens HomeActivity. */
internal object PluginManagerHooks {
    fun install() {
        app.tauri.plugin.PluginManager.needActivity = { HomeService.Presence.askForActivity() }
    }
}
