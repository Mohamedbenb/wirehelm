package com.example.remote_control

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import android.os.Handler
import android.os.Looper
import java.io.InputStream
import java.util.concurrent.Executors

class UploadBridge(private val activity: MainActivity, messenger: BinaryMessenger) {
    companion object {
        const val REQUEST = 7412
        private const val TEXT_FILE_LIMIT = 32 * 1024
    }
    private val channel = MethodChannel(messenger, "remote_control/uploads")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var selection: MethodChannel.Result? = null
    private var stream: InputStream? = null
    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "pick" || call.method == "pickFolder") {
                if (selection != null) { result.error("UPLOAD_BUSY", "File picker is already open.", null) }
                else {
                    selection = result
                    try {
                        val intent = if (call.method == "pickFolder") {
                            Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        } else Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "*/*"; addCategory(Intent.CATEGORY_OPENABLE)
                        }
                        activity.startActivityForResult(intent, REQUEST)
                    } catch (e: Exception) { selection = null; result.error("UPLOAD_FAILED", e.message, null) }
                }
            } else worker.execute {
                try {
                    val response = when (call.method) {
                        "readTextFile" -> {
                            val uri = Uri.parse(call.argument<String>("uri") ?: error("Missing file URI"))
                            val input = activity.contentResolver.openInputStream(uri)
                                ?: error("Cannot open selected file.")
                            input.use {
                                val buffer = ByteArray(TEXT_FILE_LIMIT + 1)
                                var length = 0
                                while (length < buffer.size) {
                                    val count = it.read(buffer, length, buffer.size - length)
                                    if (count < 0) break
                                    check(count > 0) { "Could not read selected file." }
                                    length += count
                                }
                                if (length > TEXT_FILE_LIMIT) {
                                    main.post { result.error("TEXT_FILE_TOO_LARGE", null, null) }
                                    return@execute
                                }
                                buffer.copyOf(length)
                            }
                        }
                        "open" -> {
                            stream?.close()
                            stream = activity.contentResolver.openInputStream(Uri.parse(call.argument<String>("uri") ?: error("Missing file URI"))) ?: error("Cannot open selected file.")
                            null
                        }
                        "read" -> {
                            val buffer = ByteArray(256 * 1024)
                            val count = (stream ?: error("Select a file first.")).read(buffer)
                            if (count < 0) ByteArray(0) else buffer.copyOf(count)
                        }
                        "close" -> { stream?.close(); stream = null; null }
                        else -> error("Unknown upload operation")
                    }
                    main.post { result.success(response) }
                } catch (e: Exception) { main.post { result.error("UPLOAD_FAILED", e.message, null) } }
            }
        }
    }
    fun selected(code: Int, data: Intent?) {
        val result = selection ?: return
        selection = null
        val uri = data?.data
        if (code != Activity.RESULT_OK || uri == null) { result.success(null); return }
        if (android.provider.DocumentsContract.isTreeUri(uri)) {
            result.success(mapOf("name" to android.provider.DocumentsContract.getTreeDocumentId(uri).substringAfterLast('/'), "uri" to uri.toString()))
            return
        }
        worker.execute {
            try {
                var name = "upload.bin"
                var size: Long? = null
                activity.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val n = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val s = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (n >= 0) name = cursor.getString(n)
                        if (s >= 0 && !cursor.isNull(s)) size = cursor.getLong(s)
                    }
                }
                val info = mapOf("name" to name, "size" to size, "uri" to uri.toString())
                main.post { result.success(info) }
            } catch (e: Exception) { main.post { result.error("UPLOAD_FAILED", e.message, null) } }
        }
    }
    fun detach() {
        channel.setMethodCallHandler(null)
        selection?.error("UPLOAD_CANCELLED", "File picker closed.", null)
        selection = null
        worker.execute { stream?.close(); stream = null }
        worker.shutdown()
    }
}
