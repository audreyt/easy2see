package com.mentra.bluetoothsdk.translation

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities

/** Default-route snapshot. Connectivity callbacks never perform network requests. */
class GeminiNetworkReachability(context: Context) : AutoCloseable {
  private val manager = context.applicationContext.getSystemService(ConnectivityManager::class.java)
  @Volatile private var currentNetwork = manager.activeNetwork
  @Volatile var isOnline: Boolean = currentNetwork?.let {
    manager.getNetworkCapabilities(it)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
  } == true
    private set
  @Volatile var onChanged: ((Boolean) -> Unit)? = null
  private var started = false
  private val callback = object : ConnectivityManager.NetworkCallback() {
    override fun onAvailable(network: Network) { currentNetwork = network; update(true) }
    override fun onLost(network: Network) {
      if (currentNetwork == network) { currentNetwork = null; update(false) }
    }
    override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
      if (currentNetwork == network) {
        update(capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET))
      }
    }
  }

  private fun update(online: Boolean) { isOnline = online; onChanged?.invoke(online) }
  @Synchronized fun start() {
    if (started) return
    currentNetwork = manager.activeNetwork
    isOnline = currentNetwork?.let {
      manager.getNetworkCapabilities(it)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    } == true
    manager.registerDefaultNetworkCallback(callback)
    started = true
  }
  @Synchronized override fun close() {
    if (started) { manager.unregisterNetworkCallback(callback); started = false }
    onChanged = null
  }
}
