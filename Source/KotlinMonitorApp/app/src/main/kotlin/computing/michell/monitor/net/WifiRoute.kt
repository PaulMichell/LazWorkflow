package computing.michell.monitor.net

/* Private LAN routing for monitor HTTP calls (c) 2026 Michell Computing. */

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.LinkProperties
import android.net.wifi.WifiInfo
import android.os.Build
import okhttp3.Connection
import okhttp3.ConnectionPool
import okhttp3.Dns
import okhttp3.Interceptor
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.util.WeakHashMap
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.SocketFactory

/** The route key when no Wi-Fi Network is bound and the process default route is used. */
private const val NoRouteHandle = -1L

data class RouteFacts(
  val wifi: Boolean,
  val vpn: Boolean
)

/** The Wi-Fi network to bind, or -1 when only VPN or non-Wi-Fi routes exist. */
fun selectWifiIndex(networks: List<RouteFacts>): Int {
  return networks.indexOfFirst { it.wifi && !it.vpn }
}

/**
 * Association identity for one Network. Signal strength is not included:
 * an RSSI tick must not cancel a long poll, and a BSSID or band change must.
 */
data class RouteIdentity(
  val handle: Long,
  val bssid: String,
  val frequencyMhz: Int,
  val addresses: String
)

/**
 * A link-property tick updates addresses only. The first sighting does not cancel
 * a long poll, and a DNS-only tick is not a route change.
 */
fun linkPropertyUpdate(previous: RouteIdentity?, handle: Long, addresses: String): Pair<RouteIdentity, Boolean> {
  if (previous == null) return RouteIdentity(handle, "", 0, addresses) to false
  val next = previous.copy(handle = handle, addresses = addresses)
  return next to routeIdentityChanged(previous, next)
}

/** A redacted or missing station address is not an association id. */
fun usableBssid(raw: String?): String {
  val value = raw?.trim()?.lowercase().orEmpty()
  if (value.isEmpty() || value == "02:00:00:00:00:00" || value == "00:00:00:00:00:00") return ""
  return value
}

/**
 * True when [next] is a different association or address than [previous].
 * An unknown BSSID or frequency is not treated as a change by itself.
 */
fun routeIdentityChanged(previous: RouteIdentity, next: RouteIdentity): Boolean {
  if (previous.handle != next.handle) return true
  if (next.bssid.isNotEmpty() && previous.bssid != next.bssid) return true
  if (next.frequencyMhz != 0 && previous.frequencyMhz != 0 && previous.frequencyMhz != next.frequencyMhz) return true
  if (previous.addresses.isNotEmpty() && next.addresses.isNotEmpty() && previous.addresses != next.addresses) return true
  return false
}

/** BSSID and frequency come from transport info. Below API 29 both stay unknown. */
fun routeIdentity(network: Network, caps: NetworkCapabilities?, addresses: String): RouteIdentity {
  val info = if (Build.VERSION.SDK_INT >= 29) caps?.transportInfo as? WifiInfo else null
  return RouteIdentity(network.networkHandle, usableBssid(info?.bssid), info?.frequency ?: 0, addresses)
}

private fun formatAddresses(linkProperties: LinkProperties?): String {
  return linkProperties?.linkAddresses
    ?.mapNotNull { it.address?.hostAddress }
    ?.sorted()
    ?.joinToString(",")
    .orEmpty()
}

/** Binds one newly created socket. A no-op bind leaves the process default route. */
fun interface WifiSample {
  fun bind(socket: Socket)
}

/**
 * Reads ConnectivityManager on every bind. There is no remembered Network:
 * a callback is not the source of the route. The association map only decides
 * whether a capabilities update is a roam rather than a signal-strength tick.
 */
class WifiRoute(private val connectivity: ConnectivityManager) : WifiSample {
  private val seenAssociations = HashMap<Long, RouteIdentity>()

  override fun bind(socket: Socket) {
    val network = sample() ?: return
    network.bindSocket(socket)
  }

  fun observeChanges(onChange: () -> Unit): AutoCloseable {
    val callback = object : ConnectivityManager.NetworkCallback() {
      override fun onAvailable(network: Network) = onChange()
      override fun onLost(network: Network) {
        synchronized(seenAssociations) { seenAssociations.remove(network.networkHandle) }
        onChange()
      }
      override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
        val addresses = formatAddresses(linkProperties)
        val wake = synchronized(seenAssociations) {
          val previous = seenAssociations[network.networkHandle]
          val (next, changed) = linkPropertyUpdate(previous, network.networkHandle, addresses)
          seenAssociations[network.networkHandle] = next
          changed
        }
        if (wake) onChange()
      }
      override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
        val next = routeIdentity(network, networkCapabilities, linkAddresses(network))
        val wake = synchronized(seenAssociations) {
          val previous = seenAssociations.put(network.networkHandle, next)
          previous != null && routeIdentityChanged(previous, next)
        }
        if (wake) onChange()
      }
    }
    val request = NetworkRequest.Builder()
      .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
      .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
      .build()
    connectivity.registerNetworkCallback(request, callback)
    return AutoCloseable { connectivity.unregisterNetworkCallback(callback) }
  }

  private fun remember(network: Network, linkProperties: LinkProperties?) {
    val caps = try {
      connectivity.getNetworkCapabilities(network)
    } catch (error: Exception) {
      null
    }
    synchronized(seenAssociations) {
      seenAssociations[network.networkHandle] = routeIdentity(network, caps, formatAddresses(linkProperties))
    }
  }

  private fun linkAddresses(network: Network): String {
    val properties = try {
      connectivity.getLinkProperties(network)
    } catch (error: Exception) {
      null
    }
    return formatAddresses(properties)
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
 *
 * Lanes keep their sockets between calls. A pooled socket stays bound to the
 * route it was opened on, so a route change starts a new route epoch: a sampled
 * Network that differs from the last one, or [routeChanged] from a Wi-Fi
 * callback. The next call in that epoch closes every idle pooled socket before
 * OkHttp picks one, on that call's own thread, because closing TLS writes. A
 * socket that was busy across the change is still in use then; it carries one
 * more exchange with Connection: close and is not pooled again.
 */
class WifiSocketFactory(private val sample: WifiSample) : SocketFactory() {
  private class CallRoute(val network: Network?)
  private val callRoute = ThreadLocal<CallRoute>()
  private val callEpoch = ThreadLocal<Long>()
  private val pools = CopyOnWriteArrayList<ConnectionPool>()
  private val routeLock = Any()
  private var lastRoute: Long? = null
  private var routeEpoch = 0L
  private var droppedEpoch = 0L
  private val origins = WeakHashMap<Connection, Long>()

  internal val dns = object : Dns {
    override fun lookup(hostname: String): List<InetAddress> =
      callRoute.get()?.network?.getAllByName(hostname)?.toList() ?: Dns.SYSTEM.lookup(hostname)
  }

  /** A lane's connection pool. A route change closes its idle sockets. */
  internal fun track(pool: ConnectionPool) {
    pools.add(pool)
  }

  /** A Wi-Fi change. No socket is closed here: the caller may be the main thread. */
  fun routeChanged() {
    synchronized(routeLock) { routeEpoch += 1 }
  }

  /** The route epoch for this call. Idle sockets from an earlier epoch are closed first. */
  private fun enterEpoch(route: Long): Long {
    val epoch: Long
    val drop: Boolean
    synchronized(routeLock) {
      if (lastRoute != null && lastRoute != route) routeEpoch += 1
      lastRoute = route
      epoch = routeEpoch
      drop = droppedEpoch != epoch
      droppedEpoch = epoch
    }
    if (drop) for (pool in pools) pool.evictAll()
    return epoch
  }

  internal val routing = Interceptor { chain ->
    val route = sample as? WifiRoute
    val network = route?.sample()
    callEpoch.set(enterEpoch(network?.networkHandle ?: NoRouteHandle))
    if (route != null) callRoute.set(CallRoute(network))
    try {
      chain.proceed(chain.request())
    } finally {
      callRoute.remove()
      callEpoch.remove()
    }
  }

  /** Network interceptor. The first exchange on a socket records its epoch. */
  internal val retiring = Interceptor { chain ->
    val epoch = callEpoch.get()
    val connection = chain.connection()
    if (epoch == null || connection == null) chain.proceed(chain.request())
    else {
      val origin = synchronized(origins) { origins.getOrPut(connection) { epoch } }
      if (origin == epoch) chain.proceed(chain.request())
      else chain.proceed(chain.request().newBuilder().header("Connection", "close").build())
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
