package com.legacy.legacytracker

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Flutter bridge for the launcher icon aliases in AndroidManifest.xml.
 *
 * Switching a component only changes which alias owns the MAIN/LAUNCHER
 * filter, so DONT_KILL_APP keeps the app running; some launchers still take a
 * moment to show the new icon.
 */
class IconChannel(context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val appContext = context.applicationContext
    private val methods = MethodChannel(messenger, "legacytracker/app_icon")
    private val aliases = linkedMapOf(
        "default" to ".IconDefault",
        "light" to ".IconLight",
        "blue" to ".IconBlue",
        "pink" to ".IconPink",
    )

    init {
        methods.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "current" -> result.success(current())
            "select" -> {
                val icon = call.argument<String>("icon")
                if (icon == null || !aliases.containsKey(icon)) {
                    result.error("bad_args", "icon must be default, light, blue or pink", null)
                    return
                }
                aliases.forEach { (key, name) ->
                    appContext.packageManager.setComponentEnabledSetting(
                        ComponentName(appContext, appContext.packageName + name),
                        if (key == icon) {
                            PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                        } else {
                            PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                        },
                        PackageManager.DONT_KILL_APP,
                    )
                }
                result.success(current())
            }
            else -> result.notImplemented()
        }
    }

    /** Reads the enabled alias back from the package manager. */
    private fun current(): String = aliases.entries.firstOrNull { (key, name) ->
        appContext.packageManager.getComponentEnabledSetting(
            ComponentName(appContext, appContext.packageName + name),
        ) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
    }?.key ?: "default"

    fun dispose() {
        methods.setMethodCallHandler(null)
    }
}
