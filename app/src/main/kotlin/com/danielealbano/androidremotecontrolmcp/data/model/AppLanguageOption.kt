package com.danielealbano.androidremotecontrolmcp.data.model

import androidx.annotation.StringRes
import com.danielealbano.androidremotecontrolmcp.R

/**
 * A choice in Settings, Language: one of the languages the app is translated into, or [SYSTEM_DEFAULT],
 * which makes the app follow the system languages.
 */
enum class AppLanguageOption(
    val languageTag: String?,
    @StringRes val labelRes: Int,
) {
    SYSTEM_DEFAULT(null, R.string.settings_language_system_default),
    ARABIC("ar", R.string.language_name_ar),
    BENGALI("bn", R.string.language_name_bn),
    GERMAN("de", R.string.language_name_de),
    ENGLISH("en", R.string.language_name_en),
    SPANISH("es", R.string.language_name_es),
    SPANISH_LATIN_AMERICA("es-419", R.string.language_name_es_419),
    FRENCH("fr", R.string.language_name_fr),
    FRENCH_CANADA("fr-CA", R.string.language_name_fr_CA),
    HINDI("hi", R.string.language_name_hi),
    INDONESIAN("id", R.string.language_name_id),
    ITALIAN("it", R.string.language_name_it),
    JAPANESE("ja", R.string.language_name_ja),
    KOREAN("ko", R.string.language_name_ko),
    MARATHI("mr", R.string.language_name_mr),
    MALAY("ms", R.string.language_name_ms),
    PORTUGUESE("pt", R.string.language_name_pt),
    PORTUGUESE_BRAZIL("pt-BR", R.string.language_name_pt_BR),
    RUSSIAN("ru", R.string.language_name_ru),
    TAMIL("ta", R.string.language_name_ta),
    TELUGU("te", R.string.language_name_te),
    CHINESE_SIMPLIFIED("zh-CN", R.string.language_name_zh_CN),
    CHINESE_TRADITIONAL("zh-TW", R.string.language_name_zh_TW),
    CHINESE_HONG_KONG("zh-HK", R.string.language_name_zh_HK),
    ;

    companion object {
        /** The option for [languageTag], or null when it is not one the picker offers. */
        fun fromTag(languageTag: String?): AppLanguageOption? =
            if (languageTag == null) {
                SYSTEM_DEFAULT
            } else {
                entries.firstOrNull { it.languageTag.equals(languageTag, ignoreCase = true) }
            }
    }
}
