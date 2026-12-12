package com.example.remote_control

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

internal class LocalOtaBridge(context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "remote_control/local_ota")

    init {
        val app = context.applicationContext
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "list" -> result.success(LocalOtaJob.status(app))
                    "start" -> {
                        LocalOtaJob.launch(app, JSONObject(call.arguments as String))
                        result.success(null)
                    }
                    "cancel" -> {
                        LocalOtaJob.cancel()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("OTA_FAILED", e.message, null)
            }
        }
    }

    fun detach() = channel.setMethodCallHandler(null)
}
