package com.danielealbano.androidremotecontrolmcp

import com.danielealbano.androidremotecontrolmcp.testutil.RegionalGlossary
import com.danielealbano.androidremotecontrolmcp.testutil.TranslationChecks
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Test
import java.io.File

/**
 * Guards that every translation of the app loads correctly, reading the string files of every language at once
 * with [TranslationChecks]: what the checks catch is proven by `TranslationChecksTest`.
 */
@DisplayName("Translations")
class TranslationsTest {
    @Test
    fun `every translation covers its source, keeps its specifiers and escapes apostrophes and quotes`() {
        val source = TranslationChecks.parse(File(resDir(), "values/strings.xml"))
        val problems =
            localeDirs().flatMap { dir ->
                TranslationChecks.problems(
                    source = source,
                    language = dir.name,
                    translation = TranslationChecks.parse(File(dir, "strings.xml")),
                    overrideOnly = dir.name in OVERRIDE_ONLY_LANGUAGES,
                )
            }

        assertEquals(emptyList<String>(), problems)
    }

    @Test
    fun `the app ships exactly the agreed languages`() {
        assertEquals(SHIPPED_LANGUAGES + OVERRIDE_ONLY_LANGUAGES, localeDirs().map { it.name }.toSet())
    }

    @Test
    fun `a regional language never shows a word its glossary replaces`() {
        val left =
            REGIONAL_PARENTS.flatMap { (regional, parent) ->
                val words = RegionalGlossary.replacedWords(glossaryFile(regional).readText())
                val overrideFile = File(resDir(), "$regional/strings.xml")
                val override = if (overrideFile.isFile) TranslationChecks.parse(overrideFile) else emptyMap()
                val parentStrings = TranslationChecks.parse(File(resDir(), "$parent/strings.xml"))
                RegionalGlossary
                    .wordsLeft(parentStrings, override, words)
                    .map { "$regional: $it" }
            }

        assertEquals(emptyList<String>(), left)
    }

    @Test
    fun `every language has a glossary, and the full translations translate the same terms`() {
        val terms =
            (SHIPPED_LANGUAGES + OVERRIDE_ONLY_LANGUAGES).associateWith { folder ->
                val file = glossaryFile(folder)
                assertTrue(file.isFile, "${file.path} is missing")
                RegionalGlossary.rows(file.readText()).drop(1).map { it.first() }
            }

        assertTrue(terms.values.none { it.isEmpty() }, "an empty glossary")
        assertEquals(1, SHIPPED_LANGUAGES.map { terms.getValue(it) }.distinct().size)
    }

    private fun localeDirs(): List<File> =
        resDir()
            .listFiles { dir -> dir.isDirectory && dir.name.startsWith("values-") && File(dir, "strings.xml").isFile }
            .orEmpty()
            .sortedBy { it.name }

    // translations/glossary/<code>.csv, the code being the folder's language tag (values-b+es+419 is es-419)
    private fun glossaryFile(folder: String): File {
        // Android's legacy "in" folder is Indonesian, whose language and glossary code is "id".
        val code =
            folder
                .removePrefix("values-")
                .removePrefix("b+")
                .replace('+', '-')
                .replace("-r", "-")
                .let { if (it == "in") "id" else it }
        val dir =
            listOf(File("../translations/glossary"), File("translations/glossary")).firstOrNull { it.isDirectory }
                ?: fail("translations/glossary not found from ${File(".").absolutePath}")
        return File(dir, "$code.csv")
    }

    private fun resDir(): File =
        listOf(File("src/main/res"), File("app/src/main/res")).firstOrNull { it.isDirectory }
            ?: fail("src/main/res not found from ${File(".").absolutePath}")

    private companion object {
        /**
         * The languages the app is fully translated into: other variants fall back to these through Android's own
         * fallback, string by string.
         */
        val SHIPPED_LANGUAGES =
            setOf(
                "values-ar",
                "values-it",
                "values-fr",
                "values-de",
                "values-es",
                "values-b+es+419",
                "values-pt",
                "values-pt-rBR",
                "values-zh-rCN",
                "values-zh-rTW",
                "values-ko",
                "values-ru",
                "values-ja",
                "values-hi",
                "values-in",
                "values-ta",
                "values-ms",
                "values-bn",
                "values-mr",
                "values-te",
            )

        /**
         * Languages that only override the strings whose words differ from their parent language, which gives them
         * the rest: Canadian French over French, Hong Kong Chinese over Traditional Chinese of Taiwan.
         */
        val OVERRIDE_ONLY_LANGUAGES = setOf("values-fr-rCA", "values-zh-rHK")

        /** Each language of [OVERRIDE_ONLY_LANGUAGES] with the language that gives it every other string. */
        val REGIONAL_PARENTS = mapOf("values-fr-rCA" to "values-fr", "values-zh-rHK" to "values-zh-rTW")
    }
}
