package org.example.careerfinder

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.URL
import javax.net.ssl.HttpsURLConnection

/**
 * Public availability for the Career Finder LinkedIn sign-in page.
 *
 * The hosted `GET /api/auth/status` body is `{ok, account, providers.linkedin}`.
 * The current service always sends `signInSupported: true` and sets `configured`
 * only when that provider is actually set up. The sign-in link is shown only
 * when both booleans are true. A missing or malformed status stays unknown.
 * This phone never sends an address, cookie, or bearer token on the check, and
 * it never copies `account.email` into the draft. An empty email is valid.
 */
enum class LinkedInAvailability { Unchecked, Checking, Available, Disabled, Unknown }

internal object LinkedInSignIn {
    const val MAX_STATUS_BYTES = 16 * 1024

    /** Browser sign-in never uses a custom paired server. */
    fun authorizedOrigin(): String = BoundaryPolicy.serviceOrigin(ServicePages.DEFAULT_ORIGIN)

    /** Exact browser entry. A different host, path, query, or email parameter cannot pass. */
    fun signInUrl(origin: String = authorizedOrigin()): String? {
        val canonical = runCatching { BoundaryPolicy.serviceOrigin(origin) }.getOrNull() ?: return null
        if (canonical != authorizedOrigin()) return null
        return canonical + "/auth/linkedin/start?return_to=%2Fphone"
    }

    fun parse(text: String): LinkedInAvailability {
        val value = try { JSONObject(text) } catch (_: Exception) { return LinkedInAvailability.Unknown }
        if (value.opt("ok") != true) return LinkedInAvailability.Unknown
        // Provider availability does not depend on an account or an email claim.
        val linkedin = value.optJSONObject("providers")?.optJSONObject("linkedin") ?: return LinkedInAvailability.Unknown
        if (linkedin.opt("configured") !is Boolean || linkedin.opt("signInSupported") !is Boolean) return LinkedInAvailability.Unknown
        return if (linkedin.getBoolean("configured") && linkedin.getBoolean("signInSupported")) LinkedInAvailability.Available
        else LinkedInAvailability.Disabled
    }

    suspend fun fetch(origin: String = authorizedOrigin()): LinkedInAvailability = coroutineScope {
        val canonical = runCatching { BoundaryPolicy.serviceOrigin(origin) }.getOrNull()
        if (canonical == null || canonical != authorizedOrigin()) return@coroutineScope LinkedInAvailability.Unknown
        if (ServicePages.isPlaceholder(canonical)) return@coroutineScope LinkedInAvailability.Disabled
        val connection = try { URL(canonical + "/api/auth/status").openConnection() as HttpsURLConnection }
        catch (_: Exception) { return@coroutineScope LinkedInAvailability.Unknown }
        val watch = launch(start = CoroutineStart.UNDISPATCHED) {
            try { awaitCancellation() } finally { connection.disconnect() }
        }
        try {
            withContext(Dispatchers.IO) {
                ensureActive()
                connection.instanceFollowRedirects = false
                connection.connectTimeout = 10_000
                connection.readTimeout = 10_000
                connection.requestMethod = "GET"
                connection.useCaches = false
                connection.setRequestProperty("Accept", "application/json")
                connection.setRequestProperty("Cache-Control", "no-store")
                ensureActive()
                if (connection.responseCode != 200) return@withContext LinkedInAvailability.Unknown
                val type = connection.contentType?.substringBefore(';')?.trim()?.lowercase()
                if (type != "application/json") return@withContext LinkedInAvailability.Unknown
                val bytes = connection.inputStream.use { BoundaryPolicy.readBounded(it, MAX_STATUS_BYTES) }
                ensureActive()
                parse(bytes.toString(Charsets.UTF_8))
            }
        } catch (cancel: CancellationException) { throw cancel }
        catch (_: Exception) {
            if (!isActive) throw CancellationException("LinkedIn availability check cancelled")
            LinkedInAvailability.Unknown
        } finally { watch.cancel() }
    }
}
