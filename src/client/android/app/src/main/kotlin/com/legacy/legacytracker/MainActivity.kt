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
    private var rideLinkChannel: MethodChannel? = null
    private var pendingRideLink: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            AppUpdater.get(this).onLaunchIntent(intent)
            receiveRideLink(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        AppUpdater.get(this).onLaunchIntent(intent)
        receiveRideLink(intent)
    }

    private fun receiveRideLink(intent: Intent?) {
        val uri = intent?.data ?: return
        if (uri.scheme != "com.legacy.legacytracker.open" || uri.host != "app" || uri.path != "/ride") return
        pendingRideLink = uri.toString()
        rideLinkChannel?.invokeMethod("available", null)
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
        rideLinkChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "legacytracker/ride_links",
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "takePending") {
                    result.success(pendingRideLink)
                    pendingRideLink = null
                } else {
                    result.notImplemented()
                }
            }
        }
        eventNavigationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "legacytracker/event_navigation",
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "chooseMapApp") {
                    val links = (call.arguments as? List<*>)?.filterIsInstance<String>().orEmpty()
                    result.success(chooseMapApp(links))
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    private fun chooseMapApp(links: List<String>): Boolean {
        val targets = links.mapNotNull { link ->
            val uri = Uri.parse(link)
            val app = when {
                uri.scheme == "google.navigation" -> "com.google.android.apps.maps"
                uri.scheme == "https" && uri.host == "waze.com" && uri.path == "/ul" -> "com.waze"
                uri.scheme == "om" -> "app.organicmaps"
                else -> return@mapNotNull null
            }
            Intent(Intent.ACTION_VIEW, uri).setPackage(app)
                .takeIf { it.resolveActivity(packageManager) != null }
        }
        val first = targets.firstOrNull() ?: return false
        val chooser = Intent.createChooser(first, null).apply {
            putExtra(Intent.EXTRA_ALTERNATE_INTENTS, targets.drop(1).toTypedArray())
        }
        return try {
            startActivity(chooser)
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
        rideLinkChannel?.setMethodCallHandler(null)
        rideLinkChannel = null
        eventNavigationChannel?.setMethodCallHandler(null)
        eventNavigationChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
