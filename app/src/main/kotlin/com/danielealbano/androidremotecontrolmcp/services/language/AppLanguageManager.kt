package com.danielealbano.androidremotecontrolmcp.services.language

import android.app.LocaleManager
import android.content.Context
import android.os.LocaleList
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/** Reads and changes the app's per-app language through the Android 13+ LocaleManager. */
interface AppLanguageManager {
    /** The language tag explicitly selected for the app, or null when the app follows the system languages. */
    fun currentLanguageTag(): String?

    /** Sets the app's language; null clears the per-app choice so the app follows the system languages. */
    fun setLanguage(languageTag: String?)
}

@Singleton
class AppLanguageManagerImpl
    @Inject
    constructor(
        @param:ApplicationContext private val context: Context,
    ) : AppLanguageManager {
        private val localeManager: LocaleManager
            get() = context.getSystemService(LocaleManager::class.java)

        override fun currentLanguageTag(): String? {
            val locales = localeManager.applicationLocales
            return if (locales.isEmpty) null else locales[0].toLanguageTag()
        }

        override fun setLanguage(languageTag: String?) {
            localeManager.applicationLocales =
                if (languageTag == null) {
                    LocaleList.getEmptyLocaleList()
                } else {
                    LocaleList.forLanguageTags(languageTag)
                }
        }
    }
