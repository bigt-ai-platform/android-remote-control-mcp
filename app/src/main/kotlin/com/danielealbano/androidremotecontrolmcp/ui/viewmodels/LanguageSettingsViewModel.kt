package com.danielealbano.androidremotecontrolmcp.ui.viewmodels

import androidx.lifecycle.ViewModel
import com.danielealbano.androidremotecontrolmcp.services.language.AppLanguageManager
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import javax.inject.Inject

@HiltViewModel
class LanguageSettingsViewModel
    @Inject
    constructor(
        private val appLanguageManager: AppLanguageManager,
    ) : ViewModel() {
        private val _selectedLanguageTag = MutableStateFlow(appLanguageManager.currentLanguageTag())
        val selectedLanguageTag: StateFlow<String?> = _selectedLanguageTag.asStateFlow()

        /** Sets the app language to [languageTag], or back to the system languages when it is null. */
        fun selectLanguage(languageTag: String?) {
            if (languageTag == _selectedLanguageTag.value) return
            appLanguageManager.setLanguage(languageTag)
            _selectedLanguageTag.value = languageTag
        }
    }
