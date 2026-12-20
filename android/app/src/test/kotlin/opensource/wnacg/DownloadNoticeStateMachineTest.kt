package opensource.wnacg

import opensource.wnacg.DownloadNoticeStateMachine.State
import opensource.wnacg.DownloadNoticeStateMachine.StopAction
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DownloadNoticeStateMachineTest {
    @Test
    fun stopBeforeForeground_onlyStops() {
        val machine = DownloadNoticeStateMachine()
        assertEquals(StopAction.STOP_ONLY, machine.onStopRequested())
        assertEquals(State.IDLE, machine.state)
    }

    @Test
    fun quickStartThenStop_removesNotificationAfterForeground() {
        val machine = DownloadNoticeStateMachine()
        machine.onForegroundEntered()
        assertEquals(State.FOREGROUND, machine.state)
        assertEquals(StopAction.REMOVE_AND_STOP, machine.onStopRequested())
        assertEquals(State.IDLE, machine.state)
    }

    @Test
    fun repeatedStartAndStop_areIdempotent() {
        val machine = DownloadNoticeStateMachine()
        machine.onForegroundEntered()
        machine.onForegroundEntered()
        assertEquals(State.FOREGROUND, machine.state)
        assertEquals(StopAction.REMOVE_AND_STOP, machine.onStopRequested())
        assertEquals(StopAction.STOP_ONLY, machine.onStopRequested())
    }

    @Test
    fun startStopStart_reentersForeground() {
        val machine = DownloadNoticeStateMachine()
        machine.onForegroundEntered()
        machine.onStopRequested()
        machine.onForegroundEntered()
        assertEquals(StopAction.REMOVE_AND_STOP, machine.onStopRequested())
    }

    @Test
    fun foregroundFailure_doesNotRemoveOnStop() {
        val machine = DownloadNoticeStateMachine()
        machine.onForegroundFailed()
        assertEquals(StopAction.STOP_ONLY, machine.onStopRequested())
    }

    @Test
    fun timeoutAndDestroy_cleanUpOnce() {
        val machine = DownloadNoticeStateMachine()
        machine.onForegroundEntered()
        assertTrue(machine.onTerminated())
        assertFalse(machine.onTerminated())
        assertEquals(StopAction.STOP_ONLY, machine.onStopRequested())
    }
}
