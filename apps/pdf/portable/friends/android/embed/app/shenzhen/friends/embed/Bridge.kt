// What the core calls in Kotlin (core-rs/crates/szfriends-android/src/half.rs, embed.rs): the plugin's commands, as
// Tauri runs them for the same classes, and the app's connection. Rust holds this object for the life of the process.

package app.shenzhen.friends.embed

import android.os.Handler
import android.os.Looper
import app.tauri.annotation.Command
import app.tauri.plugin.Channel
import app.tauri.plugin.Invoke
import app.tauri.plugin.Plugin
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicReference

internal class Bridge(private val plugin: Plugin, private val listener: () -> SZFriends.Listener?) {
    private val main = Handler(Looper.getMainLooper())

    /** The plugin's @Command methods by name, its superclasses' included (FriendsPlugin extends NearbyPlugin). */
    private val commands: Map<String, Method> =
        plugin.javaClass.methods.filter { it.isAnnotationPresent(Command::class.java) }.associateBy { it.name }

    private fun channel(id: Long) = Channel(id) { data -> SZFriendsNative.channel(id, data) }

    /**
     * Runs `command` with `payload` on the main thread, as Tauri does, and blocks the calling (Rust) thread until it
     * resolves ("r" and its JSON) or rejects ("e" and the message). A command may answer later, from another thread.
     */
    fun call(command: String, payload: String): String {
        val method = commands[command] ?: return "eNo command named $command"
        val answer = AtomicReference<String>()
        val done = CountDownLatch(1)
        val invoke = Invoke(command, payload, ::channel) { resolved, rejected ->
            if (answer.compareAndSet(null, if (rejected == null) "r$resolved" else "e$rejected")) done.countDown()
        }
        val run = Runnable {
            try {
                method.invoke(plugin, invoke)
            } catch (e: InvocationTargetException) {
                invoke.reject(e.targetException.message ?: e.targetException.toString())
            } catch (e: Exception) {
                invoke.reject(e.message ?: e.toString())
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) run.run() else main.post(run)
        done.await()
        return answer.get()
    }

    /** A connection to the core is open: the app says hello on it. */
    fun connected() {
        listener()?.onConnected()
    }

    fun frame(frame: String) {
        listener()?.onFrame(frame)
    }

    /** Friends cannot run on this phone: its private folder could not be made. */
    fun unavailable() {
        listener()?.onUnavailable()
    }
}
