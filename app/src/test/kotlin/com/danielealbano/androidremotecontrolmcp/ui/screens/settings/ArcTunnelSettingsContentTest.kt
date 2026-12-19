package com.danielealbano.androidremotecontrolmcp.ui.screens.settings

import com.danielealbano.androidremotecontrolmcp.services.tunnel.arctunnel.ArcTunnelEnrollmentState
import com.danielealbano.androidremotecontrolmcp.ui.viewmodels.ArcTunnelUrlState
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Test

@DisplayName("ArcTunnelSettingsContent visibility rules")
class ArcTunnelSettingsContentTest {
    private val ready =
        ArcTunnelSettingsState(
            tunnelEnabled = true,
            enabled = true,
            ctCheckEnabled = true,
            statusCheckEnabled = true,
            baseAddress = "arc-tunnel.io",
            baseAddressValid = true,
            url = ArcTunnelUrlState.NotEnrolled,
            enrollmentState = ArcTunnelEnrollmentState.Idle,
        )

    private fun dialogVisible(
        enrollmentRequested: Boolean = true,
        tunnelEnabled: Boolean = true,
        url: ArcTunnelUrlState = ArcTunnelUrlState.NotEnrolled,
        enrollmentState: ArcTunnelEnrollmentState = ArcTunnelEnrollmentState.Idle,
        enabled: Boolean = true,
    ): Boolean =
        arcTunnelEnrollDialogVisible(
            enrollmentRequested = enrollmentRequested,
            tunnelEnabled = tunnelEnabled,
            url = url,
            enrollmentState = enrollmentState,
            enabled = enabled,
        )

    @Test
    fun `dialog needs request tunnel on not enrolled idle and server stopped`() {
        assertTrue(dialogVisible())
        assertFalse(dialogVisible(enrollmentRequested = false))
        assertFalse(dialogVisible(tunnelEnabled = false))
    }

    @Test
    fun `no dialog while loading`() {
        assertFalse(dialogVisible(url = ArcTunnelUrlState.Loading))
    }

    @Test
    fun `no dialog when enrolled`() {
        assertFalse(dialogVisible(url = ArcTunnelUrlState.Enrolled(URL)))
    }

    @Test
    fun `no dialog while enrolling`() {
        assertFalse(dialogVisible(enrollmentState = ArcTunnelEnrollmentState.Enrolling))
    }

    @Test
    fun `dialog allowed after a failure when still requested`() {
        assertTrue(dialogVisible(enrollmentState = ArcTunnelEnrollmentState.Failed("x")))
    }

    @Test
    fun `no dialog while the server runs`() {
        assertFalse(dialogVisible(enabled = false))
    }

    @Test
    fun `set up button shows when enabled not enrolled and idle`() {
        assertTrue(arcTunnelSetUpVisible(ready))
    }

    @Test
    fun `set up button hides while loading enrolled enrolling or failed`() {
        listOf(
            ready.copy(url = ArcTunnelUrlState.Loading),
            ready.copy(url = ArcTunnelUrlState.Enrolled(URL)),
            ready.copy(enrollmentState = ArcTunnelEnrollmentState.Enrolling),
            ready.copy(enrollmentState = ArcTunnelEnrollmentState.Failed("x")),
        ).forEach { assertFalse(arcTunnelSetUpVisible(it), it.toString()) }
    }

    @Test
    fun `the status link and setting show for the public service only`() {
        assertTrue(arcTunnelIsPublicService("arc-tunnel.io"))
        assertTrue(arcTunnelIsPublicService(" arc-tunnel.io "))
        assertFalse(arcTunnelIsPublicService("tunnel.example.org"))
        assertFalse(arcTunnelIsPublicService("sub.arc-tunnel.io"))
        assertFalse(arcTunnelIsPublicService(""))
    }

    private companion object {
        const val URL = "https://abcdefghij.d.arc-tunnel.io"
    }
}
