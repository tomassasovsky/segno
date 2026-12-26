package dev.aquiles.segno.companion

import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lockPhonesToPortrait(resources.configuration)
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
