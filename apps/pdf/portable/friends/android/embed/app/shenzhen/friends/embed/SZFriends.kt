// Shenzhen Friends in an Android app without Tauri (friends/docs/android-embedding.md). The app's own UI speaks the
// client protocol (PROTOCOL.md) to the core in its process: it sends frames with `send` and gets the core's on its
// Listener. Underneath run the Tauri plugin's own Kotlin classes (FriendsPlugin, NearbyPlugin, notify/) and its Rust
// phone service (libszfriends_android.so), so Friends behaves as it does in Shenzhen 3D.
//
//   override fun onCreate(savedInstanceState: Bundle?) {
//       super.onCreate(savedInstanceState)
//       SZFriends.attach(this)
//       SZFriends.start(SZFriends.Config(appName = "Shenzhen Files", linkScheme = "szfiles"), listener)
//   }
//
// The Listener is called on a thread of the core's: hand its frames to the main thread for the UI.

package app.shenzhen.friends.embed

import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.core.util.Consumer
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.shenzhen.friends.FriendsPlugin
import org.json.JSONObject

object SZFriends {
    /**
     * What the app tells Friends about itself. `linkScheme`: notifications open the launcher activity on
     * `<linkScheme>://friends/conversation/<id>` (or `<linkScheme>://friends`). `testHome`: a development or test
     * run's own Friends home (an absolute path), honoured only by a debug or test-homes build of the library.
     */
    data class Config(val appName: String, val linkScheme: String, val testHome: String? = null)

    interface Listener {
        /** A connection to the core is open: send hello, then subscribe. Comes again after Friends was reset. */
        fun onConnected()

        /** One frame from the core (a JSON object, PROTOCOL.md). */
        fun onFrame(frame: String)

        /** Friends cannot run on this phone. */
        fun onUnavailable() {}
    }

    @Volatile private var listener: Listener? = null
    private var plugin: FriendsPlugin? = null
    private var bridge: Bridge? = null
    @Volatile private var loaded = false

    /**
     * In the activity's onCreate, every time one is created: the activity results and permission dialogs launch
     * from it, and its lifecycle reaches Friends (resume and pause, new intents, and the foreground for the core's
     * grace period). The first activity is the one Friends shows its dialogs on, as in a Tauri app, so the activity
     * should handle configuration changes itself rather than be recreated.
     */
    fun attach(activity: ComponentActivity) {
        app.tauri.plugin.PluginManager.attach(activity)
        val plugin = plugin ?: FriendsPlugin(activity).also {
            plugin = it
            // What Tauri's load() does at start: a share that launched the app is kept for the panel.
            it.onNewIntent(activity.intent)
        }
        activity.addOnNewIntentListener(Consumer<Intent> { plugin.onNewIntent(it) })
        activity.lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = foreground(true)
            override fun onResume(owner: LifecycleOwner) = plugin.onResume(activity)
            override fun onPause(owner: LifecycleOwner) = plugin.onPause(activity)
            override fun onStop(owner: LifecycleOwner) = foreground(false)
            override fun onDestroy(owner: LifecycleOwner) {
                plugin.onDestroy(activity)
                app.tauri.plugin.PluginManager.detach(activity)
            }
        })
    }

    /**
     * Starts Friends (once per process; after stop it connects again) and sends its frames to `listener` from now on.
     * Returns at once; `onConnected` follows when the core is ready. Call attach first.
     */
    @Synchronized
    fun start(config: Config, listener: Listener): Boolean {
        val plugin = plugin ?: throw IllegalStateException("SZFriends.attach(activity) comes first, in onCreate")
        this.listener = listener
        if (!loaded) {
            System.loadLibrary("szfriends_android")
            loaded = true
        }
        val bridge = bridge ?: Bridge(plugin) { this.listener }.also { bridge = it }
        val json = JSONObject().put("appName", config.appName).put("linkScheme", config.linkScheme)
        config.testHome?.let { json.put("testHome", it) }
        return SZFriendsNative.start(json.toString(), bridge)
    }

    /** One client-protocol frame (a JSON object); false when no connection is open, and the frame is dropped. */
    fun send(frame: String): Boolean = loaded && SZFriendsNative.send(frame)

    /** The app came to the foreground or left it; attach already reports the activity's start and stop. */
    fun foreground(inFront: Boolean) {
        if (loaded) SZFriendsNative.foreground(inFront)
    }

    /**
     * Runs one of Friends' own platform commands for the app's UI, as the Tauri plugin runs them for its page:
     * `share` {path} (Save… or Share… for a received file), `pickFiles` {folder} (Attach: the system's picker, the
     * files copied into `folder`), `sharedFiles` {folder} (what other apps sent with "Send to a friend"), `openUrl`
     * {url} (a web link, or `szfriends-settings:app|notifications|bluetooth|wifi`). `done` gets the resolved JSON or
     * the rejection's message, on whichever thread the command answers. Call start first.
     */
    fun command(name: String, args: JSONObject, done: (resolved: String?, rejected: String?) -> Unit) {
        val bridge = bridge ?: return done(null, "Friends has not started")
        bridge.run(name, args.toString(), done)
    }

    /** Closes the app's connection. The core itself lives as long as the process; start connects again. */
    fun stop() {
        if (loaded) SZFriendsNative.stop()
    }
}
