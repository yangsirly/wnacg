package opensource.wnacg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidDisplayRefreshPolicyTest {

    private fun mode(
        id: Int,
        width: Int = 1080,
        height: Int = 2400,
        fps: Float,
        alt: List<Float> = emptyList(),
    ): DisplayModeSnapshot = DisplayModeSnapshot(
        modeId = id,
        physicalWidth = width,
        physicalHeight = height,
        refreshRate = fps,
        alternativeRefreshRates = alt,
    )

    @Test
    fun supports60HzOnlyDisplayWithoutForcingMode() {
        val m60 = mode(id = 1, fps = 60.0f)
        val env = DisplayEnvironment(
            sdkInt = 34,
            currentMode = m60,
            supportedModes = listOf(m60),
        )

        val autoDecision = AndroidDisplayRefreshPolicy.resolve("", env)
        assertEquals(0, autoDecision.preferredDisplayModeId)
        assertEquals(0f, autoDecision.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_DEGRADED_SINGLE_RATE, autoDecision.appliedStrategy)
        assertNull(autoDecision.appliedHz)
        assertEquals(listOf(60), autoDecision.supportedSameResHz)

        val manual60 = AndroidDisplayRefreshPolicy.resolve("hz:60", env)
        assertEquals(0, manual60.preferredDisplayModeId)
        assertEquals(60.0f, manual60.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_MANUAL_HZ, manual60.appliedStrategy)
    }

    @Test
    fun supports90Hz120HzAnd144HzSameResolutionDisplays() {
        // 90 Hz display on API 33
        val env90 = DisplayEnvironment(
            sdkInt = 33,
            currentMode = mode(id = 1, fps = 60.0f),
            supportedModes = listOf(
                mode(id = 1, fps = 60.0f),
                mode(id = 2, fps = 90.00001f),
            ),
        )
        val auto90 = AndroidDisplayRefreshPolicy.resolve("auto", env90)
        assertEquals(0, auto90.preferredDisplayModeId)
        assertEquals(90.00001f, auto90.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_HINT_HIGH, auto90.appliedStrategy)
        assertEquals(listOf(60, 90), auto90.supportedSameResHz)

        // 120 Hz display on API 34
        val env120 = DisplayEnvironment(
            sdkInt = 34,
            currentMode = mode(id = 1, fps = 60.0f),
            supportedModes = listOf(
                mode(id = 1, fps = 60.0f),
                mode(id = 2, fps = 90.0f),
                mode(id = 3, fps = 120.0f),
            ),
        )
        val auto120 = AndroidDisplayRefreshPolicy.resolve("auto", env120)
        assertEquals(0, auto120.preferredDisplayModeId)
        assertEquals(120.0f, auto120.preferredRefreshRate, 0.001f)
        assertEquals(listOf(60, 90, 120), auto120.supportedSameResHz)

        // 144 Hz display on API 34 with manual 60/90/120/144 selection
        val env144 = DisplayEnvironment(
            sdkInt = 34,
            currentMode = mode(id = 1, fps = 60.0f),
            supportedModes = listOf(
                mode(id = 1, fps = 59.94f),
                mode(id = 2, fps = 60.000004f),
                mode(id = 3, fps = 90.0f),
                mode(id = 4, fps = 120.00001f),
                mode(id = 5, fps = 144.0f),
            ),
        )
        assertEquals(listOf("hz:60", "hz:90", "hz:120", "hz:144"), AndroidDisplayRefreshPolicy.canonicalModeTokens(env144))

        for (target in listOf(60, 90, 120, 144)) {
            val manual = AndroidDisplayRefreshPolicy.resolve("hz:$target", env144)
            assertEquals(0, manual.preferredDisplayModeId)
            assertEquals(target.toFloat(), manual.preferredRefreshRate, 0.1f)
            assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_MANUAL_HZ, manual.appliedStrategy)
        }
    }

    @Test
    fun android15And16ArrSmartAdaptiveSavesPowerWithoutHardLocking() {
        // Android 15 (API 35) with seamless alternativeRefreshRates (ARR capable)
        val arrMode15 = mode(id = 1, fps = 120.0f, alt = listOf(60.0f, 90.0f))
        val env15Arr = DisplayEnvironment(
            sdkInt = 35,
            currentMode = arrMode15,
            supportedModes = listOf(arrMode15),
            hasArrSupport = false,
        )
        val auto15 = AndroidDisplayRefreshPolicy.resolve("auto", env15Arr)
        assertTrue(auto15.arrCapable)
        assertEquals(0, auto15.preferredDisplayModeId)
        assertEquals(0f, auto15.preferredRefreshRate, 0.001f)
        assertEquals(true, auto15.frameRateBoostOnTouchEnabled)
        assertEquals(true, auto15.frameRatePowerSavingsBalanced)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_ARR_AUTO, auto15.appliedStrategy)
        assertNull(auto15.appliedHz)

        // Android 16 (API 36) with Display.hasArrSupport() == true
        val env16Arr = DisplayEnvironment(
            sdkInt = 36,
            currentMode = mode(id = 1, fps = 144.0f, alt = listOf(60.0f, 90.0f, 120.0f)),
            supportedModes = listOf(mode(id = 1, fps = 144.0f, alt = listOf(60.0f, 90.0f, 120.0f))),
            hasArrSupport = true,
        )
        val auto16 = AndroidDisplayRefreshPolicy.resolve("auto", env16Arr)
        assertTrue(auto16.arrCapable)
        assertEquals(0, auto16.preferredDisplayModeId)
        assertEquals(0f, auto16.preferredRefreshRate, 0.001f)
        assertEquals(true, auto16.frameRateBoostOnTouchEnabled)
        assertEquals(true, auto16.frameRatePowerSavingsBalanced)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_ARR_AUTO, auto16.appliedStrategy)

        // Manual 60 Hz cap on Android 16 ARR disables touch boost while keeping power balance
        val cap60 = AndroidDisplayRefreshPolicy.resolve("hz:60", env16Arr)
        assertEquals(0, cap60.preferredDisplayModeId)
        assertEquals(60.0f, cap60.preferredRefreshRate, 0.001f)
        assertEquals(false, cap60.frameRateBoostOnTouchEnabled)
        assertEquals(true, cap60.frameRatePowerSavingsBalanced)

        // Android 16 without ARR falls back to soft preferredRefreshRate hint
        val env16NonArr = DisplayEnvironment(
            sdkInt = 36,
            currentMode = mode(id = 1, fps = 60.0f),
            supportedModes = listOf(
                mode(id = 1, fps = 60.0f),
                mode(id = 2, fps = 120.0f),
            ),
            hasArrSupport = false,
        )
        val auto16NonArr = AndroidDisplayRefreshPolicy.resolve("auto", env16NonArr)
        assertFalse(auto16NonArr.arrCapable)
        assertEquals(0, auto16NonArr.preferredDisplayModeId)
        assertEquals(120.0f, auto16NonArr.preferredRefreshRate, 0.001f)
        assertEquals(true, auto16NonArr.frameRateBoostOnTouchEnabled)
        assertEquals(true, auto16NonArr.frameRatePowerSavingsBalanced)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_HINT_HIGH, auto16NonArr.appliedStrategy)
    }

    @Test
    fun neverSwitchesResolutionAndExcludesCrossResolutionModes() {
        val fhd60 = mode(id = 1, width = 1080, height = 2400, fps = 60.0f)
        val fhd90 = mode(id = 2, width = 1080, height = 2400, fps = 90.0f)
        val qhd120 = mode(id = 3, width = 1440, height = 3200, fps = 120.0f)
        val qhd144 = mode(id = 4, width = 1440, height = 3200, fps = 144.0f)

        val env = DisplayEnvironment(
            sdkInt = 34,
            currentMode = fhd60,
            supportedModes = listOf(fhd60, fhd90, qhd120, qhd144),
        )

        assertEquals(listOf("hz:60", "hz:90"), AndroidDisplayRefreshPolicy.canonicalModeTokens(env))

        val auto = AndroidDisplayRefreshPolicy.resolve("auto", env)
        assertEquals(0, auto.preferredDisplayModeId)
        assertEquals(90.0f, auto.preferredRefreshRate, 0.001f)
        assertEquals(listOf(60, 90), auto.supportedSameResHz)

        val manual144 = AndroidDisplayRefreshPolicy.resolve("hz:144", env)
        assertEquals(0, manual144.preferredDisplayModeId)
        assertEquals(90.0f, manual144.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_DEGRADED_RATE_FALLBACK, manual144.appliedStrategy)
        assertEquals("hz:144", manual144.preference.canonicalToken)
    }

    @Test
    fun respectsPowerSaveAndReducedMotionWhilePreservingPreference() {
        val envBase = DisplayEnvironment(
            sdkInt = 35,
            currentMode = mode(id = 1, fps = 120.0f, alt = listOf(60.0f, 90.0f)),
            supportedModes = listOf(mode(id = 1, fps = 120.0f, alt = listOf(60.0f, 90.0f))),
        )

        // Power save degrades Auto, High, and ManualHz while preserving user preference
        val envPowerSave = envBase.copy(isPowerSaveMode = true)
        for (raw in listOf("auto", "high", "hz:120")) {
            val dec = AndroidDisplayRefreshPolicy.resolve(raw, envPowerSave)
            assertEquals(0, dec.preferredDisplayModeId)
            assertEquals(0f, dec.preferredRefreshRate, 0.001f)
            assertEquals(false, dec.frameRateBoostOnTouchEnabled)
            assertEquals(true, dec.frameRatePowerSavingsBalanced)
            assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_DEGRADED_POWER_SAVE, dec.appliedStrategy)
            assertEquals(raw, dec.preference.canonicalToken)
        }

        // Turning power save off restores user manual 120 Hz immediately
        val restored = AndroidDisplayRefreshPolicy.resolve("hz:120", envBase)
        assertEquals(120.0f, restored.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_MANUAL_HZ, restored.appliedStrategy)

        // Reduced motion degrades Auto, while System stays System and ManualHz stays honored
        val envReduced = envBase.copy(isReducedMotion = true)
        val autoReduced = AndroidDisplayRefreshPolicy.resolve("auto", envReduced)
        assertEquals(0f, autoReduced.preferredRefreshRate, 0.001f)
        assertEquals(false, autoReduced.frameRateBoostOnTouchEnabled)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_DEGRADED_REDUCED_MOTION, autoReduced.appliedStrategy)

        val manualReduced = AndroidDisplayRefreshPolicy.resolve("hz:90", envReduced)
        assertEquals(90.0f, manualReduced.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_MANUAL_HZ, manualReduced.appliedStrategy)
    }

    @Test
    fun parsesLegacyModeToStringAndCorruptedSettingsSafely() {
        val legacyAndroid10 = "{id=2, width=1080, height=2340, fps=90.0}"
        val legacyAndroid13 =
            "{id=4, width=1440, height=3200, fps=120.00001, alternativeRefreshRates=[60.0, 90.0]}"
        val legacyAndroid15 =
            "{id=5, width=1080, height=2400, fps=143.98, vsync=143.98, alternativeRefreshRates=[60.0, 120.0], supportedHdrTypes=[2, 3]}"

        assertEquals(
            RefreshRatePreference.ManualHz(90, fromLegacy = true),
            AndroidDisplayRefreshPolicy.parsePreference(legacyAndroid10),
        )
        assertEquals(
            RefreshRatePreference.ManualHz(120, fromLegacy = true),
            AndroidDisplayRefreshPolicy.parsePreference(legacyAndroid13),
        )
        assertEquals(
            RefreshRatePreference.ManualHz(144, fromLegacy = true),
            AndroidDisplayRefreshPolicy.parsePreference(legacyAndroid15),
        )
        assertEquals(
            RefreshRatePreference.ManualHz(90, fromLegacy = true),
            AndroidDisplayRefreshPolicy.parsePreference("90Hz"),
        )
        assertEquals(
            RefreshRatePreference.Auto,
            AndroidDisplayRefreshPolicy.parsePreference(""),
        )
        assertEquals(
            RefreshRatePreference.Auto,
            AndroidDisplayRefreshPolicy.parsePreference("corrupted_mode_string"),
        )
        assertEquals(
            RefreshRatePreference.Auto,
            AndroidDisplayRefreshPolicy.parsePreference("{id=1, fps=0.0}"),
        )
        assertEquals(
            RefreshRatePreference.Auto,
            AndroidDisplayRefreshPolicy.parsePreference("{id=1, fps=9999.0}"),
        )

        // Legacy 1440p@120Hz string applied on a 1080p [60, 120] display matches 120 Hz without resolution switch
        val fhdEnv = DisplayEnvironment(
            sdkInt = 34,
            currentMode = mode(id = 1, width = 1080, height = 2400, fps = 60.0f),
            supportedModes = listOf(
                mode(id = 1, width = 1080, height = 2400, fps = 60.0f),
                mode(id = 2, width = 1080, height = 2400, fps = 120.0f),
                mode(id = 3, width = 1440, height = 3200, fps = 120.0f),
            ),
        )
        val dec = AndroidDisplayRefreshPolicy.resolve(legacyAndroid13, fhdEnv)
        assertEquals(0, dec.preferredDisplayModeId)
        assertEquals(120.0f, dec.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_MANUAL_HZ, dec.appliedStrategy)

        // State map never leaks raw Display.Mode.toString()
        val stateMap = AndroidDisplayRefreshPolicy.buildStateMap(fhdEnv, dec)
        assertEquals("hz:120", stateMap["requestedMode"])
        assertFalse(stateMap.values.any { it.toString().contains("width=") || it.toString().contains("fps=") })
    }

    @Test
    fun handlesUnavailableDisplayAndLifecycleTransitionsCleanly() {
        val unavailableEnv = DisplayEnvironment(
            sdkInt = 34,
            currentMode = null,
            supportedModes = emptyList(),
        )
        val unavailable = AndroidDisplayRefreshPolicy.resolve("hz:120", unavailableEnv)
        assertEquals(0, unavailable.preferredDisplayModeId)
        assertEquals(0f, unavailable.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_UNAVAILABLE, unavailable.appliedStrategy)
        assertTrue(unavailable.supportedSameResHz.isEmpty())

        // Simulate foldable lifecycle: 120 Hz inner display -> 60 Hz cover display -> 120 Hz inner display
        val innerEnv = DisplayEnvironment(
            sdkInt = 34,
            currentMode = mode(id = 10, width = 2208, height = 1840, fps = 120.0f),
            supportedModes = listOf(
                mode(id = 9, width = 2208, height = 1840, fps = 60.0f),
                mode(id = 10, width = 2208, height = 1840, fps = 120.0f),
            ),
        )
        val coverEnv = DisplayEnvironment(
            sdkInt = 34,
            currentMode = mode(id = 1, width = 904, height = 2316, fps = 60.0f),
            supportedModes = listOf(mode(id = 1, width = 904, height = 2316, fps = 60.0f)),
        )

        val d1 = AndroidDisplayRefreshPolicy.resolve("hz:120", innerEnv)
        assertEquals(120.0f, d1.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_MANUAL_HZ, d1.appliedStrategy)

        val d2 = AndroidDisplayRefreshPolicy.resolve("hz:120", coverEnv)
        assertEquals(60.0f, d2.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_DEGRADED_RATE_FALLBACK, d2.appliedStrategy)
        assertEquals("hz:120", d2.preference.canonicalToken)

        val d3 = AndroidDisplayRefreshPolicy.resolve("hz:120", innerEnv)
        assertEquals(120.0f, d3.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_MANUAL_HZ, d3.appliedStrategy)

        // System mode always resets overrides cleanly
        val sys = AndroidDisplayRefreshPolicy.resolve("system", innerEnv)
        assertEquals(0, sys.preferredDisplayModeId)
        assertEquals(0f, sys.preferredRefreshRate, 0.001f)
        assertEquals(AndroidDisplayRefreshPolicy.STRATEGY_SYSTEM, sys.appliedStrategy)
    }
}
