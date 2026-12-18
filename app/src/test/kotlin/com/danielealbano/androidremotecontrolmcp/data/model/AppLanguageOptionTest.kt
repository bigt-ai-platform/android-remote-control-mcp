package com.danielealbano.androidremotecontrolmcp.data.model

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

@DisplayName("AppLanguageOption")
class AppLanguageOptionTest {
    @Test
    fun `the picker options match the Android localeConfig and manifest`() {
        val config =
            DocumentBuilderFactory
                .newInstance()
                .newDocumentBuilder()
                .parse(repoPath("app/src/main/res/xml/locales_config.xml"))
                .documentElement
        val locales =
            config
                .getElementsByTagName("locale")
                .let { nodes -> (0 until nodes.length).map { nodes.item(it) as Element } }
                .map { it.getAttribute("android:name") }
                .toSet()

        assertEquals(AppLanguageOption.entries.mapNotNull { it.languageTag }.toSet(), locales)
        assertTrue(
            repoPath("app/src/main/AndroidManifest.xml")
                .readText()
                .contains("android:localeConfig=\"@xml/locales_config\""),
        )
    }

    @Test
    fun `fromTag recognizes every option and treats null as system default`() {
        assertEquals(AppLanguageOption.SYSTEM_DEFAULT, AppLanguageOption.fromTag(null))
        AppLanguageOption.entries.filter { it.languageTag != null }.forEach { option ->
            assertEquals(option, AppLanguageOption.fromTag(option.languageTag))
            assertEquals(option, AppLanguageOption.fromTag(option.languageTag.orEmpty().uppercase()))
        }
        assertNull(AppLanguageOption.fromTag("xx"))
    }

    private fun repoPath(path: String): File =
        listOf(File(path), File("../$path")).firstOrNull { it.isFile }
            ?: error("$path not found from ${File(".").absolutePath}")
}
