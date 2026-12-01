package local.continuity

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.io.IOException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit

internal class Discovery(context: Context) {
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val executor = context.mainExecutor

    @Throws(IOException::class, InterruptedException::class)
    fun resolve(pin: String): NsdServiceInfo {
        val results = ArrayBlockingQueue<Result<NsdServiceInfo>>(1)
        val serviceName = Wire.serviceName(pin)
        // NSD delivers both listeners on the main executor. Registration and cleanup occur on that
        // executor too so that a late discovery callback cannot leave a resolver running.
        var closed = false
        var registered = false
        var candidate: NsdServiceInfo? = null
        val updates = object : NsdManager.ServiceInfoCallback {
            override fun onServiceUpdated(info: NsdServiceInfo) {
                if (!closed && info.port in 1..65535 && info.hostAddresses.isNotEmpty()) {
                    results.offer(Result.success(info))
                }
            }

            override fun onServiceLost() {
                if (!closed) results.offer(Result.failure(IOException("Mac service disappeared")))
            }

            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                registered = false
                results.offer(Result.failure(IOException("Bonjour resolution failed ($errorCode)")))
            }

            override fun onServiceInfoCallbackUnregistered() = Unit
        }
        val discovery = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) = Unit
            override fun onDiscoveryStopped(type: String) = Unit
            override fun onStopDiscoveryFailed(type: String, errorCode: Int) = Unit

            override fun onStartDiscoveryFailed(type: String, errorCode: Int) {
                results.offer(Result.failure(IOException("Bonjour discovery failed ($errorCode)")))
            }

            override fun onServiceFound(info: NsdServiceInfo) {
                if (closed || candidate != null || info.serviceName != serviceName) return
                candidate = info
                try {
                    nsd.registerServiceInfoCallback(info, executor, updates)
                    registered = true
                } catch (error: RuntimeException) {
                    results.offer(Result.failure(error))
                }
            }

            override fun onServiceLost(info: NsdServiceInfo) {
                if (info.serviceName == candidate?.serviceName) {
                    results.offer(Result.failure(IOException("Mac service disappeared")))
                }
            }
        }

        executor.execute {
            try {
                nsd.discoverServices(Wire.serviceType, NsdManager.PROTOCOL_DNS_SD, null as android.net.Network?, executor, discovery)
            } catch (error: RuntimeException) {
                results.offer(Result.failure(error))
            }
        }
        try {
            return results.poll(8, TimeUnit.SECONDS)?.getOrThrow() ?: throw IOException("Mac service not found")
        } finally {
            executor.execute {
                closed = true
                if (registered) runCatching { nsd.unregisterServiceInfoCallback(updates) }
                runCatching { nsd.stopServiceDiscovery(discovery) }
            }
        }
    }
}
