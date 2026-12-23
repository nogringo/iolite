package com.nogringo.iolite

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities.TRANSPORT_VPN
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.webrtc.NetworkChangeDetector
import org.webrtc.NetworkChangeDetector.ConnectionType
import org.webrtc.NetworkChangeDetector.NetworkInformation
import org.webrtc.NetworkMonitor
import org.webrtc.NetworkMonitorAutoDetect

/**
 * Under a VPN, WebRTC only gets to know the VPN. It would otherwise use the
 * other networks too, where a VPN lets it, and tell their addresses.
 *
 * The Android side of lib/src/calls/call_network.dart.
 */
object CallNetworks {
    fun attach(messenger: BinaryMessenger, context: Context) {
        NetworkMonitor.getInstance().setNetworkChangeDetectorFactory { observer, _ ->
            Detector(observer, context)
        }
        MethodChannel(messenger, "iolite/network").setMethodCallHandler { call, result ->
            if (call.method == "vpnAddresses") result.success(vpnAddresses(context)) else result.notImplemented()
        }
    }

    private fun connectivity(context: Context) = context.getSystemService(ConnectivityManager::class.java)

    /** Null when iolite does not go through a VPN, which may leave some apps out. */
    private fun vpnAddresses(context: Context): List<String>? {
        val connectivity = connectivity(context)
        val network = connectivity.activeNetwork ?: return null
        if (connectivity.getNetworkCapabilities(network)?.hasTransport(TRANSPORT_VPN) != true) return null
        val addresses = connectivity.getLinkProperties(network)?.linkAddresses.orEmpty()
        return addresses.mapNotNull { it.address.hostAddress }
    }

    private class Detector(
        private val observer: NetworkChangeDetector.Observer,
        private val context: Context,
    ) : NetworkChangeDetector.Observer(), NetworkChangeDetector {
        private val all = NetworkMonitorAutoDetect(this, context)

        private fun mayUse(network: NetworkInformation) =
            network.type == ConnectionType.CONNECTION_VPN || vpnAddresses(context) == null

        override fun getActiveNetworkList(): List<NetworkInformation>? = all.activeNetworkList?.filter(::mayUse)

        override fun getCurrentConnectionType(): ConnectionType = all.currentConnectionType

        override fun supportNetworkCallback() = all.supportNetworkCallback()

        override fun destroy() = all.destroy()

        override fun onNetworkConnect(network: NetworkInformation) {
            if (mayUse(network)) observer.onNetworkConnect(network)
        }

        override fun onNetworkDisconnect(handle: Long) = observer.onNetworkDisconnect(handle)

        override fun onConnectionTypeChanged(type: ConnectionType) = observer.onConnectionTypeChanged(type)

        override fun onNetworkPreference(types: List<ConnectionType>, preference: Int) =
            observer.onNetworkPreference(types, preference)

        override fun getFieldTrialsString(): String = observer.fieldTrialsString
    }
}
