package com.costorah.phone

import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.costorah.phone.ui.KillSwitchCard
import com.costorah.phone.ui.STOP_ALL_QUESTION
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class KillSwitchTest {
    @get:Rule
    val compose = createComposeRule()
    private var stops = 0
    private var resumes = 0

    private fun show(on: Boolean) = compose.setContent {
        KillSwitchCard(on = on, busy = false, onStop = { stops++ }, onResume = { resumes++ })
    }

    @Test
    fun stoppingAsksFirst() {
        show(on = false)
        compose.onNodeWithText("Stop all agents now").performClick()
        compose.onNodeWithText(STOP_ALL_QUESTION).assertExists()
        assertEquals(0, stops)
        compose.onNodeWithText("OK").performClick()
        compose.onNodeWithText(STOP_ALL_QUESTION).assertDoesNotExist()
        assertEquals(1, stops)
    }

    @Test
    fun cancellingStopsNothing() {
        show(on = false)
        compose.onNodeWithText("Stop all agents now").performClick()
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText(STOP_ALL_QUESTION).assertDoesNotExist()
        assertEquals(0, stops)
    }

    @Test
    fun turningAgentsBackOnIsNotAskedTwice() {
        show(on = true)
        compose.onNodeWithText("Let agents run again").performClick()
        compose.onNodeWithText(STOP_ALL_QUESTION).assertDoesNotExist()
        assertEquals(1, resumes)
    }
}
