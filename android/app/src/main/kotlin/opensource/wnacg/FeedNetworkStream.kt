package opensource.wnacg

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/** Foreground-only connectivity stream for conservative feed preload policy. */
internal class FeedNetworkStream(context: Context) : EventChannel.StreamHandler {
    private val appContext = context.applicationContext
    private val connectivityManager =
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private val mainHandler = Handler(Looper.getMainLooper())

    private var sink: EventChannel.EventSink? = null
    private var foreground = false
    private var registered = false
    private var lastValue: String? = null

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = refreshOnMain()
        override fun onLost(network: Network) = refreshOnMain()
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) =
            refreshOnMain()
        override fun onUnavailable() = refreshOnMain()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        lastValue = null
        if (foreground) startObserving()
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        stopObserving()
        lastValue = null
    }

    fun setForeground(value: Boolean) {
        foreground = value
        if (value) startObserving() else stopObserving()
    }

    private fun startObserving() {
        if (!foreground || sink == null || registered) return
        val manager = connectivityManager
        if (manager == null) {
            emit("other")
            return
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.registerDefaultNetworkCallback(callback, mainHandler)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                manager.registerDefaultNetworkCallback(callback)
            } else {
                val request = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                manager.registerNetworkCallback(request, callback)
            }
            registered = true
            emit(classifyCurrentNetwork())
        } catch (_: Exception) {
            // Unknown or unavailable connectivity must never enable eager preload.
            emit("other")
        }
    }

    private fun stopObserving() {
        if (!registered) return
        try {
            connectivityManager?.unregisterNetworkCallback(callback)
        } catch (_: Exception) {
            // The callback may already have been removed by the platform.
        } finally {
            registered = false
        }
    }

    private fun refreshOnMain() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            if (foreground && sink != null) emit(classifyCurrentNetwork())
        } else {
            mainHandler.post {
                if (foreground && sink != null) emit(classifyCurrentNetwork())
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun classifyCurrentNetwork(): String {
        val manager = connectivityManager ?: return "other"
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val network = manager.activeNetwork ?: return "offline"
                val capabilities = manager.getNetworkCapabilities(network) ?: return "other"
                if (!capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                    return "offline"
                }
                // A VPN can conceal its underlying bearer; don't guess that it is Wi-Fi.
                if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return "other"
                when {
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                        !manager.isActiveNetworkMetered -> "wifi"
                    else -> "other"
                }
            } else {
                val info = manager.activeNetworkInfo ?: return "offline"
                if (!info.isConnected) return "offline"
                when {
                    info.type == ConnectivityManager.TYPE_MOBILE -> "mobile"
                    info.type == ConnectivityManager.TYPE_WIFI && !manager.isActiveNetworkMetered -> "wifi"
                    else -> "other"
                }
            }
        } catch (_: SecurityException) {
            "other"
        } catch (_: RuntimeException) {
            "other"
        }
    }

    private fun emit(value: String) {
        if (lastValue == value) return
        lastValue = value
        sink?.success(value)
    }
}
