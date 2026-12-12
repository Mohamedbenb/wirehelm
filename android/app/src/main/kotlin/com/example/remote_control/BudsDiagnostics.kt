package com.example.remote_control

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

internal class BudsDiagnostics(context: Context, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val channel = EventChannel(messenger, "remote_control/buds_diagnostics")
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)
    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build()
    private var sink: EventChannel.EventSink? = null
    private var startedAt = 0L
    private var lastState: AudioState? = null

    private data class AudioState(val level: Int, val max: Int, val playing: Boolean, val route: String) {
        fun summary() = "Media volume $level/$max · ${if (playing) "playing" else "idle"} · $route"
    }

    private val tick = object : Runnable {
        override fun run() {
            val target = sink ?: return
            if (SystemClock.elapsedRealtime() - startedAt >= 120_000L) {
                emit("Capture ended")
                stop()
                target.endOfStream()
                return
            }

            val state = snapshot()
            val previous = lastState
            val label = when {
                previous == null -> "Started"
                previous.level != state.level -> "Media volume ${previous.level} → ${state.level}"
                previous.playing != state.playing -> "Playback changed"
                previous.route != state.route -> "Media route changed"
                else -> null
            }
            if (label != null) emit(label, state)
            lastState = state
            main.postDelayed(this, 200L)
        }
    }

    init {
        channel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        stop()
        sink = events
        startedAt = SystemClock.elapsedRealtime()
        tick.run()
    }

    override fun onCancel(arguments: Any?) = stop()

    fun observe(event: KeyEvent) {
        if (sink == null || event.action != KeyEvent.ACTION_DOWN || event.repeatCount != 0 ||
            event.device?.isExternal != true
        ) return
        val label = when (event.keyCode) {
            KeyEvent.KEYCODE_VOLUME_UP -> "Volume up"
            KeyEvent.KEYCODE_VOLUME_DOWN -> "Volume down"
            KeyEvent.KEYCODE_VOLUME_MUTE -> "Mute"
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> "Play/pause"
            KeyEvent.KEYCODE_MEDIA_PLAY -> "Play"
            KeyEvent.KEYCODE_MEDIA_PAUSE -> "Pause"
            KeyEvent.KEYCODE_MEDIA_NEXT -> "Next track"
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> "Previous track"
            KeyEvent.KEYCODE_HEADSETHOOK -> "Headset button"
            KeyEvent.KEYCODE_VOICE_ASSIST, KeyEvent.KEYCODE_ASSIST -> "Assistant"
            else -> return
        }
        emit("External input · $label")
    }

    private fun emit(label: String, state: AudioState = snapshot()) {
        sink?.success(mapOf(
            "ms" to (SystemClock.elapsedRealtime() - startedAt),
            "label" to label,
            "state" to state.summary(),
        ))
    }

    private fun snapshot(): AudioState {
        val routes = if (Build.VERSION.SDK_INT >= 33) {
            runCatching { audio.getAudioDevicesForAttributes(attributes).map { routeType(it.type) } }
                .getOrDefault(emptyList())
        } else emptyList()
        return AudioState(
            audio.getStreamVolume(AudioManager.STREAM_MUSIC),
            audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC),
            audio.isMusicActive,
            routes.distinct().joinToString(", ").ifEmpty { "Route unavailable" },
        )
    }

    private fun routeType(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "Bluetooth media"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "Bluetooth call audio"
        AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLE_SPEAKER -> "Bluetooth LE audio"
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Phone speaker"
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "Phone earpiece"
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Wired headphones"
        AudioDeviceInfo.TYPE_USB_HEADSET -> "USB headset"
        else -> "Other output"
    }

    private fun stop() {
        main.removeCallbacks(tick)
        sink = null
        lastState = null
    }

    fun detach() {
        stop()
        channel.setStreamHandler(null)
    }
}
