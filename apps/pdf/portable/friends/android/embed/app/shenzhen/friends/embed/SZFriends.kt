// Shenzhen Friends in an Android app without Tauri (friends/docs/android-embedding.md). The app's own UI speaks the
// client protocol (PROTOCOL.md) to the core: it sends frames with `send` and gets the core's on its Listener.
// Underneath run the Tauri plugin's own Kotlin classes (FriendsPlugin, NearbyPlugin, notify/) and its Rust phone
// service (libszfriends_android.so), so Friends behaves as it does in Shenzhen 3D.
//
// One Friends per phone (ADR 0030): the app is the phone's Friends home (its core serves every app with Friends), a
// guest (it speaks to the home's core over a socket), or standalone. `start` picks by itself; the calls and the
// Listener behave the same in every role. Before `send_files`, paths go through `prepareFiles`.
//
//   override fun onCreate(savedInstanceState: Bundle?) {
//       super.onCreate(savedInstanceState)
//       SZFriends.attach(this)
//       SZFriends.start(SZFriends.Config(appName = "Shenzhen Files", linkScheme = "szfiles"), listener)
//   }
//
// The Listener is called on a thread of the core's: hand its frames to the main thread for the UI.

package app.shenzhen.friends.embed

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.core.content.ContextCompat
import androidx.core.util.Consumer
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import app.shenzhen.friends.home.FriendsHome
import app.shenzhen.friends.home.HomeService
import com.shenzhen.friends.FriendsPlugin
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

object SZFriends {
    private const val TAG = "SZFriends"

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

    private enum class Mode { NONE, LOCAL, GUEST }

    @Volatile private var listener: Listener? = null
    @Volatile private var plugin: FriendsPlugin? = null
    @Volatile private var bridge: Bridge? = null
    @Volatile internal var loaded = false
    @Volatile private var mode = Mode.NONE
    @Volatile private var current: FriendsHome.Role? = null
    @Volatile private var guest: GuestLink? = null
    @Volatile private var config: String? = null
    @Volatile private var inFront = false
    @Volatile private var watching = false
    private val main = Handler(Looper.getMainLooper())
    /** Starts, role changes and halts, one at a time, off the main thread. */
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "szfriends-role").apply { isDaemon = true } }
    /** The app's attached activities, newest last: dialogs go to the newest one still there. */
    private val activities = ArrayList<Activity>()

    private fun context(): Context = FriendsHome.appContext ?: throw IllegalStateException("SZFriends.attach comes first")

    /**
     * In the activity's onCreate, every time one is created: the activity results and permission dialogs launch
     * from it, and its lifecycle reaches Friends (resume and pause, new intents, and the foreground for the core's
     * grace period). The first activity is the one Friends shows its dialogs on, as in a Tauri app, so the activity
     * should handle configuration changes itself rather be recreated.
     */
    fun attach(activity: ComponentActivity) {
        FriendsHome.appContext = activity.applicationContext
        app.tauri.plugin.PluginManager.attach(activity)
        synchronized(activities) { activities.add(activity) }
        FriendsPlugin.uiActivity = ::foremost
        val firstActivity = synchronized(activities) { activities.size == 1 }
        val plugin = plugin ?: synchronized(this) {
            plugin ?: FriendsPlugin(activity).also { plugin = it }
        }
        // What Tauri's load() does at start: a share that launched the app is kept for the panel (also when the
        // plugin was made earlier, for a guest, on a stand-in activity).
        if (firstActivity) plugin.onNewIntent(activity.intent)
        activity.addOnNewIntentListener(Consumer<Intent> { plugin.onNewIntent(it) })
        activity.lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = foreground(true)
            override fun onResume(owner: LifecycleOwner) = plugin.onResume(activity)
            override fun onPause(owner: LifecycleOwner) = plugin.onPause(activity)
            override fun onStop(owner: LifecycleOwner) = foreground(false)
            override fun onDestroy(owner: LifecycleOwner) {
                plugin.onDestroy(activity)
                app.tauri.plugin.PluginManager.detach(activity)
                synchronized(activities) { activities.remove(activity) }
            }
        })
    }

    private fun foremost(): Activity? =
        synchronized(activities) { activities.lastOrNull { !it.isFinishing && !it.isDestroyed } }

    /** The bridge to the Kotlin half, made with a stand-in activity when none was attached (a home started by a guest). */
    internal fun bridge(context: Context): Bridge {
        bridge?.let { return it }
        synchronized(this) {
            bridge?.let { return it }
            val plugin = plugin ?: run {
                var made: FriendsPlugin? = null
                val done = CountDownLatch(1)
                val make = Runnable {
                    made = FriendsPlugin(HeadlessActivity(context))
                    done.countDown()
                }
                if (Looper.myLooper() == Looper.getMainLooper()) make.run() else main.post(make)
                done.await()
                made!!.also { plugin = it }
            }
            FriendsPlugin.uiActivity = ::foremost
            return Bridge(plugin) { listener }.also { bridge = it }
        }
    }

    /**
     * Starts Friends (once per process; after stop it connects again) and sends its frames to `listener` from now on.
     * Returns at once; `onConnected` follows when the core is ready (`onUnavailable` when it cannot run). Call attach
     * first.
     */
    @Synchronized
    fun start(config: Config, listener: Listener): Boolean {
        if (plugin == null) throw IllegalStateException("SZFriends.attach(activity) comes first, in onCreate")
        this.listener = listener
        val json = JSONObject().put("appName", config.appName).put("linkScheme", config.linkScheme)
        config.testHome?.let { json.put("testHome", it) }
        this.config = json.toString()
        val context = context()
        bridge(context)
        worker.execute {
            HomeCore.saveConfig(context, json.toString())
            watch(context)
            begin(context)
        }
        return true
    }

    /** Connects in this app's role now: its own core (home, standalone) or the home's (guest). On the worker. */
    private fun begin(context: Context) {
        if (listener == null) return
        val role = FriendsHome.role(context)
        current = role
        Log.i(TAG, "Friends here: $role" + ((role as? FriendsHome.Role.Guest)?.let { " of ${it.homePackage}" } ?: ""))
        when (role) {
            is FriendsHome.Role.Guest -> {
                mode = Mode.GUEST
                guest?.stop()
                guest = GuestLink(context, role.homePackage) { listener }.also {
                    it.foreground(inFront)
                    it.start()
                }
            }
            else -> {
                mode = Mode.LOCAL
                val config = config ?: return
                val started = try {
                    HomeCore.startOwn(config, bridge(context))
                } catch (e: Throwable) {
                    Log.e(TAG, "start", e)
                    false
                }
                // Waiting for another app's update: the panel says so and Friends starts once it is there.
                if (!started && FriendsHome.notice !is FriendsHome.Notice.Outdated) listener?.onUnavailable()
            }
        }
    }

    /** Apps installed or removed while this one runs: the role is decided again (ADR 0030 § 1). */
    private fun watch(context: Context) {
        if (watching) return
        watching = true
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addAction(Intent.ACTION_PACKAGE_REPLACED)
            addDataScheme("package")
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                reconsider()
            }
        }
        ContextCompat.registerReceiver(context, receiver, filter, ContextCompat.RECEIVER_EXPORTED)
    }

    /**
     * Friends was waiting for an app to be updated (FriendsHome.Notice.Outdated) and the person chose to start it
     * here now.
     */
    fun startAnyway() {
        val context = FriendsHome.appContext ?: return
        HomeCore.startAnyway(context)
        worker.execute { if (mode == Mode.LOCAL && !HomeCore.running()) begin(context) }
    }

    /** Decides the role again and moves the connection if it changed. */
    internal fun reconsider() {
        worker.execute {
            val context = FriendsHome.appContext ?: return@execute
            if (listener == null || mode == Mode.NONE) return@execute
            // Waiting for an app to be updated: an app change may be that update (or its removal).
            if (FriendsHome.notice is FriendsHome.Notice.Outdated && mode == Mode.LOCAL && !HomeCore.running()) {
                begin(context)
                return@execute
            }
            val role = FriendsHome.role(context)
            if (role == current) return@execute
            Log.i(TAG, "Friends here changes from $current to $role")
            when {
                mode == Mode.LOCAL && role is FriendsHome.Role.Guest -> HomeCore.halt()
                mode == Mode.GUEST && role !is FriendsHome.Role.Guest && HomeCore.halted -> {
                    // This process gave its account away: a new process starts the core again.
                    guest?.stop()
                    guest = null
                    current = role
                    listener?.onUnavailable()
                }
                mode == Mode.GUEST -> begin(context)
                else -> current = role
            }
        }
    }

    /** HomeCore stopped this process's core (its account moved, or another app's is kept): connect as a guest. */
    internal fun halted() {
        worker.execute {
            val context = FriendsHome.appContext ?: return@execute
            if (listener == null || mode != Mode.LOCAL) return@execute
            val role = FriendsHome.role(context)
            if (role is FriendsHome.Role.Guest) begin(context) else listener?.onUnavailable()
        }
    }

    /** One client-protocol frame (a JSON object); false when no connection is open, and the frame is dropped. */
    fun send(frame: String): Boolean = when (mode) {
        Mode.LOCAL -> loaded && SZFriendsNative.send(frame)
        Mode.GUEST -> guest?.send(frame) ?: false
        Mode.NONE -> false
    }

    /** The app came to the foreground or left it; attach already reports the activity's start and stop. */
    fun foreground(inFront: Boolean) {
        this.inFront = inFront
        if (mode == Mode.GUEST) {
            guest?.foreground(inFront)
        } else {
            // The home counts its guests too (in front when any is); standalone, only itself.
            HomeService.Presence.self(inFront)
        }
    }

    /** `home`, `guest` or `standalone` (ADR 0030): what this app is for Friends on this phone now. */
    fun role(): String = (current ?: FriendsHome.appContext?.let { FriendsHome.role(it) })?.toString() ?: "standalone"

    /**
     * The name of the app that holds Friends for every app on this phone (this one's when it is the home), or null
     * when this app keeps Friends to itself. Reads the package manager: not on every frame.
     */
    fun homeName(): String? {
        val context = FriendsHome.appContext ?: return null
        return when (val role = current ?: FriendsHome.role(context)) {
            is FriendsHome.Role.Guest -> FriendsHome.label(context, role.homePackage)
            FriendsHome.Role.Home ->
                if (FriendsHome.candidates(context).size > 1) FriendsHome.label(context, context.packageName) else null
            else -> null
        }
    }

    /**
     * Paths `send_files` can carry for `paths` (files this app can read): unchanged in a home or standalone app;
     * in a guest each is staged through the home (the same path when the home reads it, else a copy it keeps).
     * Blocking in a guest: never on the main thread. Throws IOException when a file cannot be handed over.
     */
    fun prepareFiles(paths: List<String>): List<String> {
        val link = guest ?: return paths
        if (mode != Mode.GUEST) return paths
        return paths.map { link.client.stage(it) }
    }

    /** The folder Friends keeps its files in (Friends/, FriendsAnimals/): the home's in a guest. Blocking in a guest. */
    fun homeDir(): String {
        val link = guest
        if (mode == Mode.GUEST && link != null) {
            link.client.describe().getString("base")?.let { return it }
        }
        return context().noBackupFilesDir.absolutePath
    }

    /**
     * A file in Friends' folder (a picture, a thumbnail, the animal set), at most `limit` bytes; null when it cannot
     * be read. Through the home in a guest: blocking there.
     */
    fun read(path: String, limit: Int = 1 shl 20): ByteArray? {
        val link = guest
        val stream = if (mode == Mode.GUEST && link != null) {
            link.client.open(path)?.let { android.os.ParcelFileDescriptor.AutoCloseInputStream(it) }
        } else {
            File(path).takeIf { it.isFile }?.inputStream()
        } ?: return null
        return stream.use { input ->
            val bytes = input.readNBytesCompat(limit + 1)
            if (bytes.size > limit) null else bytes
        }
    }

    private fun java.io.InputStream.readNBytesCompat(max: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (out.size() < max) {
            val n = read(buffer, 0, minOf(buffer.size, max - out.size()))
            if (n < 0) break
            out.write(buffer, 0, n)
        }
        return out.toByteArray()
    }

    /**
     * A content:// URI another app may open for a file Friends received, in a guest (from the home, granted to this
     * app, which may pass it on); null in a home or standalone app, whose own files are its to share. Blocking.
     */
    fun uri(path: String): Uri? {
        val link = guest
        if (mode != Mode.GUEST || link == null) return null
        return try {
            link.client.uri(path)
        } catch (e: IOException) {
            null
        }
    }

    /**
     * Runs one of Friends' own platform commands for the app's UI, as the Tauri plugin runs them for its page:
     * `share` {path} (Save…, Share… or Show in SZ Files for a received file), `openFile` {path} (Open: a received
     * file of any format in the app that opens it, an APK in the installer), `pickFiles` {folder} (Attach: the system's picker, the
     * files copied into `folder`), `sharedFiles` {folder} (what other apps sent with "Send to a friend"), `openUrl`
     * {url} (a web link, or `szfriends-settings:app|notifications|bluetooth|wifi`). `done` gets the resolved JSON or
     * the rejection's message, on whichever thread the command answers. Call start first. In a guest each runs in
     * this app's own activity; a received file is reached through the home, and the app and notification settings
     * open on the home, which holds Friends' permissions and notifications.
     */
    fun command(name: String, args: JSONObject, done: (resolved: String?, rejected: String?) -> Unit) {
        val bridge = bridge ?: return done(null, "Friends has not started")
        val link = guest
        if (mode == Mode.GUEST && link != null) {
            if (name == "share" || name == "openFile") {
                val path = args.optString("path")
                worker.execute {
                    val uri = try {
                        link.client.uri(path)
                    } catch (e: IOException) {
                        return@execute done(null, "That file isn’t there anymore.")
                    }
                    val through = JSONObject(args.toString()).put("path", uri.toString()).put("locate", path)
                    bridge.run(name, through.toString(), done)
                }
                return
            }
            val url = args.optString("url")
            if (name == "openUrl" && (url == "szfriends-settings:app" || url == "szfriends-settings:notifications")) {
                val home = link.homePackage
                val intent = if (url == "szfriends-settings:notifications") {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, home)
                } else {
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", home, null))
                }
                main.post {
                    val opened = try {
                        (foremost() ?: context()).startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        true
                    } catch (e: Exception) {
                        false
                    }
                    done(JSONObject().put("done", opened).toString(), null)
                }
                return
            }
        }
        bridge.run(name, args.toString(), done)
    }

    /** Closes the app's connection. The core itself lives as long as the process; start connects again. */
    fun stop() {
        when (mode) {
            Mode.LOCAL -> if (loaded) SZFriendsNative.stop()
            Mode.GUEST -> {
                guest?.stop()
                guest = null
            }
            Mode.NONE -> {}
        }
        mode = Mode.NONE
    }

    /** HomeActivity was created: what the home's core waits on (a permission, a picker) runs on it, then it closes. */
    internal fun attachHomeActivity(activity: ComponentActivity) {
        val pm = app.tauri.plugin.PluginManager
        synchronized(activities) { activities.add(activity) }
        FriendsPlugin.uiActivity = ::foremost
        val plugin = plugin
        pm.idle = { if (!pm.busy()) activity.finish() }
        activity.lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onResume(owner: LifecycleOwner) {
                plugin?.onResume(activity)
            }
            override fun onPause(owner: LifecycleOwner) {
                plugin?.onPause(activity)
            }
            override fun onDestroy(owner: LifecycleOwner) {
                pm.detach(activity)
                pm.idle = null
                synchronized(activities) { activities.remove(activity) }
            }
        })
        pm.attach(activity)
        if (!pm.busy()) activity.finish()
    }
}
