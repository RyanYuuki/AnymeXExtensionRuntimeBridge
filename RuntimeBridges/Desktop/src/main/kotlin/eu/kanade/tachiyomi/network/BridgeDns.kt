package eu.kanade.tachiyomi.network

import okhttp3.Dns
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.dnsoverhttps.DnsOverHttps
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.util.concurrent.TimeUnit

object BridgeDns : Dns {
    @Volatile
    private var delegate: Dns = Dns.SYSTEM

    @Volatile
    var currentMode: String = "system"
        private set

    @Volatile
    var currentUrl: String? = null
        private set

    @Volatile
    var currentIp: String? = null
        private set

    override fun lookup(hostname: String): List<InetAddress> {
        return try {
            val addresses = delegate.lookup(hostname)
            if (addresses.isEmpty()) {
                Dns.SYSTEM.lookup(hostname)
            } else {
                addresses
            }
        } catch (e: Exception) {
            if (delegate !== Dns.SYSTEM) {
                try {
                    Dns.SYSTEM.lookup(hostname)
                } catch (_: Exception) {
                    throw e
                }
            } else {
                throw e
            }
        }
    }

    fun setDns(mode: String?, url: String? = null, ip: String? = null) {
        val selectedMode = mode?.lowercase()?.trim() ?: "system"
        if (selectedMode == "system" || selectedMode.isEmpty()) {
            delegate = Dns.SYSTEM
            currentMode = "system"
            currentUrl = null
            currentIp = null
            return
        }

        val cleanIp = ip?.trim()
        val cleanUrl = url?.trim()

        val knownDohUrl = when (selectedMode) {
            "cloudflare" -> "https://cloudflare-dns.com/dns-query"
            "google" -> "https://dns.google/dns-query"
            "adguard" -> "https://dns.adguard-dns.com/dns-query"
            "quad9" -> "https://dns.quad9.net/dns-query"
            else -> null
        }

        val targetDohUrl = knownDohUrl ?: if (!cleanUrl.isNullOrEmpty() && (cleanUrl.startsWith("https://") || cleanUrl.startsWith("http://"))) {
            cleanUrl
        } else if (!cleanIp.isNullOrEmpty() && (cleanIp.startsWith("https://") || cleanIp.startsWith("http://"))) {
            cleanIp
        } else when (cleanIp) {
            "1.1.1.1", "1.0.0.1" -> "https://cloudflare-dns.com/dns-query"
            "8.8.8.8", "8.8.4.4" -> "https://dns.google/dns-query"
            "94.140.14.14", "94.140.15.15" -> "https://dns.adguard-dns.com/dns-query"
            "9.9.9.9", "149.112.112.112" -> "https://dns.quad9.net/dns-query"
            else -> null
        }

        if (targetDohUrl != null) {
            try {
                val bootstrapClient = OkHttpClient.Builder()
                    .connectTimeout(10, TimeUnit.SECONDS)
                    .readTimeout(10, TimeUnit.SECONDS)
                    .dns(Dns.SYSTEM)
                    .build()

                val bootstrapHosts = when (selectedMode) {
                    "cloudflare" -> listOf(
                        InetAddress.getByName("1.1.1.1"),
                        InetAddress.getByName("1.0.0.1")
                    )
                    "google" -> listOf(
                        InetAddress.getByName("8.8.8.8"),
                        InetAddress.getByName("8.8.4.4")
                    )
                    "adguard" -> listOf(
                        InetAddress.getByName("94.140.14.14"),
                        InetAddress.getByName("94.140.15.15")
                    )
                    "quad9" -> listOf(
                        InetAddress.getByName("9.9.9.9"),
                        InetAddress.getByName("149.112.112.112")
                    )
                    else -> {
                        if (!cleanIp.isNullOrEmpty()) {
                            listOfNotNull(try { InetAddress.getByName(cleanIp) } catch (_: Exception) { null })
                        } else {
                            emptyList()
                        }
                    }
                }

                val builder = DnsOverHttps.Builder()
                    .client(bootstrapClient)
                    .url(targetDohUrl.toHttpUrl())
                    .includeIPv6(true)

                if (bootstrapHosts.isNotEmpty()) {
                    builder.bootstrapDnsHosts(bootstrapHosts)
                }

                delegate = builder.build()
                currentMode = selectedMode
                currentUrl = targetDohUrl
                currentIp = cleanIp
                return
            } catch (_: Exception) {
            }
        }

        if (!cleanIp.isNullOrEmpty()) {
            delegate = Dns { hostname ->
                try {
                    val addrs = queryUdpDns(cleanIp, hostname)
                    if (addrs.isNotEmpty()) addrs else Dns.SYSTEM.lookup(hostname)
                } catch (_: Exception) {
                    Dns.SYSTEM.lookup(hostname)
                }
            }
            currentMode = "ip"
            currentUrl = null
            currentIp = cleanIp
            return
        }

        delegate = Dns.SYSTEM
        currentMode = "system"
        currentUrl = null
        currentIp = null
    }

    private fun queryUdpDns(serverIp: String, hostname: String, port: Int = 53, timeoutMs: Int = 3000): List<InetAddress> {
        val socket = DatagramSocket()
        socket.soTimeout = timeoutMs
        try {
            val serverAddr = InetAddress.getByName(serverIp)
            val query = ByteArrayOutputStream()
            val dos = DataOutputStream(query)
            val id = (Math.random() * 65535).toInt()
            dos.writeShort(id)
            dos.writeShort(0x0100)
            dos.writeShort(1)
            dos.writeShort(0)
            dos.writeShort(0)
            dos.writeShort(0)
            for (part in hostname.split(".")) {
                if (part.isEmpty()) continue
                val bytes = part.toByteArray(Charsets.UTF_8)
                dos.writeByte(bytes.size)
                dos.write(bytes)
            }
            dos.writeByte(0)
            dos.writeShort(1)
            dos.writeShort(1)
            val queryBytes = query.toByteArray()
            val packet = DatagramPacket(queryBytes, queryBytes.size, serverAddr, port)
            socket.send(packet)

            val buffer = ByteArray(512)
            val response = DatagramPacket(buffer, buffer.size)
            socket.receive(response)

            val dis = DataInputStream(ByteArrayInputStream(buffer, 0, response.length))
            val respId = dis.readUnsignedShort()
            if (respId != id) return emptyList()
            dis.readUnsignedShort()
            val qdCount = dis.readUnsignedShort()
            val anCount = dis.readUnsignedShort()
            dis.readUnsignedShort()
            dis.readUnsignedShort()

            for (i in 0 until qdCount) {
                skipName(dis)
                dis.readUnsignedShort()
                dis.readUnsignedShort()
            }

            val results = mutableListOf<InetAddress>()
            for (i in 0 until anCount) {
                skipName(dis)
                val type = dis.readUnsignedShort()
                dis.readUnsignedShort()
                dis.readInt()
                val rdLength = dis.readUnsignedShort()
                val rdata = ByteArray(rdLength)
                dis.readFully(rdata)
                if (type == 1 && rdLength == 4) {
                    results.add(InetAddress.getByAddress(hostname, rdata))
                }
            }
            return results
        } finally {
            socket.close()
        }
    }

    private fun skipName(dis: DataInputStream) {
        while (true) {
            val len = dis.readUnsignedByte()
            if (len == 0) break
            if ((len and 0xC0) == 0xC0) {
                dis.readByte()
                break
            }
            dis.skipBytes(len)
        }
    }
}
