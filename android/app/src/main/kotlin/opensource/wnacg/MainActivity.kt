package opensource.wnacg

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.display.DisplayManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.storage.StorageManager
import android.provider.Settings
import android.util.Log
import android.view.Display
import android.view.KeyEvent
import android.view.WindowManager
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {

    private val uiThreadHandler = Handler(Looper.getMainLooper())
    private var ioExecutor: ExecutorService? = null
    private var methodChannel: MethodChannel? = null
    private var volumeEventChannel: EventChannel? = null
    private var feedNetworkEventChannel: EventChannel? = null
    private var jmPreferencesChannel: JmPreferencesChannel? = null
    private var jmMetadataChannel: JmMetadataChannel? = null
    private var safExportChannel: SafExportChannel? = null
    private val feedNetworkStream by lazy { FeedNetworkStream(this) }
    private var volumeEvents: EventChannel.EventSink? = null
    private var downloadNoticeActive = false
    private var requestedDisplayMode: String = AndroidDisplayRefreshPolicy.MODE_AUTO
    private var displayModeInitialized = false
    private var displayListenerRegistered = false
    private var powerSaveReceiverRegistered = false

    private fun getIoExecutor(): ExecutorService {
        return ioExecutor ?: Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "wnacg-android-io").also { it.isDaemon = true }
        }.also { ioExecutor = it }
    }

    private fun MethodChannel.Result.runOnIo(
        originChannel: MethodChannel?,
        exec: () -> Any?,
    ) {
        getIoExecutor().execute {
            try {
                val data = exec()
                uiThreadHandler.post {
                    if (originChannel == null || methodChannel !== originChannel || isDestroyed) {
                        return@post
                    }
                    when (data) {
                        is Unit, null -> success(null)
                        else -> success(data)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Method call failed", e)
                uiThreadHandler.post {
                    if (originChannel == null || methodChannel !== originChannel || isDestroyed) {
                        return@post
                    }
                    error("ANDROID_IO_ERROR", e.message, null)
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "methods",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "androidGetVersion" -> result.success(Build.VERSION.SDK_INT)
                    "androidGetAppVersion" -> result.success(appVersion())
                    "androidCanInstallPackages" -> result.success(canInstallPackages())
                    "androidOpenInstallSettings" -> {
                        openInstallSettings()
                        result.success(null)
                    }
                    "androidInstallApk" -> {
                        try {
                            installApk(call.argument<String>("path"))
                            result.success(null)
                        } catch (e: Exception) {
                            Log.e(TAG, "APK install failed", e)
                            result.error("APK_INSTALL_FAILED", e.message, null)
                        }
                    }
                    "androidGetModes" -> result.success(modes())
                    "androidGetDisplayState" -> result.success(displayState())
                    "androidGetBatteryStatus" -> result.success(batteryStatus())
                    "androidSetMode" -> {
                        val state = setMode(call.argument<String>("mode") ?: "")
                        result.success(state)
                    }
                    "keepScreenOn" -> {
                        keepScreenOn(call.argument<Boolean>("flag") == true)
                        result.success(null)
                    }
                    "setScreenBrightness" -> {
                        val value = call.argument<Number>("brightness")?.toDouble()
                        if (value != null) {
                            setScreenBrightness(value)
                        }
                        result.success(null)
                    }
                    "resetScreenBrightness" -> {
                        resetScreenBrightness()
                        result.success(null)
                    }
                    "androidSetDisplayCutoutMode" -> {
                        setDisplayCutoutMode(call.argument<Boolean>("showInCutout") == true)
                        result.success(null)
                    }
                    "androidSetWindowPrivacy" -> {
                        setWindowPrivacy(
                            hideRecents = call.argument<Boolean>("hideRecents") == true,
                            blockScreenshots = call.argument<Boolean>("blockScreenshots") == true,
                        )
                        result.success(null)
                    }
                    "androidDownloadNotice" -> {
                        try {
                            androidDownloadNotice(call.argument<Boolean>("flag") == true)
                            result.success(null)
                        } catch (e: Exception) {
                            Log.e(TAG, "Download notice failed", e)
                            result.error("DOWNLOAD_NOTICE_FAILED", e.message, null)
                        }
                    }
                    "dataLocal" -> result.runOnIo(channel) {
                        AndroidPlatformHelpers.resolveDataLocalPath(filesDir)
                    }
                    "androidGetDownloadVolumes" -> result.runOnIo(channel) {
                        listDownloadStorageVolumes()
                    }
                    else -> result.notImplemented()
                }
            }
        }

        volumeEventChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "volume_button",
        ).also { channel ->
            channel.setStreamHandler(volumeStreamHandler)
        }
        feedNetworkEventChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "wnacg/feed_network",
        ).also { channel ->
            channel.setStreamHandler(feedNetworkStream)
        }
        jmMetadataChannel = JmMetadataChannel().also { handler ->
            handler.attach(flutterEngine.dartExecutor.binaryMessenger)
        }
        jmPreferencesChannel = JmPreferencesChannel(this).also { handler ->
            handler.attach(flutterEngine.dartExecutor.binaryMessenger)
        }
        safExportChannel = SafExportChannel(this).also { handler ->
            handler.attach(flutterEngine.dartExecutor.binaryMessenger)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        volumeEventChannel?.setStreamHandler(null)
        volumeEventChannel = null
        feedNetworkEventChannel?.setStreamHandler(null)
        feedNetworkEventChannel = null
        jmMetadataChannel?.dispose()
        jmMetadataChannel = null
        jmPreferencesChannel?.detach()
        jmPreferencesChannel = null
        safExportChannel?.detach()
        safExportChannel = null
        feedNetworkStream.setForeground(false)
        volumeEvents = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (jmPreferencesChannel?.onActivityResult(requestCode, resultCode, data) == true) {
            return
        }
        if (safExportChannel?.onActivityResult(requestCode, resultCode, data) == true) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onStart() {
        super.onStart()
        feedNetworkStream.setForeground(true)
        registerDisplayRefreshObservers()
    }

    override fun onResume() {
        super.onResume()
        if (displayModeInitialized) {
            applyDisplayRefreshMode()
        }
    }

    override fun onStop() {
        feedNetworkStream.setForeground(false)
        unregisterDisplayRefreshObservers()
        super.onStop()
    }

    override fun onDestroy() {
        unregisterDisplayRefreshObservers()
        volumeEvents = null
        if (!isChangingConfigurations && downloadNoticeActive) {
            requestDownloadNoticeStop()
            downloadNoticeActive = false
        }
        ioExecutor?.shutdownNow()
        ioExecutor = null
        jmMetadataChannel?.dispose()
        jmMetadataChannel = null
        jmPreferencesChannel?.dispose()
        jmPreferencesChannel = null
        safExportChannel?.dispose()
        safExportChannel = null
        super.onDestroy()
    }

    private fun mixDisplay(): Display? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.let { return it }
            val dm = getSystemService(DisplayManager::class.java)
            return dm?.getDisplay(Display.DEFAULT_DISPLAY)
        }
        @Suppress("DEPRECATION")
        return windowManager.defaultDisplay
    }

    private fun appVersion(): Map<String, Any> {
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageInfo(
                packageName,
                PackageManager.PackageInfoFlags.of(0L),
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(packageName, 0)
        }
        val build = PackageInfoCompat.getLongVersionCode(info)
        return mapOf(
            "versionName" to (info.versionName ?: ""),
            "versionCode" to build,
            "packageName" to packageName,
        )
    }

    private fun canInstallPackages(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()
    }

    private fun openInstallSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"),
                ),
            )
        }
    }

    private fun installApk(rawPath: String?) {
        val path = rawPath ?: throw IllegalArgumentException("APK path is missing")
        val apk = File(path).canonicalFile
        val updateRoot = File(cacheDir, "wnacg-updates").canonicalFile
        val rootPath = updateRoot.path + File.separator
        if (!apk.path.startsWith(rootPath) || !apk.isFile) {
            throw SecurityException("APK path is outside the update cache")
        }
        val uri = FileProvider.getUriForFile(
            this,
            "$packageName.fileprovider",
            apk,
        )
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(intent)
    }

    private fun modes(): List<String> {
        val env = buildDisplayEnvironment()
        return AndroidDisplayRefreshPolicy.canonicalModeTokens(env)
    }

    private fun displayState(): Map<String, Any?> {
        val env = buildDisplayEnvironment()
        val decision = AndroidDisplayRefreshPolicy.resolve(requestedDisplayMode, env)
        return AndroidDisplayRefreshPolicy.buildStateMap(env, decision)
    }

    private fun setMode(mode: String): Map<String, Any?> {
        requestedDisplayMode = mode
        displayModeInitialized = true
        return applyDisplayRefreshMode()
    }

    private fun applyDisplayRefreshMode(): Map<String, Any?> {
        val env = buildDisplayEnvironment()
        val decision = AndroidDisplayRefreshPolicy.resolve(requestedDisplayMode, env)
        if (!isFinishing && !isDestroyed) {
            applyRefreshRateDecision(decision)
        }
        return AndroidDisplayRefreshPolicy.buildStateMap(env, decision)
    }

    private fun applyRefreshRateDecision(decision: RefreshRateDecision) {
        val currentWindow = window ?: return
        val attrs = currentWindow.attributes
        var attrsChanged = false
        if (attrs.preferredDisplayModeId != decision.preferredDisplayModeId) {
            attrs.preferredDisplayModeId = decision.preferredDisplayModeId
            attrsChanged = true
        }
        @Suppress("DEPRECATION")
        if (attrs.preferredRefreshRate != decision.preferredRefreshRate) {
            attrs.preferredRefreshRate = decision.preferredRefreshRate
            attrsChanged = true
        }
        if (attrsChanged) {
            currentWindow.attributes = attrs
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            decision.frameRatePowerSavingsBalanced?.let { balanced ->
                if (currentWindow.isFrameRatePowerSavingsBalanced != balanced) {
                    currentWindow.isFrameRatePowerSavingsBalanced = balanced
                }
            }
            decision.frameRateBoostOnTouchEnabled?.let { boost ->
                if (currentWindow.frameRateBoostOnTouchEnabled != boost) {
                    currentWindow.frameRateBoostOnTouchEnabled = boost
                }
            }
        }
    }

    private fun buildDisplayEnvironment(): DisplayEnvironment {
        val currentDisplay = mixDisplay()
        val currentMode = currentDisplay?.mode?.let { toModeSnapshot(it) }
        val supportedModes = currentDisplay?.supportedModes
            ?.map { toModeSnapshot(it) }
            ?: emptyList()
        return DisplayEnvironment(
            sdkInt = Build.VERSION.SDK_INT,
            currentMode = currentMode,
            supportedModes = supportedModes,
            isPowerSaveMode = isPowerSaveEnabled(),
            isReducedMotion = readReducedMotion(),
            hasArrSupport = detectArrSupport(currentDisplay),
        )
    }

    private fun toModeSnapshot(mode: Display.Mode): DisplayModeSnapshot {
        val alternativeRates = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            mode.alternativeRefreshRates.toList()
        } else {
            emptyList()
        }
        return DisplayModeSnapshot(
            modeId = mode.modeId,
            physicalWidth = mode.physicalWidth,
            physicalHeight = mode.physicalHeight,
            refreshRate = mode.refreshRate,
            alternativeRefreshRates = alternativeRates,
        )
    }

    private fun isPowerSaveEnabled(): Boolean {
        return runCatching {
            getSystemService(PowerManager::class.java)?.isPowerSaveMode == true
        }.getOrDefault(false)
    }

    private fun batteryStatus(): Map<String, Any>? {
        return runCatching {
            val batteryManager = getSystemService(BatteryManager::class.java)
            val batteryIntent = registerReceiver(
                null,
                IntentFilter(Intent.ACTION_BATTERY_CHANGED),
            )
            val capacity = batteryManager?.getIntProperty(
                BatteryManager.BATTERY_PROPERTY_CAPACITY,
            ) ?: Int.MIN_VALUE
            val level = if (capacity in 0..100) {
                capacity
            } else {
                val rawLevel = batteryIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
                val rawScale = batteryIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
                if (rawLevel >= 0 && rawScale > 0) {
                    ((rawLevel * 100) / rawScale).coerceIn(0, 100)
                } else {
                    -1
                }
            }
            if (level !in 0..100) {
                return@runCatching null
            }
            val status = batteryIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL ||
                batteryManager?.isCharging == true
            mapOf<String, Any>(
                "level" to level,
                "isCharging" to isCharging,
            )
        }.getOrNull()
    }

    private fun readReducedMotion(): Boolean {
        return runCatching {
            val scale = Settings.Global.getFloat(
                contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE,
                1f,
            )
            scale == 0f
        }.getOrDefault(false)
    }

    private fun detectArrSupport(currentDisplay: Display?): Boolean {
        if (currentDisplay == null) return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
            runCatching { currentDisplay.hasArrSupport() }.getOrDefault(false)
        } else {
            false
        }
    }

    private val displayRefreshListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {
            if (displayModeInitialized && !isFinishing && !isDestroyed) {
                applyDisplayRefreshMode()
            }
        }

        override fun onDisplayRemoved(displayId: Int) {
            if (displayModeInitialized && !isFinishing && !isDestroyed) {
                applyDisplayRefreshMode()
            }
        }

        override fun onDisplayChanged(displayId: Int) {
            if (!displayModeInitialized || isFinishing || isDestroyed) return
            val activeDisplayId = mixDisplay()?.displayId
            if (activeDisplayId == null || activeDisplayId == displayId) {
                applyDisplayRefreshMode()
            }
        }
    }

    private val powerSaveModeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != PowerManager.ACTION_POWER_SAVE_MODE_CHANGED) return
            if (displayModeInitialized && !isFinishing && !isDestroyed) {
                applyDisplayRefreshMode()
            }
        }
    }

    private fun registerDisplayRefreshObservers() {
        if (!displayListenerRegistered) {
            runCatching {
                val dm = getSystemService(DisplayManager::class.java)
                if (dm != null) {
                    dm.registerDisplayListener(displayRefreshListener, uiThreadHandler)
                    displayListenerRegistered = true
                }
            }
        }
        if (!powerSaveReceiverRegistered) {
            runCatching {
                val filter = IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
                ContextCompat.registerReceiver(
                    this,
                    powerSaveModeReceiver,
                    filter,
                    ContextCompat.RECEIVER_NOT_EXPORTED,
                )
                powerSaveReceiverRegistered = true
            }
        }
    }

    private fun unregisterDisplayRefreshObservers() {
        if (displayListenerRegistered) {
            runCatching {
                getSystemService(DisplayManager::class.java)
                    ?.unregisterDisplayListener(displayRefreshListener)
            }
            displayListenerRegistered = false
        }
        if (powerSaveReceiverRegistered) {
            runCatching {
                unregisterReceiver(powerSaveModeReceiver)
            }
            powerSaveReceiverRegistered = false
        }
    }

    private val volumeStreamHandler = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            volumeEvents = events
        }

        override fun onCancel(arguments: Any?) {
            volumeEvents = null
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        val sink = volumeEvents
        if (sink != null) {
            if (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
                sink.success("DOWN")
                return true
            }
            if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) {
                sink.success("UP")
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeEvents != null &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN || keyCode == KeyEvent.KEYCODE_VOLUME_UP)
        ) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    private fun androidDownloadNotice(on: Boolean) {
        val intent = Intent(this, DownloadNoticeService::class.java)
        if (on) {
            ContextCompat.startForegroundService(this, intent)
            downloadNoticeActive = true
        } else {
            val wasActive = downloadNoticeActive
            downloadNoticeActive = false
            if (wasActive) {
                requestDownloadNoticeStop()
            } else {
                stopService(intent)
            }
        }
    }

    // Stop through an ordered ACTION_STOP start command so a pending
    // startForegroundService command always reaches startForeground first;
    // a bare stopService here could destroy the service before that happens.
    private fun requestDownloadNoticeStop() {
        val intent = Intent(this, DownloadNoticeService::class.java)
        try {
            startService(intent.setAction(DownloadNoticeService.ACTION_STOP))
        } catch (e: Exception) {
            Log.w(TAG, "Ordered download notice stop failed; falling back", e)
            try {
                stopService(Intent(this, DownloadNoticeService::class.java))
            } catch (e2: Exception) {
                Log.e(TAG, "Failed to stop download notice", e2)
            }
        }
    }

    private fun keepScreenOn(flag: Boolean) {
        if (isFinishing || isDestroyed) return
        if (flag) {
            window.setFlags(
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
            )
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    private fun setScreenBrightness(value: Double) {
        if (isFinishing || isDestroyed) return
        val currentWindow = window ?: return
        val attrs = currentWindow.attributes
        val clamped = AndroidPlatformHelpers.clampScreenBrightness(value)
        if (attrs.screenBrightness != clamped) {
            attrs.screenBrightness = clamped
            currentWindow.attributes = attrs
        }
    }

    private fun resetScreenBrightness() {
        if (isFinishing || isDestroyed) return
        val currentWindow = window ?: return
        val attrs = currentWindow.attributes
        val resetValue = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        if (attrs.screenBrightness != resetValue) {
            attrs.screenBrightness = resetValue
            currentWindow.attributes = attrs
        }
    }

    private fun setDisplayCutoutMode(showInCutout: Boolean) {
        if (isFinishing || isDestroyed) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        val currentWindow = window ?: return
        val attrs = currentWindow.attributes
        val mode = AndroidPlatformHelpers.resolveDisplayCutoutMode(
            showInCutout = showInCutout,
            shortEdgesMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES,
            neverMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_NEVER,
        )
        if (attrs.layoutInDisplayCutoutMode != mode) {
            attrs.layoutInDisplayCutoutMode = mode
            currentWindow.attributes = attrs
        }
    }

    private fun setWindowPrivacy(hideRecents: Boolean, blockScreenshots: Boolean) {
        if (isFinishing || isDestroyed) return
        val policy = AndroidPlatformHelpers.resolveWindowPrivacyPolicy(
            sdkInt = Build.VERSION.SDK_INT,
            hideRecents = hideRecents,
            blockScreenshots = blockScreenshots,
        )
        val currentWindow = window
        if (currentWindow != null) {
            if (policy.setFlagSecure) {
                currentWindow.setFlags(
                    WindowManager.LayoutParams.FLAG_SECURE,
                    WindowManager.LayoutParams.FLAG_SECURE,
                )
            } else {
                currentWindow.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
        }
        val recentsEnabled = policy.recentsScreenshotEnabled
        if (recentsEnabled != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(recentsEnabled)
        }
    }

    private fun listDownloadStorageVolumes(): List<Map<String, Any>> {
        val candidates = ArrayList<AndroidPlatformHelpers.StorageVolumeCandidate>()
        val storageManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            getSystemService(StorageManager::class.java)
        } else {
            null
        }

        val internalDir = File(AndroidPlatformHelpers.resolveDataLocalPath(filesDir))
        val internalCanonical = try {
            internalDir.canonicalPath
        } catch (_: Exception) {
            internalDir.absolutePath
        }
        val (internalTotal, internalAvailable) = readVolumeSpace(internalDir)
        candidates.add(
            AndroidPlatformHelpers.StorageVolumeCandidate(
                canonicalPath = internalCanonical,
                isInternal = true,
                isRemovable = false,
                isEmulated = false,
                mounted = true,
                writable = internalDir.exists() && internalDir.canWrite(),
                totalBytes = internalTotal,
                availableBytes = internalAvailable,
            ),
        )

        val externalDirs = ContextCompat.getExternalFilesDirs(this, null)
        for ((index, dir) in externalDirs.withIndex()) {
            if (dir == null) {
                continue
            }
            val state = try {
                Environment.getExternalStorageState(dir)
            } catch (_: Exception) {
                Environment.MEDIA_UNKNOWN
            }
            val mounted =
                state == Environment.MEDIA_MOUNTED ||
                    state == Environment.MEDIA_MOUNTED_READ_ONLY
            if (!mounted) {
                continue
            }
            val isRemovable = try {
                Environment.isExternalStorageRemovable(dir)
            } catch (_: Exception) {
                index > 0
            }
            val isEmulated = try {
                Environment.isExternalStorageEmulated(dir)
            } catch (_: Exception) {
                index == 0
            }
            // Skip primary emulated external storage when it shares internal flash
            // so single-storage devices do not expose a duplicate volume selector.
            if (index == 0 && !isRemovable && isEmulated) {
                continue
            }
            if (!dir.exists()) {
                try {
                    dir.mkdirs()
                } catch (_: Exception) {
                    // Best-effort; writability check below reflects failure.
                }
            }
            val canonicalPath = try {
                dir.canonicalPath
            } catch (_: Exception) {
                dir.absolutePath
            }
            val (totalBytes, availableBytes) = readVolumeSpace(dir)
            val writable =
                state == Environment.MEDIA_MOUNTED &&
                    dir.isDirectory &&
                    dir.canWrite()
            val description = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    storageManager?.getStorageVolume(dir)?.getDescription(this)
                } catch (_: Exception) {
                    null
                }
            } else {
                null
            }
            candidates.add(
                AndroidPlatformHelpers.StorageVolumeCandidate(
                    canonicalPath = canonicalPath,
                    isInternal = false,
                    isRemovable = isRemovable,
                    isEmulated = isEmulated,
                    mounted = true,
                    writable = writable,
                    totalBytes = totalBytes,
                    availableBytes = availableBytes,
                    systemDescription = description,
                ),
            )
        }

        return AndroidPlatformHelpers.buildDownloadVolumeMaps(candidates)
    }

    private fun readVolumeSpace(dir: File): Pair<Long, Long> {
        return try {
            val target = if (dir.exists()) dir else dir.parentFile ?: dir
            val stat = StatFs(target.path)
            Pair(stat.totalBytes, stat.availableBytes)
        } catch (_: Exception) {
            Pair(0L, 0L)
        }
    }

    companion object {
        private const val TAG = "MainActivity"
    }
}
