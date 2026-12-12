package com.example.remote_control

import android.Manifest
import android.app.Activity
import android.bluetooth.BluetoothManager
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal class RedmiBudsBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "remote_control/redmi_buds")
    private val worker = Executors.newSingleThreadExecutor()
    private val timer = Executors.newSingleThreadScheduledExecutor()
    private var pending: MethodChannel.Result? = null
    @Volatile private var detached = false

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "permission") {
                if (hasPermission()) result.success(true)
                else if (pending != null) result.error("BUSY", "Bluetooth permission is already open.", null)
                else {
                    pending = result
                    activity.requestPermissions(arrayOf(Manifest.permission.BLUETOOTH_CONNECT), REQUEST)
                }
                return@setMethodCallHandler
            }
            if (call.method !in listOf("read", "setGesture")) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (!hasPermission()) {
                result.error("PERMISSION", "Allow Nearby devices to connect to the buds.", null)
                return@setMethodCallHandler
            }
            val update = if (call.method == "setGesture") {
                val side = call.argument<String>("side")
                val value = call.argument<Int>("value")
                val gesture = RedmiGesture.entries.firstOrNull { it.route == call.argument<String>("gesture") }
                if (side == null || value == null || gesture == null ||
                    side !in listOf("left", "right") || value !in gesture.actions
                ) {
                    result.error("INVALID", "Choose a supported action for this gesture.", null)
                    return@setMethodCallHandler
                }
                RedmiGestureUpdate(gesture, side, value)
            } else null
            worker.execute {
                val response = runCatching { exchange(update) }
                activity.runOnUiThread {
                    if (!detached) response.fold({ result.success(it) }, {
                        result.error("BUDS", (it as? IOException)?.message ?: "Bluetooth access failed.", null)
                    })
                }
            }
        }
    }

    private fun hasPermission() = Build.VERSION.SDK_INT < 31 ||
        activity.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED

    private fun exchange(update: RedmiGestureUpdate?): Map<String, Any?> {
        val adapter = activity.getSystemService(BluetoothManager::class.java)?.adapter
        if (adapter == null || !adapter.isEnabled) throw IOException("Turn on Bluetooth first.")
        val buds = adapter.bondedDevices.filter { it.name.equals("Redmi Buds 6 Active", ignoreCase = true) }
        if (buds.size != 1) throw IOException("Pair exactly one Redmi Buds 6 Active in Android Bluetooth settings.")
        val service = UUID.fromString("0000fd2d-0000-1000-8000-00805f9b34fb")
        buds.single().createRfcommSocketToServiceRecord(service).use { socket ->
            val deadline = timer.schedule({ runCatching { socket.close() } }, 16, TimeUnit.SECONDS)
            try {
                try {
                    socket.connect()
                } catch (_: IOException) {
                    throw IOException("Could not open the buds’ settings connection. Close Xiaomi Earbuds or Gadgetbridge and retry.")
                }
                val protocol = RedmiBudsProtocol(socket.inputStream, socket.outputStream)
                return try {
                    protocol.inspect(update)
                } catch (error: IOException) {
                    if (!deadline.isDone && !socket.isConnected) throw IOException("The buds disconnected. Read the settings again.")
                    if (deadline.isDone) throw IOException("The buds did not answer in time. Read settings again before retrying.")
                    throw error
                }
            } finally {
                deadline.cancel(false)
            }
        }
    }

    fun onPermissionResult(requestCode: Int) {
        if (requestCode != REQUEST) return
        pending?.success(hasPermission())
        pending = null
    }

    fun detach() {
        detached = true
        pending?.success(false)
        pending = null
        channel.setMethodCallHandler(null)
        worker.shutdownNow()
        timer.shutdown()
    }

    private companion object {
        const val REQUEST = 2743
    }
}
