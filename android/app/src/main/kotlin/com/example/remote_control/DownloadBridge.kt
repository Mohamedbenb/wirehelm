package com.example.remote_control

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

class DownloadBridge(context: Context, messenger: BinaryMessenger) {
    private data class Partial(val sha256: String, val size: Long, val modified: Long)
    private data class Transfer(val uri: Uri, val stream: OutputStream, val partial: Partial?)

    private val resolver = context.contentResolver
    private val journal = context.getSharedPreferences("resumable_downloads", Context.MODE_PRIVATE)
    private val transfers = mutableMapOf<String, Transfer>()
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "remote_control/downloads")

    init {
        channel.setMethodCallHandler { call, result ->
            worker.execute {
                try {
                    if (Build.VERSION.SDK_INT < 29) error("Downloads require Android 10 or newer.")
                    val id = call.argument<String>("id")
                    val response = when (call.method) {
                        "begin" -> begin(call, null).getValue("id")
                        "beginResume" -> begin(call, Partial(
                            checksum(call),
                            (call.argument<Number>("size") ?: error("Missing OTA size")).toLong(),
                            (call.argument<Number>("modified") ?: -1).toLong(),
                        ))
                        "append" -> transfer(id).stream.write(call.argument<ByteArray>("bytes")!!)
                        "finish" -> finish(id)
                        "pause" -> transfers.remove(id)?.stream?.close()
                        "cancel" -> transfers.remove(id)?.let {
                            try { it.stream.close() } finally { discard(it) }
                        }
                        "discardResume" -> discardPartial(checksum(call))
                        else -> error("Unknown download operation")
                    }
                    main.post { result.success(if (response is Unit) null else response) }
                } catch (e: Exception) {
                    main.post { result.error("DOWNLOAD_FAILED", e.message, null) }
                }
            }
        }
    }

    private fun checksum(call: MethodCall): String =
        call.argument<String>("sha256")?.lowercase()?.takeIf { checksumPattern.matches(it) }
            ?: error("Invalid OTA checksum.")

    private fun transfer(id: String?): Transfer = transfers[id] ?: error("Download expired")

    private fun pending(uri: Uri): Boolean = resolver.query(
        uri, arrayOf(MediaStore.MediaColumns.IS_PENDING), null, null, null,
    )?.use { it.moveToFirst() && it.getInt(0) == 1 } ?: false

    private fun partialUri(sha256: String): Uri? =
        journal.getString(sha256, null)?.let(Uri::parse)?.takeIf(::pending)

    private fun forget(sha256: String) {
        journal.edit().remove(sha256).remove("$sha256.size").remove("$sha256.modified").commit()
    }

    private fun discardPartial(sha256: String) {
        check(transfers.values.none { it.partial?.sha256 == sha256 }) { "Pause the transfer first." }
        partialUri(sha256)?.let { resolver.delete(it, null, null) }
        forget(sha256)
    }

    private fun discard(transfer: Transfer) {
        resolver.delete(transfer.uri, null, null)
        transfer.partial?.let { forget(it.sha256) }
    }

    private fun fileSize(uri: Uri): Long =
        resolver.openFileDescriptor(uri, "r")?.use { it.statSize } ?: error("Cannot read download size.")

    private fun begin(call: MethodCall, partial: Partial?): Map<String, Any> {
        if (partial != null) {
            require(partial.size > 0) { "Invalid OTA size." }
            check(transfers.values.none { it.partial?.sha256 == partial.sha256 }) {
                "This OTA is already downloading."
            }
        }
        val sha = partial?.sha256
        var uri = sha?.let(::partialUri)
        var offset = 0L
        if (uri != null && partial != null) {
            offset = fileSize(uri)
            if (offset !in 0..partial.size ||
                journal.getLong("$sha.size", -1) != partial.size ||
                journal.getLong("$sha.modified", -1) != partial.modified
            ) {
                discardPartial(partial.sha256)
                uri = null
                offset = 0
            }
        }
        if (uri == null) {
            val name = call.argument<String>("name")!!.substringAfterLast('/').substringAfterLast('\\')
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, if (name.endsWith(".png")) "image/png" else "application/octet-stream")
                put(MediaStore.MediaColumns.RELATIVE_PATH, "Download/Node Cockpit")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: error("Cannot create download")
            if (partial != null && !journal.edit().putString(partial.sha256, uri.toString())
                    .putLong("${partial.sha256}.size", partial.size)
                    .putLong("${partial.sha256}.modified", partial.modified).commit()) {
                resolver.delete(uri, null, null)
                error("Cannot save OTA resume information.")
            }
        }
        val stream = try {
            resolver.openOutputStream(uri, if (partial == null) "w" else "wa") ?: error("Cannot open download")
        } catch (e: Exception) {
            if (partial == null) resolver.delete(uri, null, null)
            throw e
        }
        val token = UUID.randomUUID().toString()
        transfers[token] = Transfer(uri, BufferedOutputStream(stream, 256 * 1024), partial)
        return mapOf("id" to token, "offset" to offset)
    }

    private fun finish(id: String?) {
        val transfer = transfer(id)
        transfer.stream.close()
        val partial = transfer.partial
        if (partial != null) {
            check(fileSize(transfer.uri) == partial.size) { "Incomplete download." }
            val digest = MessageDigest.getInstance("SHA-256")
            val source = resolver.openInputStream(transfer.uri) ?: error("Cannot verify downloaded OTA.")
            source.use {
                val buffer = ByteArray(512 * 1024)
                while (true) {
                    val count = it.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            if (actual != partial.sha256) {
                transfers.remove(id)
                discard(transfer)
                error("OTA SHA-256 mismatch. Resume will start a new copy.")
            }
        }
        check(resolver.update(transfer.uri, ContentValues().apply {
            put(MediaStore.MediaColumns.IS_PENDING, 0)
        }, null, null) == 1) { "Cannot publish download." }
        transfers.remove(id)
        partial?.let { forget(it.sha256) }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        worker.execute {
            transfers.values.forEach {
                runCatching { it.stream.close() }
                if (it.partial == null) runCatching { discard(it) }
            }
            transfers.clear()
        }
    }

    companion object {
        private val checksumPattern = Regex("[a-f0-9]{64}")
        private val worker = Executors.newSingleThreadExecutor()
    }
}
