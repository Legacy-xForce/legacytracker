package com.legacy.legacytracker

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import com.legacy.legacytracker.tracking.TrackingChannel
import com.legacy.legacytracker.updates.AppUpdater
import com.legacy.legacytracker.updates.UpdateChannel
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var trackingChannel: TrackingChannel? = null
    private var updateChannel: UpdateChannel? = null
    private var iconChannel: IconChannel? = null
    private var eventNavigationChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) AppUpdater.get(this).onLaunchIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        AppUpdater.get(this).onLaunchIntent(intent)
    }

    // Self-updates close the app, so they wait until it is off screen.
    override fun onStart() {
        super.onStart()
        AppUpdater.foreground = true
    }

    override fun onStop() {
        AppUpdater.foreground = false
        AppUpdater.get(this).onAppBackgrounded()
        super.onStop()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        trackingChannel = TrackingChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        updateChannel = UpdateChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        iconChannel = IconChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        eventNavigationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "legacytracker/event_navigation",
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "chooseMapApp") {
                    val uri = (call.arguments as? String)?.let(Uri::parse)
                    result.success(uri != null && uri.scheme == "geo" && chooseMapApp(uri))
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    private fun chooseMapApp(uri: Uri): Boolean {
        val viewMap = Intent(Intent.ACTION_VIEW, uri)
        if (viewMap.resolveActivity(packageManager) == null) return false
        return try {
            startActivity(Intent.createChooser(viewMap, null))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        trackingChannel?.dispose()
        trackingChannel = null
        updateChannel?.dispose()
        updateChannel = null
        iconChannel?.dispose()
        iconChannel = null
        eventNavigationChannel?.setMethodCallHandler(null)
        eventNavigationChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
