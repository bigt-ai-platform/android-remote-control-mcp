package com.danielealbano.androidremotecontrolmcp.ui.viewmodels

import com.danielealbano.androidremotecontrolmcp.services.language.AppLanguageManager
import io.mockk.Runs
import io.mockk.every
import io.mockk.just
import io.mockk.mockk
import io.mockk.verify
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Test

@DisplayName("LanguageSettingsViewModel")
class LanguageSettingsViewModelTest {
    private val appLanguageManager = mockk<AppLanguageManager>()

    @Test
    fun `shows the current language and applies a new one`() {
        every { appLanguageManager.currentLanguageTag() } returns "it"
        every { appLanguageManager.setLanguage("fr-CA") } just Runs
        val viewModel = LanguageSettingsViewModel(appLanguageManager)

        assertEquals("it", viewModel.selectedLanguageTag.value)

        viewModel.selectLanguage("fr-CA")

        verify(exactly = 1) { appLanguageManager.setLanguage("fr-CA") }
        assertEquals("fr-CA", viewModel.selectedLanguageTag.value)
    }

    @Test
    fun `selecting the current language does not apply it again`() {
        every { appLanguageManager.currentLanguageTag() } returns "de"
        val viewModel = LanguageSettingsViewModel(appLanguageManager)

        viewModel.selectLanguage("de")

        verify(exactly = 0) { appLanguageManager.setLanguage(any()) }
        assertEquals("de", viewModel.selectedLanguageTag.value)
    }

    @Test
    fun `system default clears the per-app language`() {
        every { appLanguageManager.currentLanguageTag() } returns "ja"
        every { appLanguageManager.setLanguage(null) } just Runs
        val viewModel = LanguageSettingsViewModel(appLanguageManager)

        viewModel.selectLanguage(null)

        verify(exactly = 1) { appLanguageManager.setLanguage(null) }
        assertNull(viewModel.selectedLanguageTag.value)
    }
}
