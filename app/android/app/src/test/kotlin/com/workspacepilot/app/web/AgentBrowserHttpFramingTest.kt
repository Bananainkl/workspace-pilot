package com.workspacepilot.app.web

import com.workspacepilot.app.links.LinksPlugin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream

class AgentBrowserHttpFramingTest {
    @Test
    fun parseHttpRequestHandlesMultiByteUtf8ContentLength() {
        val bodyBytes = """{"text":"立即登录 🚀 工作區同步","selector":"#submit"}""".toByteArray(Charsets.UTF_8)
        // UTF-8 byte length is strictly greater than UTF-16 char length; old char reader blocked until timeout.
        assertTrue(bodyBytes.size > """{"text":"立即登录 🚀 工作區同步","selector":"#submit"}""".length)

        val headers = (
            "POST /type HTTP/1.1\r\n" +
                "Host: 127.0.0.1:12345\r\n" +
                "X-Agent-Token: secret-token\r\n" +
                "Content-Length: ${bodyBytes.size}\r\n" +
                "\r\n"
            ).toByteArray(Charsets.US_ASCII)

        val parsed = AgentBrowserPlugin.parseHttpRequest(ByteArrayInputStream(headers + bodyBytes))
        assertNotNull(parsed)
        parsed!!
        assertEquals("POST", parsed.method)
        assertEquals("/type", parsed.path)
        assertEquals("secret-token", parsed.headers["x-agent-token"])
        assertEquals("""{"text":"立即登录 🚀 工作區同步","selector":"#submit"}""", parsed.body)
        assertFalse(parsed.contentLengthTooLarge)
    }

    @Test
    fun parseHttpRequestRejectsOversizedContentLength() {
        val raw = (
            "POST /open HTTP/1.1\r\n" +
                "Content-Length: ${AgentBrowserPlugin.MAX_BODY_BYTES + 1}\r\n" +
                "\r\n"
            ).toByteArray(Charsets.US_ASCII)

        val parsed = AgentBrowserPlugin.parseHttpRequest(ByteArrayInputStream(raw))
        assertNotNull(parsed)
        assertTrue(parsed!!.contentLengthTooLarge)
    }

    @Test
    fun linksPluginAcceptsAndNormalizesWorkspacePilotAndDshgoSchemes() {
        assertTrue(LinksPlugin.isSupportedLinkScheme("dshgo"))
        assertTrue(LinksPlugin.isSupportedLinkScheme("workspacepilot"))
        assertTrue(LinksPlugin.isSupportedLinkScheme("https"))
        assertFalse(LinksPlugin.isSupportedLinkScheme("file"))
        assertEquals("dshgo://session/abc-123", LinksPlugin.normalizeIncomingUri("workspacepilot://session/abc-123"))
        assertEquals("dshgo://session/abc-123", LinksPlugin.normalizeIncomingUri("dshgo://session/abc-123"))
        assertEquals("https://example.com/workspace-pilot/", LinksPlugin.normalizeIncomingUri("https://example.com/workspace-pilot/"))
    }
}
