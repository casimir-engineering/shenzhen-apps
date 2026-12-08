// This app's own Friends account on disk (ADR 0030 § 2–3), read and moved without the core: what describe answers,
// the folder an export streams, the folder an import puts in place, and a retirement's rename.
//
// Friends keeps, in Context.getNoBackupFilesDir(): Friends/ (the store, friends.sqlite, and its files), FriendsKeys/
// (one `<name>.sealed` per secret, AES-GCM under the Android Keystore key `szfriends.<name>`, the alias as associated
// data: FriendsPlugin's seal format) and FriendsAnimals/ (the core unpacks it again when missing).
//
// When the identity was made: the store's own record, meta `created_at`, written when the store is created, which
// is when the identity is (the service records the key it starts with in a new store). Nothing else records the
// identity's creation time.

package app.shenzhen.friends.home

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.Bundle
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.KeyStore
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object Account {
    const val HAS_IDENTITY = "hasIdentity"
    const val FRIENDS_ID = "friendsId"
    const val CREATED_AT = "createdAt"
    const val FRIENDS = "friends"
    const val BASE = "base"
    const val LABEL = "label"
    const val PACKAGE = "package"
    const val ROLE = "role"

    private const val STORE = "friends.sqlite"
    private const val DESCRIBED = "szfriends_described"
    private const val IDENTITY_KEY = "identity"
    /** The app's staging folder inside Friends/ (files being sent), as HomeService and the apps name it. */
    private const val OUTGOING = "Outgoing"
    private const val KEYSTORE = "AndroidKeyStore"
    private const val SEALED_VERSION: Byte = 1

    fun base(context: Context): File = context.noBackupFilesDir
    fun friends(context: Context): File = File(base(context), "Friends")
    fun keys(context: Context): File = File(base(context), "FriendsKeys")

    /** Whether this app holds an identity: a sealed key whose Keystore key is still here. */
    fun hasIdentity(context: Context): Boolean {
        val sealed = File(keys(context), "$IDENTITY_KEY.sealed")
        if (!sealed.isFile || sealed.length() == 0L) return false
        return keystore().containsAlias(alias(IDENTITY_KEY))
    }

    /** What describe answers about this app's account. */
    fun describe(context: Context): Bundle {
        val out = Bundle()
        out.putString(PACKAGE, context.packageName)
        out.putString(LABEL, FriendsHome.label(context, context.packageName))
        out.putString(BASE, base(context).absolutePath)
        val identity = hasIdentity(context)
        val store = File(friends(context), STORE)
        out.putBoolean(HAS_IDENTITY, identity && store.isFile)
        if (!identity || !store.isFile) return out
        // Never open the core's own store files here: the core is SQLite of its own in this same process, and a second
        // SQLite on the same files (or any descriptor on them closed) undoes its locks, so Android's SQLite, finding
        // itself alone, checkpoints and deletes the write-ahead log the core is still writing to; whatever the core
        // writes after that is lost when the process ends. While the core runs, answer what was read before it
        // started (its identity and creation time do not change); otherwise read a private copy.
        val cache = context.getSharedPreferences(DESCRIBED, Context.MODE_PRIVATE)
        if (FriendsHome.core?.running() == true && cache.contains(CREATED_AT)) {
            out.putDouble(CREATED_AT, java.lang.Double.longBitsToDouble(cache.getLong(CREATED_AT, 0L)))
            cache.getString(FRIENDS_ID, null)?.let { out.putString(FRIENDS_ID, it) }
            out.putInt(FRIENDS, cache.getInt(FRIENDS, 0))
            return out
        }
        val copy = File(context.cacheDir, "szfriends-describe")
        try {
            copy.deleteRecursively()
            copy.mkdirs()
            for (suffix in listOf("", "-wal")) {
                val source = File(store.path + suffix)
                if (source.isFile) source.copyTo(File(copy, STORE + suffix), overwrite = true)
            }
            // Read-write on the copy, kept in WAL, so its log is replayed; without Android's own locale table.
            val flags = SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.NO_LOCALIZED_COLLATORS or
                SQLiteDatabase.ENABLE_WRITE_AHEAD_LOGGING
            SQLiteDatabase.openDatabase(File(copy, STORE).path, null, flags).use { db ->
                db.rawQuery("SELECT value FROM meta WHERE key = 'created_at'", null).use {
                    if (it.moveToFirst()) out.putDouble(CREATED_AT, it.getString(0).toDoubleOrNull() ?: 0.0)
                }
                db.rawQuery("SELECT friends_id FROM profile WHERE id = 1", null).use {
                    if (it.moveToFirst() && !it.isNull(0)) out.putString(FRIENDS_ID, it.getString(0))
                }
                db.rawQuery("SELECT count(*) FROM friends WHERE relation = 2", null).use {
                    if (it.moveToFirst()) out.putInt(FRIENDS, it.getInt(0))
                }
            }
            if (out.containsKey(CREATED_AT)) remember(context, out)
        } catch (e: Exception) {
            // A store this cannot read still holds an identity; it is the newest possible, so never the one kept
            // over a readable one.
            out.putDouble(CREATED_AT, Double.MAX_VALUE)
        } finally {
            copy.deleteRecursively()
        }
        return out
    }

    /** Whether describe has what to answer while the core runs (it never reads the live store then). */
    fun described(context: Context): Boolean =
        context.getSharedPreferences(DESCRIBED, Context.MODE_PRIVATE).contains(CREATED_AT)

    /** What describe answers from now on while the core runs: `facts` of the account now in this app's folder. */
    fun remember(context: Context, facts: Bundle) {
        if (!facts.containsKey(CREATED_AT)) return
        context.getSharedPreferences(DESCRIBED, Context.MODE_PRIVATE).edit()
            .putLong(CREATED_AT, java.lang.Double.doubleToRawLongBits(facts.getDouble(CREATED_AT)))
            .putString(FRIENDS_ID, facts.getString(FRIENDS_ID))
            .putInt(FRIENDS, facts.getInt(FRIENDS))
            .commit()
    }

    // --- The key ---------------------------------------------------------------------------------------------

    private fun alias(name: String) = "szfriends.$name"

    private fun keystore(): KeyStore = KeyStore.getInstance(KEYSTORE).apply { load(null) }

    private fun key(alias: String, create: Boolean): SecretKey? {
        (keystore().getKey(alias, null) as? SecretKey)?.let { return it }
        if (!create) return null
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    private fun seal(name: String, secret: ByteArray): ByteArray {
        val alias = alias(name)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(alias, true))
        cipher.updateAAD(alias.toByteArray())
        val iv = cipher.iv
        return byteArrayOf(SEALED_VERSION, iv.size.toByte()) + iv + cipher.doFinal(secret)
    }

    private fun unseal(name: String, sealed: ByteArray): ByteArray {
        val alias = alias(name)
        val key = key(alias, false) ?: throw IOException("the key for $name is gone")
        if (sealed.size < 2 || sealed[0] != SEALED_VERSION) throw IOException("unknown format")
        val ivLength = sealed[1].toInt()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, sealed.copyOfRange(2, 2 + ivLength)))
        cipher.updateAAD(alias.toByteArray())
        return cipher.doFinal(sealed, 2 + ivLength, sealed.size - 2 - ivLength)
    }

    /** Every secret in FriendsKeys/, opened: name to bytes. The caller wipes them. */
    fun secrets(context: Context): Map<String, ByteArray> {
        val out = LinkedHashMap<String, ByteArray>()
        keys(context).listFiles()?.filter { it.isFile && it.name.endsWith(".sealed") && !it.name.startsWith(".") }
            ?.forEach { out[it.name.removeSuffix(".sealed")] = unseal(it.name.removeSuffix(".sealed"), it.readBytes()) }
        if (IDENTITY_KEY !in out) throw IOException("no identity key")
        return out
    }

    // --- The folder ------------------------------------------------------------------------------------------

    /** Friends/ as a zip stream (deflated, fast), written to `out` and closed. Hidden temporary files are left out. */
    fun writeFolder(context: Context, out: OutputStream) {
        val root = friends(context)
        ZipOutputStream(out.buffered(256 * 1024)).use { zip ->
            zip.setLevel(1)
            root.walkTopDown().filter { it.isFile }.forEach { file ->
                val relative = file.relativeTo(root).invariantSeparatorsPath
                zip.putNextEntry(ZipEntry(relative))
                file.inputStream().use { it.copyTo(zip, 256 * 1024) }
                zip.closeEntry()
            }
        }
    }

    /** Reads what writeFolder wrote into `target` (a new folder). Names that would leave it are refused. */
    fun readFolder(input: InputStream, target: File) {
        val root = target.canonicalFile
        ZipInputStream(input.buffered(256 * 1024)).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                val file = File(root, entry.name).canonicalFile
                if (!file.path.startsWith(root.path + File.separator)) throw IOException("bad entry ${entry.name}")
                if (entry.isDirectory) {
                    file.mkdirs()
                    continue
                }
                file.parentFile?.mkdirs()
                FileOutputStream(file).use { out ->
                    zip.copyTo(out, 256 * 1024)
                    out.fd.sync()
                }
            }
        }
    }

    private fun stamp(): String = SimpleDateFormat("yyyyMMdd-HHmm", Locale.ROOT).format(Date())

    /** `name.retired-<stamp>`, or with `-2`, `-3`… when that is taken. */
    private fun retiredName(parent: File, name: String, stamp: String): File {
        var candidate = File(parent, "$name.retired-$stamp")
        var n = 2
        while (candidate.exists()) candidate = File(parent, "$name.retired-$stamp-${n++}")
        return candidate
    }

    /**
     * Puts this app's Friends/ and FriendsKeys/ aside (`*.retired-<stamp>`): never opened again, never deleted. The
     * app's staging folder (Friends/Outgoing, copies of files being sent, no part of the account) stays where the app
     * stages, so it keeps being swept there.
     */
    @Synchronized
    fun retire(context: Context): Boolean {
        val stamp = stamp()
        var ok = true
        for (folder in listOf(friends(context), keys(context))) {
            if (!folder.exists()) continue
            val aside = retiredName(folder.parentFile!!, folder.name, stamp)
            if (!folder.renameTo(aside)) {
                ok = false
                continue
            }
            val staged = File(aside, OUTGOING)
            if (folder == friends(context) && staged.isDirectory && folder.mkdirs()) staged.renameTo(File(folder, OUTGOING))
        }
        return ok
    }

    /**
     * Takes the account another app exported: its folder from `folder` (a zip stream) and its secrets, sealed here.
     * Written beside the current folders, which go aside only once everything is in place; on any failure what was
     * written is removed and this app's folders are as they were.
     */
    @Synchronized
    fun import(context: Context, folder: InputStream, secrets: Map<String, ByteArray>) {
        val base = base(context)
        val stamp = stamp()
        val incoming = File(base, "Friends.incoming-$stamp")
        val incomingKeys = File(base, "FriendsKeys.incoming-$stamp")
        try {
            incoming.deleteRecursively()
            incomingKeys.deleteRecursively()
            if (!incoming.mkdirs() || !incomingKeys.mkdirs()) throw IOException("no room for the account")
            readFolder(folder, incoming)
            if (!File(incoming, STORE).isFile) throw IOException("the account came without its store")
            for ((name, secret) in secrets) {
                if (!name.matches(Regex("[A-Za-z0-9._-]{1,64}")) || name.startsWith(".")) continue
                FileOutputStream(File(incomingKeys, "$name.sealed")).use {
                    it.write(seal(name, secret))
                    it.fd.sync()
                }
            }
            for (dir in listOf(incoming, incomingKeys)) {
                dir.setReadable(false, false); dir.setReadable(true, true)
                dir.setExecutable(false, false); dir.setExecutable(true, true)
            }
            val friends = friends(context)
            val keys = keys(context)
            val friendsAside = retiredName(base, friends.name, stamp)
            val keysAside = retiredName(base, keys.name, stamp)
            if (friends.exists() && !friends.renameTo(friendsAside)) throw IOException("Friends could not be put aside")
            if (keys.exists() && !keys.renameTo(keysAside)) {
                friendsAside.renameTo(friends)
                throw IOException("FriendsKeys could not be put aside")
            }
            val movedFriends = incoming.renameTo(friends)
            if (!movedFriends || !incomingKeys.renameTo(keys)) {
                // Back as it was: the new folder goes back to be removed, the old ones return.
                if (movedFriends) friends.renameTo(incoming)
                if (friendsAside.exists()) friendsAside.renameTo(friends)
                if (keysAside.exists()) keysAside.renameTo(keys)
                throw IOException("the account could not be put in place")
            }
        } finally {
            // Only what this import wrote and did not put in place.
            if (incoming.exists()) incoming.deleteRecursively()
            if (incomingKeys.exists()) incomingKeys.deleteRecursively()
        }
    }
}
