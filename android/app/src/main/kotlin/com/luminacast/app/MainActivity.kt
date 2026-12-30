package com.luminacast.app

import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val lifecycleChannelName = "com.luminacast/lifecycle"
    private val chromecastChannelName = "com.luminacast/chromecast"
    private val dlnaSsdpChannelName = "com.luminacast/dlna_ssdp"

    private var discoveryLock: WifiManager.MulticastLock? = null
    private val ioExecutor = Executors.newCachedThreadPool()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, lifecycleChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquireMulticastLock" -> {
                        val ok = acquireDiscoveryMulticastLock()
                        result.success(ok)
                    }
                    "releaseMulticastLock" -> {
                        releaseDiscoveryMulticastLock()
                        result.success(null)
                    }
                    "startKeepAlive" -> {
                        val title = call.argument<String>("title") ?: "正在投屏"
                        val intent = Intent(this, CastForegroundService::class.java).apply {
                            putExtra(CastForegroundService.EXTRA_TITLE, title)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(null)
                    }
                    "stopKeepAlive" -> {
                        stopService(Intent(this, CastForegroundService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, dlnaSsdpChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "discoverLocations" -> {
                        val timeoutMs = call.argument<Int>("timeoutMs") ?: 3500
                        ioExecutor.execute {
                            val payload = discoverSsdpLocationsNative(timeoutMs)
                            runOnUiThread { result.success(payload) }
                        }
                    }
                    "probeLocation" -> {
                        // 直连探测指定设备描述地址，用于部分不响应组播 M-SEARCH 的投屏器。
                        val url = call.argument<String>("url") ?: ""
                        ioExecutor.execute {
                            val payload = probeLocationNative(url)
                            runOnUiThread { result.success(payload) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, chromecastChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "discover" -> {
                        acquireDiscoveryMulticastLock()
                        // Google Cast SDK integration hook: attach CastContext / MediaRouter discovery here.
                        result.success(emptyList<Map<String, Any>>())
                    }
                    "loadMedia" -> {
                        result.error(
                            "CAST_SDK_NOT_LINKED",
                            "请在 android/app/build.gradle 中添加 play-services-cast-framework 依赖以启用 Chromecast",
                            null
                        )
                    }
                    "play", "pause", "stop", "seek", "setVolume" -> result.success(null)
                    else -> result.notImplemented()
                }
            }
    }

    private fun acquireDiscoveryMulticastLock(): Boolean {
        return try {
            if (discoveryLock?.isHeld == true) return true
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            discoveryLock = wifi.createMulticastLock("lumina_discovery").apply {
                setReferenceCounted(false)
                acquire()
            }
            discoveryLock?.isHeld == true
        } catch (_: Throwable) {
            false
        }
    }

    private fun releaseDiscoveryMulticastLock() {
        try {
            if (discoveryLock?.isHeld == true) {
                discoveryLock?.release()
            }
        } catch (_: Throwable) {}
    }

    private fun discoverSsdpLocationsNative(timeoutMs: Int): Map<String, Any> {
        val lockAcquired = acquireDiscoveryMulticastLock()
        val locations = LinkedHashSet<String>()
        val interfaceSummaries = ArrayList<String>()
        val errors = ArrayList<String>()
        var packetCount = 0

        val ssdpHost = "239.255.255.250"
        val ssdpPort = 1900
        val searchTargets = listOf(
            "ssdp:all",
            "upnp:rootdevice",
            "urn:schemas-upnp-org:device:MediaRenderer:1",
            "urn:schemas-upnp-org:service:AVTransport:1"
        )

        val candidateInterfaces = findLanInterfaces()
        for ((iface, addr) in candidateInterfaces) {
            interfaceSummaries.add("${iface.name}:${addr.hostAddress}")
        }

        val socketsToClose = ArrayList<DatagramSocket>()
        try {
            val groupAddr = InetAddress.getByName(ssdpHost)
            val targets = if (candidateInterfaces.isEmpty()) {
                listOf<Pair<NetworkInterface?, InetAddress?>>(null to null)
            } else {
                candidateInterfaces
            }

            val threads = ArrayList<Thread>()
            for ((iface, _) in targets) {
                val t = Thread {
                    var socket: MulticastSocket? = null
                    try {
                        socket = MulticastSocket(0)
                        socket.reuseAddress = true
                        socket.broadcast = true
                        socket.timeToLive = 4
                        socket.soTimeout = 350
                        if (iface != null) {
                            try {
                                socket.networkInterface = iface
                            } catch (_: Throwable) {}
                        }
                        synchronized(socketsToClose) {
                            socketsToClose.add(socket)
                        }

                        // Send 2 rounds of M-SEARCH across all common ST targets
                        for (round in 0 until 2) {
                            for (st in searchTargets) {
                                val msg = ("M-SEARCH * HTTP/1.1\r\n" +
                                    "HOST: $ssdpHost:$ssdpPort\r\n" +
                                    "MAN: \"ssdp:discover\"\r\n" +
                                    "MX: 2\r\n" +
                                    "ST: $st\r\n" +
                                    "USER-AGENT: Android/14 UPnP/1.1 LuminaCast/1.0\r\n\r\n").toByteArray(Charsets.UTF_8)
                                val packet = DatagramPacket(msg, msg.size, groupAddr, ssdpPort)
                                try {
                                    socket.send(packet)
                                } catch (_: Throwable) {}
                            }
                            if (round == 0) {
                                Thread.sleep(250)
                            }
                        }

                        val deadline = System.currentTimeMillis() + timeoutMs
                        val buf = ByteArray(4096)
                        while (System.currentTimeMillis() < deadline) {
                            try {
                                val rx = DatagramPacket(buf, buf.size)
                                socket.receive(rx)
                                val text = String(rx.data, 0, rx.length, Charsets.UTF_8)
                                if (isDiscoveryReply(text)) synchronized(locations) {
                                    packetCount++
                                    extractLocationHeader(text)?.let { locations.add(it) }
                                }
                            } catch (_: SocketTimeoutException) {
                                // Continue polling until deadline
                            }
                        }
                    } catch (e: Throwable) {
                        synchronized(errors) {
                            errors.add("${iface?.name ?: "any"}: ${e.message ?: e.javaClass.simpleName}")
                        }
                    } finally {
                        try {
                            socket?.close()
                        } catch (_: Throwable) {}
                    }
                }
                t.start()
                threads.add(t)
            }

            // Also listen passively on 239.255.255.250:1900 for SSDP NOTIFY advertisements.
            val notifyThread = Thread {
                var notifySocket: MulticastSocket? = null
                try {
                    notifySocket = MulticastSocket(ssdpPort).apply {
                        reuseAddress = true
                        soTimeout = 350
                    }
                    val primaryIface = candidateInterfaces.firstOrNull()?.first
                    if (primaryIface != null) {
                        try {
                            notifySocket.joinGroup(
                                java.net.InetSocketAddress(groupAddr, ssdpPort),
                                primaryIface
                            )
                        } catch (_: Throwable) {
                            @Suppress("DEPRECATION")
                            notifySocket.joinGroup(groupAddr)
                        }
                    } else {
                        @Suppress("DEPRECATION")
                        notifySocket.joinGroup(groupAddr)
                    }
                    synchronized(socketsToClose) {
                        socketsToClose.add(notifySocket)
                    }
                    val deadline = System.currentTimeMillis() + timeoutMs
                    val buf = ByteArray(4096)
                    while (System.currentTimeMillis() < deadline) {
                        try {
                            val rx = DatagramPacket(buf, buf.size)
                            notifySocket.receive(rx)
                            val text = String(rx.data, 0, rx.length, Charsets.UTF_8)
                            if (isDiscoveryReply(text)) synchronized(locations) {
                                packetCount++
                                extractLocationHeader(text)?.let { locations.add(it) }
                            }
                        } catch (_: SocketTimeoutException) {
                        }
                    }
                } catch (_: Throwable) {
                } finally {
                    try {
                        notifySocket?.close()
                    } catch (_: Throwable) {}
                }
            }
            notifyThread.start()
            threads.add(notifyThread)

            for (t in threads) {
                t.join(timeoutMs.toLong() + 1200L)
            }
        } catch (e: Throwable) {
            errors.add(e.message ?: e.javaClass.simpleName)
        } finally {
            for (s in socketsToClose) {
                try {
                    if (!s.isClosed) s.close()
                } catch (_: Throwable) {}
            }
        }

        return mapOf(
            "locations" to locations.toList(),
            "lockAcquired" to lockAcquired,
            "interfaces" to interfaceSummaries,
            "packetCount" to packetCount,
            "errors" to errors
        )
    }

    /**
     * 直接向指定 host:port 发一个普通 UDP M-SEARCH，等待单播应答里的 LOCATION。
     * 一些投屏器（如极光快投）只对单播探测回复，对 239.255.255.250 组播不回。
     * 返回：locations 列表（成功时非空）、error 文本。
     */
    private fun probeLocationNative(rawUrl: String): Map<String, Any> {
        val out = LinkedHashMap<String, Any>()
        val locations = LinkedHashSet<String>()
        val errors = ArrayList<String>()
        try {
            val uri = java.net.URI(if (rawUrl.contains("://")) rawUrl else "http://$rawUrl")
            val host = uri.host ?: return mapOf("locations" to locations.toList(), "errors" to listOf("bad url"))
            val port = if (uri.port > 0) uri.port else 1900
            val target = InetAddress.getByName(host)
            val socket = DatagramSocket()
            try {
                socket.soTimeout = 1500
                val stList = listOf("ssdp:all", "upnp:rootdevice", "urn:schemas-upnp-org:device:MediaRenderer:1")
                for (st in stList) {
                    val msg = ("M-SEARCH * HTTP/1.1\r\n" +
                        "HOST: $host:$port\r\n" +
                        "MAN: \"ssdp:discover\"\r\n" +
                        "MX: 1\r\n" +
                        "ST: $st\r\n\r\n").toByteArray(Charsets.UTF_8)
                    socket.send(DatagramPacket(msg, msg.size, target, port))
                }
                val deadline = System.currentTimeMillis() + 2500
                val buf = ByteArray(4096)
                while (System.currentTimeMillis() < deadline) {
                    try {
                        val rx = DatagramPacket(buf, buf.size)
                        socket.receive(rx)
                        val text = String(rx.data, 0, rx.length, Charsets.UTF_8)
                        if (isDiscoveryReply(text)) {
                            extractLocationHeader(text)?.let { locations.add(it) }
                        }
                    } catch (_: SocketTimeoutException) {
                    }
                }
            } finally {
                try { socket.close() } catch (_: Throwable) {}
            }
        } catch (e: Throwable) {
            errors.add(e.message ?: e.javaClass.simpleName)
        }
        out["locations"] = locations.toList()
        out["errors"] = errors
        return out
    }

    private fun findLanInterfaces(): List<Pair<NetworkInterface, InetAddress>> {
        val result = ArrayList<Pair<NetworkInterface, InetAddress>>()
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return result
            while (ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (!iface.isUp || iface.isLoopback || iface.isVirtual) continue
                val name = iface.name.lowercase()
                if (name.startsWith("tun") ||
                    name.startsWith("ppp") ||
                    name.startsWith("rmnet") ||
                    name.startsWith("ccmni") ||
                    name.startsWith("dummy") ||
                    name.startsWith("lo")
                ) {
                    continue
                }
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress && addr.isSiteLocalAddress) {
                        result.add(iface to addr)
                    }
                }
            }
            // Prefer wlan interfaces first
            result.sortBy { (iface, _) ->
                if (iface.name.lowercase().startsWith("wlan")) 0 else 1
            }
        } catch (_: Throwable) {}
        return result
    }

    // Port 1900 also receives our own M-SEARCH and other clients' requests.
    // Neither those nor byebye notifications are evidence of an available device.
    private fun isDiscoveryReply(message: String): Boolean {
        val first = message.lineSequence().firstOrNull()?.trim().orEmpty()
        if (first.equals("HTTP/1.1 200", ignoreCase = true) ||
            first.startsWith("HTTP/1.1 200 ", ignoreCase = true)) return true
        if (!first.equals("NOTIFY * HTTP/1.1", ignoreCase = true)) return false
        return message.lineSequence().any { line ->
            line.substringBefore(':').trim().equals("NTS", ignoreCase = true) &&
                line.substringAfter(':').trim().lowercase() in setOf("ssdp:alive", "ssdp:update")
        }
    }

    private fun extractLocationHeader(message: String): String? {
        val lines = message.split("\r\n", "\n")
        for (line in lines) {
            val idx = line.indexOf(':')
            if (idx <= 0) continue
            val key = line.substring(0, idx).trim()
            if (key.equals("LOCATION", ignoreCase = true)) {
                val value = sanitizeLocation(line.substring(idx + 1))
                if (value.isNotEmpty()) return value
            }
        }
        return null
    }

    /**
     * 部分电视/投屏器会在 LOCATION 里夹带 BOM、零宽空格、NBSP 等不可见字符
     * （Kotlin 的 trim() 不认 NBSP），Dart 侧 Uri.parse 会直接报
     * "Scheme not starting with alphabetic character" 导致设备读不出来。
     * 这里先去掉这些字符，并在缺少 scheme 时补上 http://。
     */
    private fun sanitizeLocation(raw: String): String {
        val sb = StringBuilder()
        for (ch in raw) {
            val code = ch.code
            val junk = code <= 0x20 || code == 0x7F || code in 0x80..0xA0 ||
                code == 0xAD || code == 0x1680 || code in 0x2000..0x200F ||
                code in 0x2028..0x202F || code == 0x205F || code == 0x2060 ||
                code == 0x3000 || code == 0xFEFF || code == 0xFFFD
            if (!junk) sb.append(ch)
        }
        val s = sb.toString().trim()
        if (s.isEmpty()) return ""
        val lower = s.lowercase()
        val http = lower.indexOf("http://")
        val https = lower.indexOf("https://")
        val start = when {
            http >= 0 && https >= 0 -> minOf(http, https)
            http >= 0 -> http
            https >= 0 -> https
            else -> -1
        }
        val cut = if (start > 0) s.substring(start).trim() else s
        if (start < 0 && !cut.contains("://")) {
            return if (cut.startsWith("//")) "http:$cut" else "http://$cut"
        }
        return cut
    }

    override fun onDestroy() {
        releaseDiscoveryMulticastLock()
        ioExecutor.shutdownNow()
        super.onDestroy()
    }
}
