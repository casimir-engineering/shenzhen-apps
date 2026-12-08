// One account for the phone (ADR 0030 § 2, § 3), settled by the home before its core starts: every candidate says
// what account it holds; the oldest identity is kept and, when another app holds it, moved into the home; every
// other identity is retired (put aside, never deleted). Run again only when the candidates changed (installed,
// updated or removed apps), so an ordinary start costs one look at the package manager.

package app.shenzhen.friends.home

import android.content.Context
import android.os.Bundle
import android.util.Log
import java.io.IOException

object Settle {
    private const val TAG = "SZFriends.Home"
    private const val PREFERENCES = "szfriends_home"
    private const val SETTLED = "settled"

    /** What the candidates looked like when the account was last settled: who, in which order, updated when. */
    private fun fingerprint(context: Context, candidates: List<FriendsHome.Candidate>): String {
        val pm = context.packageManager
        return candidates.map { it.packageName }.joinToString(";") { name ->
            val updated = try {
                pm.getPackageInfo(name, 0).lastUpdateTime
            } catch (e: Exception) {
                0L
            }
            "$name:$updated"
        }
    }

    private class Holder(val packageName: String, val facts: Bundle, val link: HomeLink?) {
        val createdAt: Double get() = facts.getDouble(Account.CREATED_AT, Double.MAX_VALUE)
    }

    /**
     * Settles the phone's account into this app, the home. Blocking (it binds to the other apps): never on the main
     * thread. Whatever fails leaves every app's account as it was, and the next start tries again.
     */
    @JvmStatic
    fun run(context: Context) {
        val candidates = FriendsHome.candidates(context)
        val others = candidates.filter { it.packageName != context.packageName }
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val fingerprint = fingerprint(context, candidates)
        // With no identity here, another app's may be waiting to move in (the home moved away and back): always look,
        // so the core never makes a new identity while the phone holds one.
        if (preferences.getString(SETTLED, null) == fingerprint && Account.hasIdentity(context)) return
        val links = ArrayList<HomeLink>()
        try {
            val holders = ArrayList<Holder>()
            val own = Account.describe(context)
            if (own.getBoolean(Account.HAS_IDENTITY)) holders += Holder(context.packageName, own, null)
            var complete = true
            for (other in others) {
                val link = HomeLink(context, other.packageName).also { links += it }
                val facts = try {
                    link.describe()
                } catch (e: IOException) {
                    Log.w(TAG, "${other.packageName} did not say what Friends account it holds: $e")
                    complete = false
                    continue
                }
                if (facts.getBoolean(Account.HAS_IDENTITY)) holders += Holder(other.packageName, facts, link)
            }
            // The oldest identity; at the same moment, the first in home order.
            val order = candidates.map { it.packageName }
            val kept = holders.minWithOrNull(compareBy<Holder>({ it.createdAt }, { order.indexOf(it.packageName) }))
            if (kept != null) {
                Log.i(TAG, "Friends account kept: ${kept.facts.getString(Account.FRIENDS_ID)} from ${kept.packageName}")
                if (kept.link != null) move(context, kept.link)
                for (holder in holders) {
                    if (holder === kept || holder.link == null) continue
                    try {
                        holder.link.call(Calls.RETIRE) {}
                    } catch (e: IOException) {
                        Log.w(TAG, "${holder.packageName} did not put its Friends account aside: $e")
                        complete = false
                    }
                }
            }
            if (complete) preferences.edit().putString(SETTLED, fingerprint).apply()
        } catch (e: Exception) {
            Log.w(TAG, "Friends account not settled: $e")
        } finally {
            links.forEach { it.close() }
        }
    }

    /** Moves the account `source` holds into this app (ADR 0030 § 3); all or nothing. */
    private fun move(context: Context, source: HomeLink) {
        var secrets: Map<String, ByteArray> = emptyMap()
        var ok = false
        try {
            source.call(Calls.EXPORT) { reply ->
                val keys = reply.readBundle(javaClass.classLoader) ?: Bundle()
                secrets = keys.keySet().associateWith { keys.getByteArray(it) ?: ByteArray(0) }
                val folder = reply.readDescriptor() ?: throw IOException("no folder")
                android.os.ParcelFileDescriptor.AutoCloseInputStream(folder).use { Account.import(context, it, secrets) }
            }
            ok = true
            Log.i(TAG, "Friends account moved here from ${source.packageName}")
        } finally {
            secrets.values.forEach { it.fill(0) }
            try {
                source.call(Calls.EXPORTED, { it.writeInt(if (ok) 1 else 0) }) {}
            } catch (e: IOException) {
                // The source keeps its folder; it is never opened again once this home runs (it is a guest now),
                // and the next settle finds the same identity here, as old as its own: nothing moves twice.
                Log.w(TAG, "${source.packageName} did not hear the move finished: $e")
            }
        }
    }
}
