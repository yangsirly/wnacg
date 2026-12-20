package opensource.wnacg

/**
 * Pure Kotlin bookkeeping for [DownloadNoticeService] (no android.* imports so it
 * can be unit tested offline without Gradle instrumentation).
 *
 * Start and stop requests are delivered to the service as ordered start commands
 * (stop uses [DownloadNoticeService.ACTION_STOP] instead of `stopService`), so a
 * start command issued through `startForegroundService` is always handled, and
 * `startForeground` attempted, before a later stop command is handled.
 */
internal class DownloadNoticeStateMachine {
    enum class State { IDLE, FOREGROUND }

    enum class StopAction {
        /** Not in foreground: only stop this start id. */
        STOP_ONLY,

        /** In foreground: remove the notification, then stop this start id. */
        REMOVE_AND_STOP,
    }

    var state: State = State.IDLE
        private set

    /**
     * Every start command attempts `startForeground` (repeated starts must still
     * fulfil the obligation of each `startForegroundService` call), then reports
     * the outcome here.
     */
    fun onForegroundEntered() {
        state = State.FOREGROUND
    }

    fun onForegroundFailed() {
        state = State.IDLE
    }

    fun onStopRequested(): StopAction {
        val action = if (state == State.FOREGROUND) {
            StopAction.REMOVE_AND_STOP
        } else {
            StopAction.STOP_ONLY
        }
        state = State.IDLE
        return action
    }

    /** Timeout, task removal or destroy. Returns whether the notification must be removed. */
    fun onTerminated(): Boolean {
        val wasForeground = state == State.FOREGROUND
        state = State.IDLE
        return wasForeground
    }
}
