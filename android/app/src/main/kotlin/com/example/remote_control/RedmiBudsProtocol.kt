package com.example.remote_control

import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.SecureRandom

internal enum class RedmiGesture(val route: String, val code: Int, val actions: List<Int>) {
    SINGLE("single", 4, listOf(8, 1, 2, 3, 4, 5)),
    DOUBLE("double", 1, listOf(8, 1, 2, 3, 4, 5)),
    TRIPLE("triple", 2, listOf(8, 1, 2, 3, 4, 5)),
    HOLD("hold", 3, listOf(8, 0)),
}

internal data class RedmiGestureUpdate(val gesture: RedmiGesture, val side: String, val action: Int) {
    init {
        require(side == "left" || side == "right")
        require(action in gesture.actions)
    }
}

/**
 * Redmi Buds 6 Active configuration over the paired RFCOMM service.
 * Packet layout and model capabilities cross-checked against Gadgetbridge's public
 * RedmiBuds protocol, including the vendor's challenge-response parameters.
 */
internal class RedmiBudsProtocol(inputStream: InputStream, private val output: OutputStream) {
    private val input = DataInputStream(inputStream)
    private var sequence = 0
    private data class Frame(val type: Int, val op: Int, val sequence: Int, val status: Int, val data: ByteArray) {
        val isRequest: Boolean get() = type and 0x40 != 0
    }

    fun inspect(update: RedmiGestureUpdate? = null): Map<String, Any?> {
        handshake()
        val info = deviceInfo()
        val before = gestures()
        if (update == null) return description(info, before)
        val slot = if (update.side == "left") 0 else 1
        val gesture = update.gesture.code
        val current = before[gesture] ?: throw IOException("The buds did not report this gesture.")
        if (current[slot] == update.action) return description(info, before)
        val write = byteArrayOf(5, 0, 2, gesture.toByte(), -1, -1)
        write[4 + slot] = update.action.toByte()
        request(0xf2, write)
        val after = gestures()
        val expected = before.toMutableMap()
        expected[gesture] = current.toMutableList().apply { this[slot] = update.action }
        if (after != expected) throw IOException("The buds did not confirm the requested mapping. Read settings again.")
        return description(info, after)
    }

    private fun description(info: Map<Int, ByteArray>, gestures: Map<Int, List<Int>>): Map<String, Any?> {
        val batteries = info[7]
        fun level(index: Int): Int? = batteries?.getOrNull(index)?.let { it.toInt() and 127 }?.takeIf { it <= 100 }
        fun firmware(offset: Int): String? = info[1]?.takeIf { it.size >= offset + 2 }
            ?.sliceArray(offset..offset + 1)?.joinToString(".") { "${it.toInt() ushr 4 and 15}.${it.toInt() and 15}" }

        return mapOf(
            "gestures" to RedmiGesture.entries.mapNotNull { gesture ->
                val assignment = gestures[gesture.code] ?: return@mapNotNull null
                mapOf("id" to gesture.route, "left" to assignment[0], "right" to assignment[1], "actions" to gesture.actions)
            },
            "leftBattery" to level(0), "rightBattery" to level(1), "caseBattery" to level(2),
            "firmware" to firmware(0), "secondFirmware" to firmware(2),
        )
    }

    private fun deviceInfo(): Map<Int, ByteArray> {
        val payload = reply(0x02, request(0x02, byteArrayOf(-1, -1, -1, -1)))
        val fields = mutableMapOf<Int, ByteArray>()
        var cursor = 0
        while (cursor < payload.size) {
            val length = payload[cursor].toInt() and 255
            if (length !in 1 until payload.size - cursor) throw IOException("Invalid device information.")
            fields[payload[cursor + 1].toInt() and 255] =
                payload.copyOfRange(cursor + 2, cursor + length + 1)
            cursor += length + 1
        }
        val model = byteArrayOf(0x27, 0x17, 0x50, 0x89.toByte())
        if (fields[3]?.contentEquals(model) != true) throw IOException("This device did not identify as the supported Redmi Buds 6 Active.")
        return fields
    }

    private fun gestures(): Map<Int, List<Int>> {
        val data = reply(0xf3, request(0xf3, byteArrayOf(0, 2)))
        if (data.size < 6 || data[2].toInt() != 2 || (data.size - 3) % 3 != 0) {
            throw IOException("Unexpected gesture settings from the buds.")
        }
        val settings = linkedMapOf<Int, List<Int>>()
        for (index in 3 until data.size step 3) {
            val key = data[index].toInt() and 255
            if (settings.put(key, listOf(data[index + 1].toInt() and 255, data[index + 2].toInt() and 255)) != null) {
                throw IOException("Duplicate gesture entry.")
            }
        }
        if (3 !in settings) throw IOException("The buds did not report long-press settings.")
        return settings
    }

    private fun handshake() {
        val nonce = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val initialSequence = request(0x50, byteArrayOf(1) + nonce)
        var confirmed = false
        var answered = false
        repeat(64) {
            val frame = read()
            when {
                frame.op == 0x50 && frame.type == 4 && frame.sequence == initialSequence && frame.status == 0 -> {
                    if (!confirmed) request(0x51, byteArrayOf(1, 0))
                    confirmed = true
                }
                frame.op == 0x50 && frame.isRequest && frame.data.size == 17 && frame.data[0].toInt() == 1 -> {
                    val response = RedmiBudsChallenge.solve(frame.data.copyOfRange(1, 17))
                    write(4, frame.op, frame.sequence, byteArrayOf(1) + response)
                    answered = true
                }
                frame.op == 0x51 && frame.isRequest && confirmed && answered -> {
                    write(4, frame.op, frame.sequence, byteArrayOf(1))
                    return
                }
                else -> acknowledgeNotification(frame)
            }
        }
        throw IOException("The buds did not complete the settings handshake.")
    }

    private fun reply(op: Int, requestSequence: Int): ByteArray {
        repeat(64) {
            val frame = read()
            if (frame.op == op && frame.type == 4 && frame.sequence == requestSequence) {
                if (frame.status != 0) throw IOException("The buds rejected the settings request.")
                return frame.data
            }
            acknowledgeNotification(frame)
        }
        throw IOException("The buds did not answer the settings request.")
    }

    private fun acknowledgeNotification(frame: Frame) {
        if (frame.isRequest && frame.op in setOf(0x0e, 0xf4)) {
            write(4, frame.op, frame.sequence, byteArrayOf())
        }
    }

    private fun request(op: Int, data: ByteArray): Int {
        val current = sequence++ and 255
        write(0xc4, op, current, data)
        return current
    }

    private fun write(type: Int, op: Int, seq: Int, data: ByteArray) {
        val response = type == 4
        val length = data.size + if (response) 2 else 1
        val packet = byteArrayOf(
            0xfe.toByte(), 0xdc.toByte(), 0xba.toByte(),
            type.toByte(), op.toByte(), (length ushr 8).toByte(), length.toByte(),
        ) + (if (response) byteArrayOf(0) else byteArrayOf()) + byteArrayOf(seq.toByte()) + data + (-17).toByte()
        output.write(packet)
        output.flush()
    }

    private fun read(): Frame {
        if (input.readUnsignedByte() != 0xfe || input.readUnsignedByte() != 0xdc ||
            input.readUnsignedByte() != 0xba
        ) throw IOException("Unexpected Bluetooth frame.")
        val type = input.readUnsignedByte()
        val op = input.readUnsignedByte()
        val size = input.readUnsignedShort()
        val prefix = if (type and 0x40 != 0) 1 else 2
        if (size !in prefix..4096) throw IOException("Invalid Bluetooth frame length.")
        val status = if (prefix == 2) input.readUnsignedByte() else 0
        val seq = input.readUnsignedByte()
        val data = ByteArray(size - prefix)
        input.readFully(data)
        if (input.readUnsignedByte() != 0xef) throw IOException("Incomplete Bluetooth frame.")
        return Frame(type, op, seq, status, data)
    }
}

/** SAFER+ variant used by this headset's paired configuration service. */
internal object RedmiBudsChallenge {
    private val exponents = IntArray(256).apply {
        var power = 1
        for (index in indices) {
            this[index] = power and 255
            power = power * 45 % 257
        }
    }
    private val logarithms = IntArray(256).apply { exponents.forEachIndexed { index, value -> this[value] = index } }
    private val mixing = listOf(
        "21114211224244g8", "2111421111212284", "11422242g8442111", "1142112184222111",
        "g822424411421121", "8411212211421121", "224244g821114211", "1121228421114211",
        "4244g82211211142", "2122841111211142", "44g8112142114222", "2284112142112111",
        "1121114244g82242", "1121114222841121", "421121114222g844", "4211211121118422",
    ).map { row -> row.map { it.digitToInt(17) } }
    private val seed = intArrayOf(17, 34, 51, 51, 34, 17, 17, 34, 51, 51, 34, 17, 17, 34, 51, 51)

    fun solve(nonce: ByteArray): ByteArray {
        require(nonce.size == 16)
        val register = IntArray(17)
        nonce.forEachIndexed { i, byte -> register[i] = byte.toInt() and 255 }
        register[15] = register[15] xor 6
        register[16] = register.take(16).fold(0, Int::xor)
        val keys = Array(17) { round ->
            if (round == 0) register.copyOf(16) else {
                for (i in register.indices) {
                    register[i] = ((register[i] shl 3) or (register[i] ushr 5)) and 255
                }
                IntArray(16) { index ->
                    val exponent = 17 * (round + 1) + index + 1
                    val bias = exponents[exponents[exponent and 255]]
                    (register[(round + index) % 17] + bias) and 255
                }
            }
        }
        fun xorFirst(index: Int) = (0x9999 and (1 shl index)) != 0
        fun combine(a: Int, b: Int, xor: Boolean) = if (xor) a xor b else (a + b) and 255
        var state = seed.copyOf()
        repeat(8) { round ->
            val substituted = IntArray(16) { i ->
                val xor = xorFirst(i)
                val value = if (round == 2) combine(state[i], seed[i], xor) else state[i]
                val mixed = combine(value, keys[round * 2][i], xor)
                combine(if (xor) exponents[mixed] else logarithms[mixed], keys[round * 2 + 1][i], !xor)
            }
            state = IntArray(16) { row ->
                mixing[row].indices.sumOf { column -> mixing[row][column] * substituted[column] } and 255
            }
        }
        return ByteArray(16) { i -> combine(state[i], keys[16][i], xorFirst(i)).toByte() }
    }
}
