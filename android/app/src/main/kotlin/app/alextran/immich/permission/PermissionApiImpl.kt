package app.alextran.immich.permission

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.os.PowerManager
import android.provider.Settings
import androidx.core.net.toUri
import app.alextran.immich.core.ImmichPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry

class PermissionApiImpl(context: Context) :
  ImmichPlugin(), PermissionApi, ActivityAware, PluginRegistry.ActivityResultListener {
  private val ctx = context.applicationContext
  private val manageMediaPermissionDelegate = ManageMediaPermissionDelegate(context)
  private var activityBinding: ActivityPluginBinding? = null
  private var pendingBatteryResult: ((Result<Boolean>) -> Unit)? = null

  override fun hasManageMediaPermission(): Boolean =
    manageMediaPermissionDelegate.hasManageMediaPermission()

  override fun requestManageMediaPermission(callback: (Result<Boolean>) -> Unit) {
    manageMediaPermissionDelegate.requestManageMediaPermission { completeWhenActive(callback, it) }
  }

  override fun manageMediaPermission(callback: (Result<Boolean>) -> Unit) {
    manageMediaPermissionDelegate.manageMediaPermission { completeWhenActive(callback, it) }
  }

  override fun isIgnoringBatteryOptimizations(): Boolean {
    val powerManager = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
    return powerManager.isIgnoringBatteryOptimizations(ctx.packageName)
  }

  override fun requestIgnoreBatteryOptimizations(callback: (Result<Boolean>) -> Unit) {
    if (isIgnoringBatteryOptimizations()) {
      completeWhenActive(callback, Result.success(true))
      return
    }

    val activity = activityBinding?.activity
    if (activity == null) {
      completeWhenActive(
        callback,
        Result.failure(FlutterError("NO_ACTIVITY", "Activity not available", null))
      )
      return
    }

    pendingBatteryResult = callback

    // The official one-tap dialog. Requires REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
    // in the manifest. try/catch rather than resolveActivity(): under Android 11+
    // package visibility, resolveActivity() would need a <queries> entry to see
    // the Settings activity at all.
    val dialog = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
      data = "package:${ctx.packageName}".toUri()
    }
    try {
      activity.startActivityForResult(dialog, BATTERY_REQUEST_CODE)
      return
    } catch (_: Exception) {
      // Dialog intent could not be launched — fall back to the app-list screen.
    }

    try {
      activity.startActivityForResult(
        Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
        BATTERY_REQUEST_CODE,
      )
    } catch (e: Exception) {
      pendingBatteryResult = null
      completeWhenActive(
        callback,
        Result.failure(
          FlutterError(
            "ACTIVITY_LAUNCH_FAILED",
            "Failed to launch battery-optimization settings",
            e.toString()
          )
        )
      )
    }
  }

  override fun getBackgroundDataStatus(): BackgroundDataStatus {
    val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    return when (cm.restrictBackgroundStatus) {
      ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED -> BackgroundDataStatus.RESTRICTED
      ConnectivityManager.RESTRICT_BACKGROUND_STATUS_WHITELISTED,
      ConnectivityManager.RESTRICT_BACKGROUND_STATUS_DISABLED -> BackgroundDataStatus.UNRESTRICTED
      else -> BackgroundDataStatus.UNKNOWN
    }
  }

  override fun openBackgroundDataSettings() {
    val activity = activityBinding?.activity
    val target = Intent(Settings.ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS).apply {
      data = "package:${ctx.packageName}".toUri()
      if (activity == null) {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      }
    }
    try {
      (activity ?: ctx).startActivity(target)
      return
    } catch (_: Exception) {
      // Fall back to the generic app-details screen.
    }

    val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
      data = "package:${ctx.packageName}".toUri()
      addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    try {
      (activity ?: ctx).startActivity(details)
    } catch (e: Exception) {
      throw FlutterError(
        "ACTIVITY_LAUNCH_FAILED",
        "Failed to open background-data settings",
        e.toString()
      )
    }
  }

  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
    if (requestCode != BATTERY_REQUEST_CODE) {
      return false
    }
    // ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS always reports RESULT_CANCELED
    // regardless of what the user tapped, so ignore resultCode and re-read the
    // real state — same approach as ManageMediaPermissionDelegate.
    val callback = pendingBatteryResult
    pendingBatteryResult = null
    callback?.invoke(Result.success(isIgnoringBatteryOptimizations()))
    return true
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activityBinding = binding
    binding.addActivityResultListener(this)
    manageMediaPermissionDelegate.onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivityForConfigChanges() {
    detachActivity()
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivity() {
    detachActivity()
  }

  private fun detachActivity() {
    val callback = pendingBatteryResult
    pendingBatteryResult = null
    callback?.invoke(
      Result.failure(
        FlutterError("ACTIVITY_DETACHED", "Activity detached before battery-optimization result", null)
      )
    )
    activityBinding?.removeActivityResultListener(this)
    activityBinding = null
    manageMediaPermissionDelegate.onDetachedFromActivity()
  }

  companion object {
    // 1003 is ManageMediaPermissionDelegate's; each listener returns true only
    // for its own code, so both can be registered on the same binding.
    private const val BATTERY_REQUEST_CODE = 1004
  }
}
