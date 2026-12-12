package com.example.remote_control

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.annotation.Keep
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.net.URL
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile
import javax.net.ssl.HttpsURLConnection

private const val GIB = 1024L * 1024 * 1024
private const val NOTIFICATION = 2474
private const val CHANNEL = "local_ota"
private val otaKeys = setOf("avb.key", "ota.key", "ota.crt", "avb_pkmd.bin")

internal object LocalOtaJob {
    private data class Request(
        val source: String, val keys: Uri, val sha: String, val avbPass: String, val otaPass: String,
    )

    private val terminal = setOf("complete", "failed", "cancelled", "interrupted")
    private val executor = Executors.newSingleThreadExecutor()
    @Volatile private var job = JSONObject()
    @Volatile private var cancel = false
    @Volatile private var running = false
    private var request: Request? = null
    private var initialized = false

    private fun root(context: Context) = File(context.noBackupFilesDir, "ota-preparation")
    private fun tool(context: Context, name: String) =
        File(context.applicationInfo.nativeLibraryDir, "libwirehelm_ota_$name.so")

    fun unavailable(context: Context): String? {
        if (Build.VERSION.SDK_INT < 31 || Build.DEVICE != "frankel") {
            return "On-device preparation is available on Pixel 10."
        }
        if (listOf("avbroot", "ksud", "custota").any { !tool(context, it).canExecute() }) {
            return "This Wirehelm build does not include the Android OTA tools."
        }
        val managerVersion = runCatching {
            context.packageManager.getPackageInfo("me.weishu.kernelsu", 0).versionName
        }.getOrNull()
        return if (managerVersion?.removePrefix("v") == "3.3.1") null
            else "On-device tools require the matching KernelSU Manager 3.3.1."
    }

    @Synchronized
    private fun initialize(context: Context) {
        if (initialized) return
        val previous = context.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE).getString("last", null)
        job = previous?.let(::JSONObject) ?: JSONObject()
        if (job.has("phase") && job.optString("phase") !in terminal) {
            setState(context, "interrupted", JSONObject())
        }
        // Only this app's own per-job workspaces are removed. Published files
        // and user-selected documents are outside this directory.
        root(context).listFiles()?.filter { it.name.matches(Regex("[a-f0-9-]{36}")) }
            ?.forEach { it.deleteRecursively() }
        initialized = true
    }

    @Synchronized
    fun status(context: Context): String {
        initialize(context)
        return JSONObject().put("unavailable", unavailable(context))
            .put("jobs", JSONArray().apply {
                if (job.has("phase")) put(JSONObject(job.toString()).put("observedAt", System.currentTimeMillis()))
            }).toString()
    }

    @Synchronized
    fun launch(context: Context, data: JSONObject) {
        initialize(context)
        unavailable(context)?.let { error(it) }
        check(!running && request == null) { "An OTA preparation job is already running." }
        val source = data.getString("source").trim()
        val hash = data.getString("sha256").trim().lowercase()
        val keys = Uri.parse(data.getString("keys"))
        require(hash.matches(Regex("[a-f0-9]{64}"))) { "Enter the full Google OTA SHA-256." }
        require(keys.scheme == "content" && DocumentsContract.isTreeUri(keys)) { "Choose a signing key folder." }
        if (!source.startsWith("content://")) officialUrl(source)
        val avbPass = data.getString("avbPassphrase")
        val otaPass = data.getString("otaPassphrase")
        require(avbPass.isNotEmpty() && otaPass.isNotEmpty()) { "Enter both signing key passphrases." }
        cancel = false
        request = Request(source, keys, hash, avbPass, otaPass)
        job = JSONObject().put("id", UUID.randomUUID().toString()).put("name", "Pixel OTA").put("build", "")
        setState(context, "starting", JSONObject())
        try {
            context.startForegroundService(Intent(context, LocalOtaService::class.java))
        } catch (e: Exception) {
            request = null
            setState(context, "failed", JSONObject().put("error", "Could not start OTA preparation."))
            throw e
        }
    }

    fun cancel() {
        cancel = true
    }

    @Synchronized
    fun execute(context: Context, finished: () -> Unit): Boolean {
        val pending = request ?: return running
        request = null
        running = true
        executor.execute {
            val token = ScreenOffShutdown.begin("preparing OTA")
            val work = File(root(context), job.getString("id"))
            val wakeLock = context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Wirehelm:OtaPreparation")
            try {
                wakeLock.acquire(TimeUnit.HOURS.toMillis(6))
                check(work.mkdirs()) { "Could not create the OTA working folder." }
                prepare(context, work, pending)
            } catch (e: Exception) {
                val details = JSONObject()
                if (!cancel) details.put("error", when (e) {
                    is IllegalArgumentException, is IllegalStateException -> e.message
                    else -> "Preparation could not finish during " + job.optString("phase") + "."
                })
                setState(context, if (cancel) "cancelled" else "failed", details)
            } finally {
                work.deleteRecursively()
                if (wakeLock.isHeld) wakeLock.release()
                ScreenOffShutdown.end(token)
                synchronized(this) { running = false }
                finished()
            }
        }
        return true
    }

    @Synchronized
    private fun setState(context: Context, phase: String, details: JSONObject) {
        val next = JSONObject(job.toString())
        if (next.optString("phase") != phase) {
            next.put("phaseStartedAt", System.currentTimeMillis())
            next.remove("processedBytes")
            next.remove("totalBytes")
        }
        details.keys().forEach { next.put(it, details.get(it)) }
        next.put("phase", phase)
        job = next
        if (!details.has("processedBytes")) {
            context.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE).edit().putString("last", next.toString()).apply()
        }
    }

    private fun prepare(context: Context, work: File, input: Request) {
        val runner = Runner(context, work)
        val source = File(work, "source.zip")
        runner.update("downloading", "{}")
        if (input.source.startsWith("content://")) {
            val uri = Uri.parse(input.source)
            val size = context.contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize } ?: -1
            context.contentResolver.openInputStream(uri)?.use { copySource(it, source, size, runner) }
                ?: error("Could not open the selected OTA.")
        } else {
            val connection = officialUrl(input.source).openConnection() as HttpsURLConnection
            try {
                connection.connectTimeout = 20_000
                connection.readTimeout = 20_000
                connection.instanceFollowRedirects = false
                check(connection.responseCode == 200) { "Google did not return a full OTA download." }
                connection.inputStream.use { copySource(it, source, connection.contentLengthLong, runner) }
            } finally {
                connection.disconnect()
            }
        }
        runner.update("keys", "{}")
        importKeys(context, input.keys, File(work, "keys"))
        verifyActiveCertificate(File(work, "keys/ota.crt"))
        val name = "frankel-wirehelm-${input.sha.take(12)}.zip"
        val plan = JSONObject().put("device", Build.DEVICE).put("timestamp", Build.TIME / 1000)
            .put("name", name).put("sha256", input.sha)
            .put("avbroot", tool(context, "avbroot").path).put("ksud", tool(context, "ksud").path)
            .put("custotaTool", tool(context, "custota").path)
        if (!Python.isStarted()) Python.start(AndroidPlatform(context))
        val prepared = JSONObject(Python.getInstance().getModule("ota_android")
            .callAttr("prepare", runner, work.path, plan.toString(), input.avbPass, input.otaPass).toString())
        check(!prepared.has("error")) { prepared.getString("error") }
        runner.update("publishing", "{}")
        val folder = "Download/Pixel-OTA/${name.removeSuffix(".zip")}-${work.name.take(8)}"
        publish(context, File(work, "output"), name, folder, prepared.getString("sha256"), runner)
        setState(context, "complete", prepared.put("name", name).put("folder", folder))
    }

    private fun officialUrl(text: String): URL {
        val url = runCatching { URL(text) }.getOrNull()
        require(url != null && url.protocol == "https" && url.host == "dl.google.com" &&
            url.port == -1 && url.userInfo == null && url.query == null &&
            url.path.startsWith("/dl/android/aosp/") && url.path.endsWith(".zip")) {
            "Enter Google’s full OTA ZIP link or choose a downloaded ZIP."
        }
        return url
    }

    private fun copySource(input: InputStream, file: File, size: Long, runner: Runner) {
        require(size <= 16 * GIB) { "The source exceeds the supported OTA size." }
        if (size > 0) check(file.parentFile!!.usableSpace >= size * 6 + 2 * GIB) {
            "Free at least six times the OTA size plus 2 GiB for preparation."
        }
        var bytes = 0L
        var nextCheck = 0L
        file.outputStream().buffered().use { output ->
            val buffer = ByteArray(1024 * 1024)
            while (true) {
                runner.checkCancelled()
                val count = input.read(buffer)
                if (count < 0) break
                bytes += count
                if (bytes >= nextCheck) {
                    check(bytes <= 16 * GIB && file.parentFile!!.usableSpace >= bytes * 5 + 2 * GIB) {
                        "The OTA exceeds the available preparation space."
                    }
                    runner.progress(bytes, size)
                    nextCheck = bytes + 32 * 1024 * 1024
                }
                output.write(buffer, 0, count)
            }
        }
        check(bytes > 0 && (size < 0 || bytes == size)) { "The source OTA is incomplete." }
    }

    private fun importKeys(context: Context, uri: Uri, destination: File) {
        val resolver = context.contentResolver
        val tree = DocumentsContract.getTreeDocumentId(uri)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri, tree)
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        check(destination.mkdir()) { "Could not create the signing workspace." }
        resolver.query(children, columns, null, null, null)?.use { rows ->
            while (rows.moveToNext()) {
                val name = rows.getString(1)
                if (name !in otaKeys) continue
                val file = File(destination, name)
                check(!file.exists()) { "The signing folder contains duplicate key names." }
                val document = DocumentsContract.buildDocumentUriUsingTree(uri, rows.getString(0))
                val bytes = resolver.openInputStream(document)?.use { it.readNBytes(65537) }
                check(bytes != null && bytes.isNotEmpty() && bytes.size <= 65536) { "Could not read a signing key." }
                if (name.endsWith(".key")) {
                    check(bytes.toString(Charsets.UTF_8).lineSequence().first().contains("ENCRYPTED")) {
                        "Use encrypted AVB and OTA private keys."
                    }
                }
                file.writeBytes(bytes)
                bytes.fill(0)
            }
        }
        check(otaKeys.all { File(destination, it).isFile }) {
            "The signing folder needs avb.key, ota.key, ota.crt and avb_pkmd.bin."
        }
    }

    private fun verifyActiveCertificate(file: File) {
        val factory = CertificateFactory.getInstance("X.509")
        val selected = file.inputStream().use { factory.generateCertificate(it).encoded }
        val trusted = ZipFile("/system/etc/security/otacerts.zip").use { archive ->
            archive.entries().asSequence().filterNot { it.isDirectory }.any { entry ->
                archive.getInputStream(entry).use { factory.generateCertificate(it).encoded.contentEquals(selected) }
            }
        }
        check(trusted) { "The OTA certificate is not trusted by this Pixel’s running firmware." }
    }

    private fun publish(context: Context, output: File, name: String, folder: String, sha: String, runner: Runner) {
        val resolver = context.contentResolver
        val entries = listOf(
            File(output, "signed-ota.zip") to name,
            File(output, "$name.csig") to "$name.csig",
            File(output, "frankel.json") to "frankel.json",
        )
        val staged = mutableListOf<Uri>()
        try {
            for ((input, filename) in entries) {
                runner.checkCancelled()
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/")
                    put(MediaStore.MediaColumns.MIME_TYPE, "application/octet-stream")
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: error("Could not create the Custota bundle.")
                staged.add(uri)
                resolver.openOutputStream(uri)?.buffered()?.use { stream ->
                    input.inputStream().use { source ->
                        val buffer = ByteArray(1024 * 1024)
                        var bytes = 0L
                        while (true) {
                            runner.checkCancelled()
                            val count = source.read(buffer)
                            if (count < 0) break
                            stream.write(buffer, 0, count)
                            bytes += count
                            if (bytes % (32 * 1024 * 1024) == 0L && filename == name) {
                                runner.progress(bytes, input.length())
                            }
                        }
                    }
                } ?: error("Could not write the Custota bundle.")
                val expected = if (filename == name) sha else runner.digest(input.path)
                val saved = resolver.openInputStream(uri)?.use { runner.hash(it) }
                check(saved == expected) { "The saved Custota bundle failed checksum verification." }
            }
            val visible = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            // Custota sees the manifest only after its ZIP and csig are visible.
            staged.forEach { check(resolver.update(it, visible, null, null) == 1) { "Could not publish the Custota bundle." } }
        } catch (e: Exception) {
            staged.forEach { runCatching { resolver.delete(it, null, null) } }
            throw e
        }
    }

    @Keep
    class Runner(private val context: Context, private val workspace: File) {
        fun checkCancelled() {
            check(!cancel) { "Cancelled." }
        }

        fun update(phase: String, details: String) = setState(context, phase, JSONObject(details))

        fun progress(bytes: Long, total: Long) = setState(context, job.optString("phase"),
            JSONObject().put("processedBytes", bytes).put("totalBytes", total))

        fun digest(path: String): String {
            val file = File(path)
            return file.inputStream().use { hash(it, file.length()) }
        }

        fun hash(stream: InputStream, total: Long = -1): String {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(1024 * 1024)
            var bytes = 0L
            while (true) {
                checkCancelled()
                val count = stream.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
                bytes += count
                if (total > 0 && bytes % (32 * 1024 * 1024) == 0L) progress(bytes, total)
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        fun runTool(arguments: String, directory: String, settings: String): String {
            checkCancelled()
            val array = JSONArray(arguments)
            val argv = List(array.length(), array::getString)
            check(listOf("avbroot", "ksud", "custota").any { tool(context, it).path == argv.first() })
            val builder = ProcessBuilder(argv).directory(File(directory)).redirectErrorStream(true)
            val options = JSONObject(settings)
            options.keys().forEach { builder.environment()[it] = options.getString(it) }
            builder.environment()["HOME"] = workspace.path
            val process = builder.start()
            process.outputStream.close()
            val tail = ArrayDeque<String>()
            val reader = Thread {
                process.inputStream.bufferedReader().useLines { lines ->
                    lines.forEach { line ->
                        if (tail.size == 60) tail.removeFirst()
                        tail.addLast(line.take(2000))
                    }
                }
            }.apply { isDaemon = true; start() }
            try {
                while (!process.waitFor(250, TimeUnit.MILLISECONDS)) checkCancelled()
                reader.join()
                check(process.exitValue() == 0) {
                    when (job.optString("phase")) {
                        "keys" -> "The signing key check failed. Check both keys and passphrases."
                        else -> "The OTA tool failed during ${job.optString("phase")}. No bundle was published."
                    }
                }
                return tail.joinToString("\n")
            } finally {
                if (process.isAlive) process.destroyForcibly()
            }
        }
    }
}

class LocalOtaService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTimeout(startId: Int, fgsType: Int) {
        LocalOtaJob.cancel()
        stopSelf()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "OTA preparation", NotificationManager.IMPORTANCE_LOW))
        startForeground(NOTIFICATION, Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Preparing rooted OTA")
            .setContentText("Open Wirehelm to see progress or cancel.")
            .setOngoing(true).build())
        if (!LocalOtaJob.execute(applicationContext) { stopSelf() }) stopSelf()
        return START_NOT_STICKY
    }
}
