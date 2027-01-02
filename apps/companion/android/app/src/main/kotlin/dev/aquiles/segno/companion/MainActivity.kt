package dev.aquiles.segno.companion

import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    /**
     * Keeps the Wi-Fi from sleeping between messages, which made some of them take over 100 ms
     * (SEG-348). Android applies it only while the app is in front and the screen is on. Null before
     * Android 10, which has no such lock.
     */
    private val wifiLock: WifiManager.WifiLock? by lazy {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return@lazy null
        applicationContext
            .getSystemService(WifiManager::class.java)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "segno:companion")
            .apply { setReferenceCounted(false) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lockPhonesToPortrait(resources.configuration)
    }

    override fun onStart() {
        super.onStart()
        wifiLock?.acquire()
    }

    override fun onStop() {
        wifiLock?.release()
        super.onStop()
    }

    // A foldable becomes a tablet when it opens.
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        lockPhonesToPortrait(newConfig)
    }

    /** No screen is drawn for a phone on its side. The manifest cannot tell a phone from a tablet. */
    private fun lockPhonesToPortrait(configuration: Configuration) {
        requestedOrientation =
            if (configuration.smallestScreenWidthDp < 600) {
                ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            } else {
                ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }
    }
}
