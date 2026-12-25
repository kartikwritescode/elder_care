package com.eldercare.app

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/**
 * Single thread-safe coordinator for native Android Supabase auth token refresh,
 * URL validation, query-param encoding, and HTTP error stream draining.
 *
 * Eliminates the rotating-refresh-token race across AlarmSyncHelper,
 * GeofenceBroadcastReceiver, HeartbeatWorker, and MyFirebaseMessagingService.
 */
object NativeAuthTokenManager {
    private const val TAG = "NativeAuthTokenMgr"
    private const val EXPIRY_BUFFER_MS = 60_000L
    private const val REFRESH_TIMEOUT_MS = 6_000
    private val refreshLock = Any()

    @JvmStatic
    fun isValidHttpsUrl(rawUrl: String?): Boolean {
        if (rawUrl.isNullOrBlank()) return false
        val trimmed = rawUrl.trim()
        return trimmed.startsWith("https://", ignoreCase = true) && trimmed.length > "https://".length
    }

    @JvmStatic
    fun encodeQueryValue(value: String): String =
        URLEncoder.encode(value, "UTF-8")

    /**
     * Pure helper for JVM unit testing: returns true when token is expired,
     * about to expire within [bufferMs], or has an unknown/unset expiry (`<= 0L`).
     */
    @JvmStatic
    internal fun needsRefresh(
        tokenExpiresAtMs: Long,
        nowMs: Long = System.currentTimeMillis(),
        bufferMs: Long = EXPIRY_BUFFER_MS
    ): Boolean {
        if (tokenExpiresAtMs <= 0L) return true
        return tokenExpiresAtMs <= nowMs + bufferMs
    }

    /**
     * Returns a valid [SupabaseAuthContext], refreshing synchronously under a
     * shared lock when expired, unknown-expiry (`0L`), or [forceRefresh] is true.
     *
     * Returns `null` if no auth context exists, the URL is not HTTPS, or token
     * refresh definitively fails (never silently returns a stale expired token).
     */
    @JvmStatic
    fun getValidAuth(
        context: Context,
        forceRefresh: Boolean = false
    ): SupabaseAuthContext? {
        val appContext = context.applicationContext
        val current = GeofencePrefs.getAuthContext(appContext) ?: return null
        if (!isValidHttpsUrl(current.supabaseUrl)) {
            Log.w(TAG, "Refusing non-HTTPS Supabase URL in native auth context")
            return null
        }

        val now = System.currentTimeMillis()
        if (!forceRefresh && !needsRefresh(current.tokenExpiresAtMs, now)) {
            return current
        }

        synchronized(refreshLock) {
            // Re-read inside lock so a concurrent caller reuses an already-rotated token.
            val latest = GeofencePrefs.getAuthContext(appContext) ?: return null
            if (!isValidHttpsUrl(latest.supabaseUrl)) return null

            val lockedNow = System.currentTimeMillis()
            if (!forceRefresh && !needsRefresh(latest.tokenExpiresAtMs, lockedNow)) {
                return latest
            }
            // If forceRefresh was requested but another thread already rotated the token
            // to something newer than what the caller held, reuse it without double-rotating.
            if (forceRefresh &&
                latest.accessToken != current.accessToken &&
                !needsRefresh(latest.tokenExpiresAtMs, lockedNow)
            ) {
                return latest
            }

            val refreshToken = latest.refreshToken?.takeIf { it.isNotBlank() } ?: run {
                // No refresh token available: fail closed if expired/unknown.
                return if (!needsRefresh(latest.tokenExpiresAtMs, lockedNow)) latest else null
            }

            var conn: HttpURLConnection? = null
            return try {
                val url = URL("${latest.supabaseUrl}/auth/v1/token?grant_type=refresh_token")
                val body = JSONObject().put("refresh_token", refreshToken).toString()
                conn = (url.openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = REFRESH_TIMEOUT_MS
                    readTimeout = REFRESH_TIMEOUT_MS
                    setRequestProperty("Content-Type", "application/json")
                    setRequestProperty("apikey", latest.supabaseAnonKey)
                    doOutput = true
                    OutputStreamWriter(outputStream, Charsets.UTF_8).use { it.write(body) }
                }

                val code = conn.responseCode
                if (code in 200..299) {
                    val responseText = BufferedReader(InputStreamReader(conn.inputStream, Charsets.UTF_8))
                        .use { it.readText() }
                    val json = JSONObject(responseText)
                    val newAccess = json.optString("access_token")
                    val newRefresh = json.optString("refresh_token").ifBlank { refreshToken }
                    val expiresIn = json.optLong("expires_in", 3600L)
                    if (newAccess.isNotBlank()) {
                        val newExpiresAt = System.currentTimeMillis() + expiresIn * 1000L
                        GeofencePrefs.updateTokensCommit(appContext, newAccess, newRefresh, newExpiresAt)
                        latest.copy(
                            accessToken = newAccess,
                            refreshToken = newRefresh,
                            tokenExpiresAtMs = newExpiresAt
                        )
                    } else {
                        Log.w(TAG, "Token refresh returned empty access_token")
                        null
                    }
                } else {
                    drainErrorStream(conn)
                    Log.w(TAG, "Token refresh rejected with HTTP $code")
                    null
                }
            } catch (e: Exception) {
                Log.w(TAG, "Token refresh failed (${e.javaClass.simpleName})")
                null
            } finally {
                conn?.disconnect()
            }
        }
    }

    /**
     * Executes [request] with a valid auth token and retries ONCE after forcing
     * a locked token refresh if the server returns HTTP 401.
     */
    @JvmStatic
    fun <T> executeWith401Retry(
        context: Context,
        initialAuth: SupabaseAuthContext? = null,
        statusOf: (T) -> Int,
        request: (SupabaseAuthContext) -> T
    ): Pair<SupabaseAuthContext?, T?> {
        val auth = initialAuth ?: getValidAuth(context, forceRefresh = false) ?: return null to null
        val first = request(auth)
        if (statusOf(first) != HttpURLConnection.HTTP_UNAUTHORIZED) {
            return auth to first
        }
        val refreshed = getValidAuth(context, forceRefresh = true) ?: return auth to first
        val second = request(refreshed)
        return refreshed to second
    }

    @JvmStatic
    fun drainErrorStream(conn: HttpURLConnection?) {
        if (conn == null) return
        try {
            conn.errorStream?.use { stream ->
                val buf = ByteArray(1024)
                while (stream.read(buf) != -1) {
                    // Drain cleanly to allow connection reuse and avoid leaks.
                }
            }
        } catch (_: Exception) {}
    }
}
