package opensource.wnacg

import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Immutable snapshot of an Android Display.Mode for pure policy evaluation.
 */
internal data class DisplayModeSnapshot(
    val modeId: Int,
    val physicalWidth: Int,
    val physicalHeight: Int,
    val refreshRate: Float,
    val alternativeRefreshRates: List<Float> = emptyList(),
)

/**
 * Immutable snapshot of the active display and system power/motion constraints.
 */
internal data class DisplayEnvironment(
    val sdkInt: Int,
    val currentMode: DisplayModeSnapshot?,
    val supportedModes: List<DisplayModeSnapshot>,
    val isPowerSaveMode: Boolean = false,
    val isReducedMotion: Boolean = false,
    val hasArrSupport: Boolean = false,
)

/**
 * Canonical user refresh-rate preference parsed from persisted configuration.
 */
internal sealed class RefreshRatePreference {
    abstract val canonicalToken: String

    /** Smart adaptive high refresh within current resolution, power-saving when static. */
    data object Auto : RefreshRatePreference() {
        override val canonicalToken: String = AndroidDisplayRefreshPolicy.MODE_AUTO
    }

    /** Defer entirely to Android system policy. */
    data object System : RefreshRatePreference() {
        override val canonicalToken: String = AndroidDisplayRefreshPolicy.MODE_SYSTEM
    }

    /** Prefer highest available same-resolution refresh rate while respecting power save. */
    data object High : RefreshRatePreference() {
        override val canonicalToken: String = AndroidDisplayRefreshPolicy.MODE_HIGH
    }

    /** Manual target refresh rate in Hz, always constrained to current physical resolution. */
    data class ManualHz(
        val targetHz: Int,
        val fromLegacy: Boolean = false,
    ) : RefreshRatePreference() {
        override val canonicalToken: String = "${AndroidDisplayRefreshPolicy.HZ_PREFIX}$targetHz"
    }
}

/**
 * Window attributes decision produced by [AndroidDisplayRefreshPolicy.resolve].
 *
 * Notice [preferredDisplayModeId] is always 0 so the policy never hard-locks a
 * Display.Mode or switches physical screen resolution.
 */
internal data class RefreshRateDecision(
    val preference: RefreshRatePreference,
    val preferredDisplayModeId: Int,
    val preferredRefreshRate: Float,
    val frameRateBoostOnTouchEnabled: Boolean?,
    val frameRatePowerSavingsBalanced: Boolean?,
    val appliedStrategy: String,
    val appliedHz: Float?,
    val supportedSameResHz: List<Int>,
    val arrCapable: Boolean,
)

internal object AndroidDisplayRefreshPolicy {
    const val MODE_AUTO = "auto"
    const val MODE_SYSTEM = "system"
    const val MODE_HIGH = "high"
    const val HZ_PREFIX = "hz:"

    const val STRATEGY_SYSTEM = "system"
    const val STRATEGY_ARR_AUTO = "arr_auto"
    const val STRATEGY_ARR_HIGH = "arr_high"
    const val STRATEGY_HINT_HIGH = "hint_high"
    const val STRATEGY_MANUAL_HZ = "manual_hz"
    const val STRATEGY_DEGRADED_POWER_SAVE = "degraded_power_save"
    const val STRATEGY_DEGRADED_REDUCED_MOTION = "degraded_reduced_motion"
    const val STRATEGY_DEGRADED_SINGLE_RATE = "degraded_single_rate"
    const val STRATEGY_DEGRADED_RATE_FALLBACK = "degraded_rate_fallback"
    const val STRATEGY_UNAVAILABLE = "unavailable"

    private const val MIN_VALID_HZ = 24
    private const val MAX_VALID_HZ = 480
    private const val HIGH_REFRESH_THRESHOLD_HZ = 60.5f
    private const val EXACT_HZ_TOLERANCE = 1.5f
    private const val API_VANILLA_ICE_CREAM = 35
    private const val API_BAKLAVA = 36

    private val LEGACY_FPS_REGEX = Regex(
        """\bfps\s*=\s*([0-9]+(?:\.[0-9]+)?)""",
        RegexOption.IGNORE_CASE,
    )
    private val MANUAL_HZ_REGEX = Regex(
        """^(?:hz:)?\s*([0-9]+(?:\.[0-9]+)?)\s*(?:hz)?$""",
        RegexOption.IGNORE_CASE,
    )

    /**
     * Parses canonical tokens ("", "auto", "system", "high", "hz:120") as well as
     * legacy Android Display.Mode.toString() strings (e.g.
     * "{id=2, width=1080, height=2400, fps=120.00001, alternativeRefreshRates=[60.0]}").
     */
    fun parsePreference(raw: String?): RefreshRatePreference {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) {
            return RefreshRatePreference.Auto
        }
        when (trimmed.lowercase()) {
            MODE_AUTO, "smart", "default" -> return RefreshRatePreference.Auto
            MODE_SYSTEM -> return RefreshRatePreference.System
            MODE_HIGH, "max" -> return RefreshRatePreference.High
        }

        MANUAL_HZ_REGEX.matchEntire(trimmed)?.let { match ->
            val hz = parseValidHz(match.groupValues[1])
            if (hz != null) {
                val isCanonical = trimmed.lowercase().startsWith(HZ_PREFIX)
                return RefreshRatePreference.ManualHz(
                    targetHz = hz,
                    fromLegacy = !isCanonical,
                )
            }
        }

        LEGACY_FPS_REGEX.find(trimmed)?.let { match ->
            val hz = parseValidHz(match.groupValues[1])
            if (hz != null) {
                return RefreshRatePreference.ManualHz(
                    targetHz = hz,
                    fromLegacy = true,
                )
            }
        }

        return RefreshRatePreference.Auto
    }

    /**
     * Extracts deduplicated, ascending same-resolution refresh rates (rounded Hz -> best Float).
     * Modes with a different physical width or height are strictly excluded.
     */
    fun sameResolutionRates(env: DisplayEnvironment): Map<Int, Float> {
        val current = env.currentMode ?: return emptyMap()
        val width = current.physicalWidth
        val height = current.physicalHeight
        if (width <= 0 || height <= 0) {
            return emptyMap()
        }

        val candidates = mutableListOf<Float>()
        fun addRate(rate: Float) {
            if (rate.isFinite() && rate >= MIN_VALID_HZ && rate <= MAX_VALID_HZ) {
                candidates.add(rate)
            }
        }

        addRate(current.refreshRate)
        current.alternativeRefreshRates.forEach(::addRate)

        for (mode in env.supportedModes) {
            if (mode.physicalWidth == width && mode.physicalHeight == height) {
                addRate(mode.refreshRate)
                mode.alternativeRefreshRates.forEach(::addRate)
            }
        }

        val byBucket = mutableMapOf<Int, Float>()
        for (rate in candidates) {
            val bucket = rate.roundToInt().coerceIn(MIN_VALID_HZ, MAX_VALID_HZ)
            val existing = byBucket[bucket]
            if (existing == null || abs(rate - bucket) < abs(existing - bucket)) {
                byBucket[bucket] = rate
            }
        }

        return byBucket.toSortedMap()
    }

    /**
     * Returns canonical same-resolution Hz tokens (e.g. ["hz:60", "hz:90", "hz:120"])
     * without ever exposing Display.Mode.toString().
     */
    fun canonicalModeTokens(env: DisplayEnvironment): List<String> {
        return sameResolutionRates(env).keys.map { "$HZ_PREFIX$it" }
    }

    /**
     * Determines whether Android 15/16 Adaptive Refresh Rate (ARR) should manage
     * dynamic refresh-rate scaling natively for this display.
     */
    fun isArrCapable(env: DisplayEnvironment): Boolean {
        if (env.sdkInt < API_VANILLA_ICE_CREAM) {
            return false
        }
        if (env.sdkInt >= API_BAKLAVA) {
            return env.hasArrSupport
        }
        if (env.hasArrSupport) {
            return true
        }
        val current = env.currentMode ?: return false
        val altRates = current.alternativeRefreshRates.filter {
            it.isFinite() && it >= MIN_VALID_HZ && it <= MAX_VALID_HZ
        }
        return altRates.isNotEmpty() &&
            (current.refreshRate > HIGH_REFRESH_THRESHOLD_HZ ||
                altRates.any { it > HIGH_REFRESH_THRESHOLD_HZ })
    }

    fun resolve(rawPreference: String?, env: DisplayEnvironment): RefreshRateDecision {
        val preference = parsePreference(rawPreference)
        val rates = sameResolutionRates(env)
        val supportedHz = rates.keys.toList()
        val arrCapable = isArrCapable(env)
        val supportsArrWindowApis = env.sdkInt >= API_VANILLA_ICE_CREAM

        if (env.currentMode == null || rates.isEmpty()) {
            return RefreshRateDecision(
                preference = preference,
                preferredDisplayModeId = 0,
                preferredRefreshRate = 0f,
                frameRateBoostOnTouchEnabled = null,
                frameRatePowerSavingsBalanced = null,
                appliedStrategy = STRATEGY_UNAVAILABLE,
                appliedHz = null,
                supportedSameResHz = emptyList(),
                arrCapable = false,
            )
        }

        val maxEntry = rates.entries.last()
        val maxHz = maxEntry.value

        return when (preference) {
            RefreshRatePreference.System -> RefreshRateDecision(
                preference = preference,
                preferredDisplayModeId = 0,
                preferredRefreshRate = 0f,
                frameRateBoostOnTouchEnabled = if (supportsArrWindowApis) true else null,
                frameRatePowerSavingsBalanced = if (supportsArrWindowApis) true else null,
                appliedStrategy = STRATEGY_SYSTEM,
                appliedHz = null,
                supportedSameResHz = supportedHz,
                arrCapable = arrCapable,
            )

            RefreshRatePreference.Auto -> when {
                env.isPowerSaveMode -> degradedSystemDecision(
                    preference = preference,
                    strategy = STRATEGY_DEGRADED_POWER_SAVE,
                    supportedHz = supportedHz,
                    arrCapable = arrCapable,
                    supportsArrWindowApis = supportsArrWindowApis,
                )

                env.isReducedMotion -> degradedSystemDecision(
                    preference = preference,
                    strategy = STRATEGY_DEGRADED_REDUCED_MOTION,
                    supportedHz = supportedHz,
                    arrCapable = arrCapable,
                    supportsArrWindowApis = supportsArrWindowApis,
                )

                maxHz <= HIGH_REFRESH_THRESHOLD_HZ -> degradedSystemDecision(
                    preference = preference,
                    strategy = STRATEGY_DEGRADED_SINGLE_RATE,
                    supportedHz = supportedHz,
                    arrCapable = arrCapable,
                    supportsArrWindowApis = supportsArrWindowApis,
                )

                arrCapable -> RefreshRateDecision(
                    preference = preference,
                    preferredDisplayModeId = 0,
                    preferredRefreshRate = 0f,
                    frameRateBoostOnTouchEnabled = true,
                    frameRatePowerSavingsBalanced = true,
                    appliedStrategy = STRATEGY_ARR_AUTO,
                    appliedHz = null,
                    supportedSameResHz = supportedHz,
                    arrCapable = true,
                )

                else -> RefreshRateDecision(
                    preference = preference,
                    preferredDisplayModeId = 0,
                    preferredRefreshRate = maxHz,
                    frameRateBoostOnTouchEnabled = if (supportsArrWindowApis) true else null,
                    frameRatePowerSavingsBalanced = if (supportsArrWindowApis) true else null,
                    appliedStrategy = STRATEGY_HINT_HIGH,
                    appliedHz = maxHz,
                    supportedSameResHz = supportedHz,
                    arrCapable = false,
                )
            }

            RefreshRatePreference.High -> when {
                env.isPowerSaveMode -> degradedSystemDecision(
                    preference = preference,
                    strategy = STRATEGY_DEGRADED_POWER_SAVE,
                    supportedHz = supportedHz,
                    arrCapable = arrCapable,
                    supportsArrWindowApis = supportsArrWindowApis,
                )

                maxHz <= HIGH_REFRESH_THRESHOLD_HZ -> degradedSystemDecision(
                    preference = preference,
                    strategy = STRATEGY_DEGRADED_SINGLE_RATE,
                    supportedHz = supportedHz,
                    arrCapable = arrCapable,
                    supportsArrWindowApis = supportsArrWindowApis,
                )

                arrCapable -> RefreshRateDecision(
                    preference = preference,
                    preferredDisplayModeId = 0,
                    preferredRefreshRate = 0f,
                    frameRateBoostOnTouchEnabled = true,
                    frameRatePowerSavingsBalanced = true,
                    appliedStrategy = STRATEGY_ARR_HIGH,
                    appliedHz = null,
                    supportedSameResHz = supportedHz,
                    arrCapable = true,
                )

                else -> RefreshRateDecision(
                    preference = preference,
                    preferredDisplayModeId = 0,
                    preferredRefreshRate = maxHz,
                    frameRateBoostOnTouchEnabled = if (supportsArrWindowApis) true else null,
                    frameRatePowerSavingsBalanced = if (supportsArrWindowApis) true else null,
                    appliedStrategy = STRATEGY_HINT_HIGH,
                    appliedHz = maxHz,
                    supportedSameResHz = supportedHz,
                    arrCapable = false,
                )
            }

            is RefreshRatePreference.ManualHz -> {
                if (env.isPowerSaveMode) {
                    return degradedSystemDecision(
                        preference = preference,
                        strategy = STRATEGY_DEGRADED_POWER_SAVE,
                        supportedHz = supportedHz,
                        arrCapable = arrCapable,
                        supportsArrWindowApis = supportsArrWindowApis,
                    )
                }

                val exactMatch = rates.values.minByOrNull { abs(it - preference.targetHz) }
                    ?.takeIf { abs(it - preference.targetHz) <= EXACT_HZ_TOLERANCE }

                val (resolvedHz, strategy) = if (exactMatch != null) {
                    exactMatch to STRATEGY_MANUAL_HZ
                } else {
                    val lowerOrEqual = rates.entries
                        .lastOrNull { it.key <= preference.targetHz }
                        ?.value
                    val fallback = lowerOrEqual ?: rates.entries.first().value
                    fallback to STRATEGY_DEGRADED_RATE_FALLBACK
                }

                val allowBoost = resolvedHz > HIGH_REFRESH_THRESHOLD_HZ
                RefreshRateDecision(
                    preference = preference,
                    preferredDisplayModeId = 0,
                    preferredRefreshRate = resolvedHz,
                    frameRateBoostOnTouchEnabled = if (supportsArrWindowApis) allowBoost else null,
                    frameRatePowerSavingsBalanced = if (supportsArrWindowApis) true else null,
                    appliedStrategy = strategy,
                    appliedHz = resolvedHz,
                    supportedSameResHz = supportedHz,
                    arrCapable = arrCapable,
                )
            }
        }
    }

    fun buildStateMap(
        env: DisplayEnvironment,
        decision: RefreshRateDecision,
    ): Map<String, Any?> {
        val current = env.currentMode
        return mapOf(
            "sdkInt" to env.sdkInt,
            "supportedHz" to decision.supportedSameResHz,
            "currentHz" to (current?.refreshRate?.toDouble() ?: 0.0),
            "width" to (current?.physicalWidth ?: 0),
            "height" to (current?.physicalHeight ?: 0),
            "powerSave" to env.isPowerSaveMode,
            "reducedMotion" to env.isReducedMotion,
            "arrSupported" to decision.arrCapable,
            "appliedStrategy" to decision.appliedStrategy,
            "appliedHz" to decision.appliedHz?.toDouble(),
            "requestedMode" to decision.preference.canonicalToken,
        )
    }

    private fun degradedSystemDecision(
        preference: RefreshRatePreference,
        strategy: String,
        supportedHz: List<Int>,
        arrCapable: Boolean,
        supportsArrWindowApis: Boolean,
    ): RefreshRateDecision {
        return RefreshRateDecision(
            preference = preference,
            preferredDisplayModeId = 0,
            preferredRefreshRate = 0f,
            frameRateBoostOnTouchEnabled = if (supportsArrWindowApis) false else null,
            frameRatePowerSavingsBalanced = if (supportsArrWindowApis) true else null,
            appliedStrategy = strategy,
            appliedHz = null,
            supportedSameResHz = supportedHz,
            arrCapable = arrCapable,
        )
    }

    private fun parseValidHz(numberText: String): Int? {
        val parsed = numberText.toFloatOrNull() ?: return null
        if (!parsed.isFinite()) return null
        val rounded = parsed.roundToInt()
        if (rounded < MIN_VALID_HZ || rounded > MAX_VALID_HZ) {
            return null
        }
        return rounded
    }
}
