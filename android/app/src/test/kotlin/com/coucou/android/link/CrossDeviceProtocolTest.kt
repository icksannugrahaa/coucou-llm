package com.coucou.android.link

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CrossDeviceProtocolTest {
    @Test
    fun capabilitiesIncludeAllCrossDeviceFeatures() {
        assertTrue(Protocol.CAP_CLIPBOARD in Protocol.CAPABILITIES)
        assertTrue(Protocol.CAP_FILES in Protocol.CAPABILITIES)
        assertTrue(Protocol.CAP_NOTIFICATIONS in Protocol.CAPABILITIES)
        assertTrue(Protocol.CAP_SCREEN in Protocol.CAPABILITIES)
    }

    @Test
    fun clipboardMessagesDecodeAndEncodeCleanly() {
        val sync = Wire.decodeServer("""{"type":"clipSync","id":"c1","text":"hello mac","app":"Xcode","pinned":true,"ts":1700000000000}""")
        assertEquals(ServerMsg.ClipSync("c1", "hello mac", "Xcode", true, 1700000000000L), sync)

        val pin = Wire.decodeServer("""{"type":"clipPin","id":"c1","text":"hello mac","pinned":false}""")
        assertEquals(ServerMsg.ClipPin("c1", "hello mac", false), pin)

        val rem = Wire.decodeServer("""{"type":"clipRemove","id":"c1","text":"hello mac"}""")
        assertEquals(ServerMsg.ClipRemove("c1", "hello mac"), rem)

        val encoded = Wire.encode(ClientMsg.ClipSync("c2", "from phone", "Pixel", false, 123L))
        assertTrue(encoded.contains(""""type":"clipSync""""))
        assertTrue(encoded.contains(""""text":"from phone""""))
    }

    @Test
    fun fileTransferMessagesValidateLimits() {
        val start = Wire.decodeServer("""{"type":"fileStart","id":"f1","name":"../../photo.png","size":1024,"mime":"image/png","sha256":"abc","chunks":1}""")
        assertEquals(ServerMsg.FileStart("f1", "photo.png", 1024, "image/png", "abc", 1), start)

        val chunk = Wire.decodeServer("""{"type":"fileChunk","id":"f1","seq":0,"data":"AQID"}""")
        assertEquals(ServerMsg.FileChunk("f1", 0, "AQID"), chunk)

        val end = Wire.decodeServer("""{"type":"fileEnd","id":"f1"}""")
        assertEquals(ServerMsg.FileEnd("f1"), end)

        val ack = Wire.decodeServer("""{"type":"fileAck","id":"f1","ok":true}""")
        assertEquals(ServerMsg.FileAck("f1", true, null), ack)
    }

    @Test
    fun notificationAndScreenMessagesDecodeCleanly() {
        val macNotif = Wire.decodeServer("""{"type":"macNotif","id":"n1","app":"Slack","title":"Deploy","text":"Done","ts":555}""")
        assertEquals(ServerMsg.MacNotif("n1", "Slack", "Deploy", "Done", 555L), macNotif)

        val reply = Wire.decodeServer("""{"type":"phoneNotifReply","id":"k1","text":"On my way"}""")
        assertEquals(ServerMsg.PhoneNotifReply("k1", "On my way"), reply)

        val ctrl = Wire.decodeServer("""{"type":"screenControl","action":"start","maxWidth":440,"quality":55,"fps":10}""")
        assertEquals(ServerMsg.ScreenControl("start", 440, 55, 10), ctrl)

        val input = Wire.decodeServer("""{"type":"screenInput","kind":"tap","x":0.5,"y":0.25}""") as? ServerMsg.ScreenInput
        assertNotNull(input)
        assertEquals("tap", input!!.kind)
        assertEquals(0.5, input.x, 0.001)
        assertEquals(0.25, input.y, 0.001)

        val stateEncoded = Wire.encode(ClientMsg.ScreenState(true, 440, 960, true, null))
        assertTrue(stateEncoded.contains(""""type":"screenState""""))
        assertFalse(stateEncoded.contains(""""error""""))
    }
}
