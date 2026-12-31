package com.example.onfeed

import java.io.IOException
import java.net.Inet4Address
import java.net.InetAddress
import java.net.ProtocolException
import java.net.Proxy
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.URI
import java.net.UnknownHostException

/**
 * Refuses private and local addresses to this app's Java HTTP requests.
 *
 * Media3 plays through `HttpURLConnection`, and its plugin offers no hook for
 * the redirects and playlist entries it follows. `HttpURLConnection` asks the
 * default [ProxySelector] before it opens any connection, those included, so
 * that is where they are checked. Every address that passes is left to the
 * selector that was there before: the device's own proxy settings still apply.
 *
 * This is the whole process's selector, but nothing else here has a private
 * address to reach over HTTP: Dart and libmpv open their own sockets. The
 * rules are those of `NetworkDestinationValidator` in Dart; change both
 * together. See docs/streaming_security.md (SEC-01).
 */
object PrivateAddressGuard {
    /**
     * Safe to repeat, and repeated before Media3 opens a stream: Android puts
     * its own selector back when the network's proxy settings change.
     */
    fun install() {
        val current = ProxySelector.getDefault()
        if (current !is Selector) ProxySelector.setDefault(Selector(current))
    }

    private class Selector(private val next: ProxySelector?) : ProxySelector() {
        override fun select(uri: URI): List<Proxy> {
            if (uri.scheme.equals("http", true) || uri.scheme.equals("https", true)) {
                hostOf(uri)?.let(::refusePrivate)
            }
            return next?.select(uri) ?: listOf(Proxy.NO_PROXY)
        }

        override fun connectFailed(uri: URI?, address: SocketAddress?, failure: IOException?) {
            next?.connectFailed(uri, address, failure)
        }
    }

    /** [URI.getHost] is null for names it finds invalid, such as `a_b.example`. */
    private fun hostOf(uri: URI): String? =
        uri.host ?: uri.rawAuthority?.substringAfterLast('@')?.replace(Regex(":\\d*$"), "")

    /**
     * Throws, rather than answering with a dead proxy: after the proxies it is
     * given, `HttpURLConnection` tries a direct connection. A
     * [ProtocolException] is the one it reports at once: any other
     * [IOException] thrown here it takes for a passing fault, and it asks
     * again without end.
     */
    private fun refusePrivate(host: String) {
        val addresses = try {
            InetAddress.getAllByName(host.removeSurrounding("[", "]"))
        } catch (_: UnknownHostException) {
            return // Nothing to reach directly; a proxy may know the name.
        }
        if (!addresses.all { isPublic(it) }) throw ProtocolException("Private address refused")
    }

    internal fun isPublic(address: InetAddress): Boolean {
        val bytes = IntArray(address.address.size) { address.address[it].toInt() and 0xff }
        if (address is Inet4Address) {
            val (a, b, c) = bytes
            return !(a == 0 || a == 10 || a == 127 || a >= 224 ||
                (a == 100 && b in 64..127) ||
                (a == 169 && b == 254) ||
                (a == 172 && b in 16..31) ||
                (a == 192 && (b == 0 || b == 2 || b == 168 || (b == 88 && c == 99))) ||
                (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) ||
                (a == 203 && b == 0 && c == 113))
        }
        // NAT64: IPv4 hosts as IPv6-only networks present them.
        if (bytes[0] == 0 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b &&
            (4..11).all { bytes[it] == 0 }
        ) {
            return isPublic(InetAddress.getByAddress(address.address.copyOfRange(12, 16)))
        }
        // Global unicast only, without its special-use, documentation and
        // 6to4 ranges.
        if (bytes[0] and 0xe0 != 0x20) return false
        val second = (bytes[2] shl 8) or bytes[3]
        return when {
            bytes[0] == 0x20 && bytes[1] == 0x01 -> second > 0x01ff && second != 0x0db8
            bytes[0] == 0x20 && bytes[1] == 0x02 -> false
            bytes[0] == 0x3f && bytes[1] == 0xff -> bytes[2] >= 0x10
            else -> true
        }
    }
}
