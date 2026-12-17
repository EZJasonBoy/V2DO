package dev.dualforum.forum_app

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.util.concurrent.ConcurrentHashMap

// Only remember an actual successful fallback, never suppress a forum request.
class RouteHints {
    private val successes = ConcurrentHashMap<Pair<Long, String>, Long>()
    fun preferSystem(network: Long, host: String): Boolean =
        (successes[network to host] ?: 0L) > SystemClock.elapsedRealtime()
    fun remember(network: Long, host: String) {
        successes[network to host] = SystemClock.elapsedRealtime() + 15000L
    }
    fun clear(network: Long, host: String) { successes.remove(network to host) }
    fun reset() = successes.clear()
}

// Sample the app's current default, including per-app VPNs. Ignore changes to
// unrelated networks and coalesce the capability callbacks of one transition.
class NetworkMonitor(
    private val manager: ConnectivityManager,
    private val changed: (String) -> Unit
) : ConnectivityManager.NetworkCallback() {
    private val handler = Handler(Looper.getMainLooper())
    private data class Link(val id: Long, val vpn: Boolean, val wifi: Boolean, val mobile: Boolean) {
        val kind get() = when {
            id == 0L -> "offline"
            vpn -> "vpn"
            wifi -> "wifi"
            mobile -> "mobile"
            else -> "online"
        }
    }
    private fun read(): Link {
        val n = manager.activeNetwork
        val cap = n?.let { manager.getNetworkCapabilities(it) }
        return Link(n?.networkHandle ?: 0L,
            cap?.hasTransport(NetworkCapabilities.TRANSPORT_VPN)==true,
            cap?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)==true,
            cap?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)==true)
    }
    private var previous = read()
    private var stopped=false
    private val publish=Runnable {
        if (!stopped) {
            val current=read()
            if (current!=previous) {
                previous=current
                changed(current.kind)
            }
        }
    }
    fun start() { runCatching { manager.registerDefaultNetworkCallback(this) } }
    fun stop() {
        stopped=true
        handler.removeCallbacks(publish)
        runCatching { manager.unregisterNetworkCallback(this) }
    }
    fun sample() {
        handler.removeCallbacks(publish)
        handler.postDelayed(publish, 650)
    }
    override fun onAvailable(network:Network) = sample()
    override fun onLost(network:Network) = sample()
    override fun onCapabilitiesChanged(network:Network, caps:NetworkCapabilities) = sample()
}
