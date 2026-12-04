package computing.michell.monitor.net

/* Private LAN routing for monitor HTTP calls (c) 2026 Michell Computing. */

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.LinkProperties
import okhttp3.Dns
import okhttp3.Interceptor
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import javax.net.SocketFactory

data class RouteFacts(
  val wifi: Boolean,
  val vpn: Boolean
)

/** The Wi-Fi network to bind, or -1 when only VPN or non-Wi-Fi routes exist. */
fun selectWifiIndex(networks: List<RouteFacts>): Int {
  return networks.indexOfFirst { it.wifi && !it.vpn }
}

/** Binds one newly created socket. A no-op bind leaves the process default route. */
fun interface WifiSample {
  fun bind(socket: Socket)
}

/**
 * Reads ConnectivityManager on every bind. There is no remembered Network:
 * a callback is not the source of the route.
 */
class WifiRoute(private val connectivity: ConnectivityManager) : WifiSample {
  override fun bind(socket: Socket) {
    val network = sample() ?: return
    network.bindSocket(socket)
  }

  fun observeChanges(onChange: () -> Unit): AutoCloseable {
    val callback = object : ConnectivityManager.NetworkCallback() {
      override fun onAvailable(network: Network) = onChange()
      override fun onLost(network: Network) = onChange()
      override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) = onChange()
    }
    val request = NetworkRequest.Builder()
      .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
      .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
      .build()
    connectivity.registerNetworkCallback(request, callback)
    return AutoCloseable { connectivity.unregisterNetworkCallback(callback) }
  }

  /** The Wi-Fi network visible now, or null. allNetworks is the snapshot; a callback would cache it. */
  @Suppress("DEPRECATION")
  fun sample(): Network? {
    val networks = try {
      connectivity.allNetworks
    } catch (error: Exception) {
      return null
    }
    val facts = ArrayList<RouteFacts>(networks.size)
    for (network in networks) {
      val caps = try {
        connectivity.getNetworkCapabilities(network)
      } catch (error: Exception) {
        null
      }
      facts.add(
        RouteFacts(
          wifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true,
          vpn = caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        )
      )
    }
    val index = selectWifiIndex(facts)
    if (index < 0) return null
    return networks[index]
  }
}

/**
 * The one socket factory shared by the pulse, read and command clients.
 * createSocket asks the sample again. It does not keep the previous Network.
 */
class WifiSocketFactory(private val sample: WifiSample) : SocketFactory() {
  private class CallRoute(val network: Network?)
  private val callRoute = ThreadLocal<CallRoute>()

  internal val dns = object : Dns {
    override fun lookup(hostname: String): List<InetAddress> =
      callRoute.get()?.network?.getAllByName(hostname)?.toList() ?: Dns.SYSTEM.lookup(hostname)
  }

  internal val routing = Interceptor { chain ->
    val route = sample as? WifiRoute
    if (route == null) chain.proceed(chain.request())
    else {
      callRoute.set(CallRoute(route.sample()))
      try {
        // A pooled socket from the old route would bypass this call's network selection.
        chain.proceed(chain.request().newBuilder().header("Connection", "close").build())
      } finally {
        callRoute.remove()
      }
    }
  }

  override fun createSocket(): Socket = open()

  override fun createSocket(host: String, port: Int): Socket {
    val socket = open()
    socket.connect(InetSocketAddress(host, port))
    return socket
  }

  override fun createSocket(host: String, port: Int, local: InetAddress, localPort: Int): Socket {
    val socket = open()
    socket.bind(InetSocketAddress(local, localPort))
    socket.connect(InetSocketAddress(host, port))
    return socket
  }

  override fun createSocket(host: InetAddress, port: Int): Socket {
    val socket = open()
    socket.connect(InetSocketAddress(host, port))
    return socket
  }

  override fun createSocket(host: InetAddress, port: Int, local: InetAddress, localPort: Int): Socket {
    val socket = open()
    socket.bind(InetSocketAddress(local, localPort))
    socket.connect(InetSocketAddress(host, port))
    return socket
  }

  private fun open(): Socket {
    val socket = Socket(Proxy.NO_PROXY)
    val route = callRoute.get()
    try {
      if (route == null) sample.bind(socket) else route.network?.bindSocket(socket)
      return socket
    } catch (error: Exception) {
      runCatching { socket.close() }
      throw error
    }
  }
}
