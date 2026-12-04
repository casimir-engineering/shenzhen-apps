// What the route planner needs to know about this phone (ADR 0027 § 1; read in szfriends-helper's
// nearby/platform_status.rs through tauri/src/nearby.rs): its networks, a VPN and what that VPN does to the app and the
// LAN, power. Everything comes from ConnectivityManager and the power and battery services, without location and
// without traffic of ours; what the system does not say is left out, never guessed.

package app.shenzhen.friends.nearby

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.RouteInfo
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import app.tauri.plugin.JSObject
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress

object RouteStatus {
    /** The `route` object of `directWifiConnectivity`. */
    fun read(context: Context): JSObject {
        val out = JSObject()
        val manager = context.getSystemService(ConnectivityManager::class.java) ?: return out
        val active = manager.activeNetwork
        val activeCaps = active?.let { manager.getNetworkCapabilities(it) }
        @Suppress("DEPRECATION")
        val networks = manager.allNetworks.mapNotNull { n -> manager.getNetworkCapabilities(n)?.let { n to it } }
        val local = networks.firstOrNull { (_, c) ->
            c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        }
        out.put("wifi", networks.any { (_, c) -> c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) })
        out.put("ethernet", networks.any { (_, c) -> c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) })
        if (activeCaps != null) {
            out.put("validated", activeCaps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))
            out.put("metered", !activeCaps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
            out.put("cellular", networks.any { (_, c) ->
                c.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
                    c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            })
        }
        val localProperties = local?.let { manager.getLinkProperties(it.first) }
        val lanAddress = localProperties?.let { lan4(it, out) }
        localProperties?.linkAddresses?.map { it.address }?.firstOrNull { a ->
            a is Inet6Address && !a.isLinkLocalAddress && !a.isSiteLocalAddress && !a.isLoopbackAddress &&
                (a.address[0].toInt() and 0xfe) != 0xfc
        }?.let { out.put("lan6", it.hostAddress) }
        networks.firstOrNull { (_, c) -> c.hasTransport(NetworkCapabilities.TRANSPORT_VPN) }?.let { (network, _) ->
            out.put("vpn", vpn(manager, network, activeCaps, lanAddress))
        }
        power(context, out)
        return out
    }

    /** The phone's IPv4 network on its Wi-Fi or cable: address, prefix and gateway; the address back. */
    private fun lan4(properties: LinkProperties, out: JSObject): InetAddress? {
        val link = properties.linkAddresses.firstOrNull { it.address is Inet4Address } ?: return null
        val gateway = properties.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway
        val lan = JSObject().put("address", link.address.hostAddress).put("prefix", link.prefixLength)
        gateway?.let { lan.put("gateway", it.hostAddress) }
        out.put("lan4", lan)
        return link.address
    }

    /**
     * The VPN: full when it holds the default route, split otherwise; excluded when the app's default network is not
     * the VPN (the VPN leaves this app out); the LAN blocked when the VPN's most specific route to the LAN's address
     * sends it into the tunnel (Android 10 and later read route types: a "throw" route lets it out).
     */
    private fun vpn(
        manager: ConnectivityManager,
        network: Network,
        activeCaps: NetworkCapabilities?,
        lanAddress: InetAddress?,
    ): JSObject {
        val properties = manager.getLinkProperties(network)
        val routes = properties?.routes.orEmpty()
        val full = routes.any { it.isDefaultRoute && (Build.VERSION.SDK_INT < 29 || it.type == RouteInfo.RTN_UNICAST) }
        val excluded = activeCaps != null && !activeCaps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        val vpn = JSObject().put("kind", if (full) "full" else "split").put("excluded", excluded)
        properties?.interfaceName?.let { vpn.put("interfaces", it) }
        // Whether the VPN lets apps bypass it (VpnTransportInfo.isBypassable) is not in the public SDK: left out.
        if (lanAddress != null && !excluded) {
            val best = routes.filter { it.matches(lanAddress) }.maxByOrNull { it.destination.prefixLength }
            val into = best != null && (Build.VERSION.SDK_INT < 29 || best.type == RouteInfo.RTN_UNICAST)
            vpn.put("lanBlocked", into)
        }
        return vpn
    }

    /** Power: saver on, charging, battery level, and whether the app is in the background. */
    private fun power(context: Context, out: JSObject) {
        context.getSystemService(PowerManager::class.java)?.let { out.put("lowPower", it.isPowerSaveMode) }
        context.getSystemService(BatteryManager::class.java)?.let { battery ->
            out.put("charging", battery.isCharging)
            val level = battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            if (level in 0..100) out.put("battery", level)
        }
        val state = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(state)
        out.put("background", state.importance > ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND)
    }
}
