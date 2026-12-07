// The JNI surface of libszfriends_android.so (core-rs/crates/szfriends-android/src/lib.rs), which SZFriends alone
// calls. None of these waits on the Kotlin half, so any thread may call them, the main thread included.

package app.shenzhen.friends.embed

internal object SZFriendsNative {
    /** Starts the core once per process (it answers at once, the core starts on a thread of its own). */
    @JvmStatic external fun start(config: String, bridge: Bridge): Boolean

    /** One client-protocol frame; false when no connection is open, and the frame is dropped. */
    @JvmStatic external fun send(frame: String): Boolean

    @JvmStatic external fun foreground(inFront: Boolean)

    @JvmStatic external fun stop()

    /** What a Channel sent, for the Rust callback registered under `id`. */
    @JvmStatic external fun channel(id: Long, data: String)
}
