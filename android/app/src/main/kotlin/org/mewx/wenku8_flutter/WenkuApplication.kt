package org.mewx.wenku8_flutter

import android.app.Application
import com.ryanheise.audioservice.AudioServicePlugin

/** Attach app bridges even when Android creates the shared engine for a media service first. */
class WenkuApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // AudioServicePlugin.getFlutterEngine() may return null before any Activity/Service creates
        // the shared engine the first time. Skip attachment then; ReaderActivity.configureFlutterEngine
        // will attach them when the actual Flutter engine is ready.
        AudioServicePlugin.getFlutterEngine(this)?.let { attachWenkuEnginePlugins(it) }
    }
}
