package local.continuity

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.net.Socket
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.Principal
import java.security.PrivateKey
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import javax.net.ssl.KeyManager
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509KeyManager
import javax.net.ssl.X509TrustManager
import javax.security.auth.x500.X500Principal

internal object TlsIdentity {
    private const val legacyAlias = "continuity-android-tls-v1"
    private const val alias = "continuity-android-tls-v2"

    @Synchronized
    fun load(resuming: Boolean): KeyStore.PrivateKeyEntry {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!store.containsAlias(alias)) {
            // A previously trusted identity must not silently change on reconnect.
            if (resuming && store.containsAlias(legacyAlias)) {
                return store.getEntry(legacyAlias, null) as KeyStore.PrivateKeyEntry
            }
            val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
            generator.initialize(
                KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    // Conscrypt hands the already-hashed TLS transcript to Android Keystore.
                    .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
                    .setCertificateSubject(X500Principal("CN=Continuity Android Device"))
                    .build()
            )
            generator.generateKeyPair()
        }
        return store.getEntry(alias, null) as KeyStore.PrivateKeyEntry
    }

    fun context(entry: KeyStore.PrivateKeyEntry, pin: String): SSLContext {
        val expected = Wire.pinBytes(pin)
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

            override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
                val certificate = chain.singleOrNull() ?: throw CertificateException("Expected one Mac certificate")
                val actual = MessageDigest.getInstance("SHA-256").digest(certificate.encoded)
                if (!MessageDigest.isEqual(expected, actual)) throw CertificateException("Mac identity mismatch")
            }

            override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {
                throw CertificateException("Android is the TLS client")
            }
        }
        val keys = object : X509KeyManager {
            override fun getClientAliases(keyType: String, issuers: Array<out Principal>?): Array<String>? =
                if (keyType == "EC") arrayOf(alias) else null

            override fun chooseClientAlias(types: Array<out String>, issuers: Array<out Principal>?, socket: Socket?) =
                alias.takeIf { "EC" in types }

            override fun getServerAliases(keyType: String, issuers: Array<out Principal>?): Array<String>? = null

            override fun chooseServerAlias(keyType: String, issuers: Array<out Principal>?, socket: Socket?): String? = null

            override fun getCertificateChain(requested: String): Array<X509Certificate>? =
                if (requested == alias) arrayOf(entry.certificate as X509Certificate) else null

            override fun getPrivateKey(requested: String): PrivateKey? =
                entry.privateKey.takeIf { requested == alias }
        }
        return SSLContext.getInstance("TLSv1.3").apply {
            init(arrayOf<KeyManager>(keys), arrayOf<TrustManager>(trust), null)
        }
    }
}
