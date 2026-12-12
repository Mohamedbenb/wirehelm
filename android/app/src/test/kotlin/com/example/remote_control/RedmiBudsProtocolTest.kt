package com.example.remote_control

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RedmiBudsProtocolTest {
    @Test fun acceptsPeerHandshakeWithEitherRequestType() {
        for (peerType in listOf(0xc0, 0xc4)) {
            val (settings, outgoing) = update(peerType, RedmiGesture.HOLD, "left", 8)
            assertTrue(outgoing.containsFrame(frame(0xc4, 0xf2, 4, 5, 0, 2, 3, 8, 255)))
            assertEquals(mapOf(
                "id" to "hold", "left" to 8, "right" to 0, "actions" to listOf(8, 0),
            ), (settings["gestures"] as List<*>).last())
        }
    }

    @Test fun writesOnlyTheRequestedTapAndSide() {
        val expectedCodes = mapOf(RedmiGesture.SINGLE to 4, RedmiGesture.DOUBLE to 1, RedmiGesture.TRIPLE to 2)
        for ((gesture, code) in expectedCodes) {
            val (settings, outgoing) = update(0xc4, gesture, "right", 5)
            assertTrue(outgoing.containsFrame(frame(0xc4, 0xf2, 4, 5, 0, 2, code, 255, 5)))
            val mappings = (settings["gestures"] as List<*>).map { it as Map<*, *> }
            assertEquals(5, mappings.single { it["id"] == gesture.route }["right"])
            assertEquals(1, mappings.single { it["id"] == gesture.route }["left"])
            assertEquals(4, mappings.size)
        }
    }

    private fun update(peerType: Int, gesture: RedmiGesture, side: String, action: Int):
        Pair<Map<String, Any?>, ByteArray> {
        val mappings = listOf(1, 1, 1, 2, 1, 1, 3, 0, 0, 4, 1, 1)
        val after = mappings.toMutableList()
        val index = mappings.chunked(3).indexOfFirst { it[0] == gesture.code } * 3
        after[index + if (side == "left") 1 else 2] = action
        val beforePayload = (listOf(14, 0, 2) + mappings).toIntArray()
        val afterPayload = (listOf(14, 0, 2) + after).toIntArray()
        val incoming = frame(4, 0x50, 0) +
            frame(4, 0x51, 1, 1) +
            frame(peerType, 0x50, 10, 1, *IntArray(16) { it }) +
            frame(peerType, 0x51, 11, 1, 0) +
            frame(4, 0x02, 2, 5, 3, 0x27, 0x17, 0x50, 0x89) +
            frame(4, 0xf3, 3, *beforePayload) +
            frame(4, 0xf3, 5, *afterPayload)
        val outgoing = ByteArrayOutputStream()
        val result = RedmiBudsProtocol(ByteArrayInputStream(incoming), outgoing)
            .inspect(RedmiGestureUpdate(gesture, side, action))
        return result to outgoing.toByteArray()
    }

    private fun ByteArray.containsFrame(frame: ByteArray): Boolean =
        toList().windowed(frame.size).contains(frame.toList())

    private fun frame(type: Int, op: Int, seq: Int, vararg payload: Int): ByteArray {
        val prefix = if (type == 4) listOf(0, seq) else listOf(seq)
        val size = prefix.size + payload.size
        return (listOf(0xfe, 0xdc, 0xba, type, op, size ushr 8, size and 255) +
            prefix + payload.toList() + 0xef).map(Int::toByte).toByteArray()
    }
}
