package com.example.remote_control

import android.app.Activity
import android.os.Bundle
import android.os.SystemClock
import android.widget.Toast

/** Hosts the system biometric dialog while the previous app remains visible. */
class EdgeAdministratorActivity : Activity() {
    private var device: String? = null
    private val authentication = DesktopUnlockBridge(this)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val target = intent.getStringExtra("device")
        if (savedInstanceState != null || target.isNullOrEmpty() ||
            SystemClock.elapsedRealtime() >= intent.getLongExtra("expiresAt", 0)
        ) {
            finish()
            return
        }
        title = "Verify administrator prompt"
        device = target
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        val target = device ?: return
        if (!hasFocus || isFinishing) return
        device = null
        val provider = EdgeControlsProvider.instance
        if (provider == null) {
            complete("Administrator approval is unavailable.")
            return
        }
        provider.verifyAdministrator(this, target) { result ->
            complete(result.getString("error"))
        }
    }

    internal fun canAuthenticate() = hasWindowFocus() && authentication.strongBiometricsAvailable()

    private fun complete(error: String?) {
        if (isFinishing || isDestroyed) return
        if (error != null) Toast.makeText(this, error, Toast.LENGTH_LONG).show()
        finish()
    }

    override fun onStop() {
        super.onStop()
        if (!isFinishing) finish()
    }

    override fun onDestroy() {
        EdgeControlsProvider.instance?.cancelAdministrator(this)
        super.onDestroy()
    }
}
