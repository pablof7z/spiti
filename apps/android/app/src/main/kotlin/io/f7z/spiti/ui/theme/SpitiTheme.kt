package io.f7z.spiti.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import io.f7z.spiti.domain.views.AppearanceSettings
import io.f7z.spiti.domain.views.FontSetting

/**
 * Spiti+ cobalt-blue accent & high-contrast Material 3 light/dark palette designed for
 * crisp legibility on standard OLED displays as well as the Daylight DC-1 reflective panel.
 */
object SpitiColors {
    val AccentLight = Color(0xFF2563EB)
    val AccentDark = Color(0xFF60A5FA)

    val BackgroundLight = Color(0xFFFAFAFA)
    val SurfaceLight = Color(0xFFFFFFFF)
    val SurfaceVariantLight = Color(0xFFF1F5F9)
    val OnSurfaceLight = Color(0xFF0F172A)
    val OnSurfaceVariantLight = Color(0xFF475569)
    val OutlineLight = Color(0xFFCBD5E1)
    val OutlineVariantLight = Color(0xFFE2E8F0)

    val BackgroundDark = Color(0xFF0B0F17)
    val SurfaceDark = Color(0xFF111827)
    val SurfaceVariantDark = Color(0xFF1E293B)
    val OnSurfaceDark = Color(0xFFF8FAFC)
    val OnSurfaceVariantDark = Color(0xFF94A3B8)
    val OutlineDark = Color(0xFF334155)
    val OutlineVariantDark = Color(0xFF1F2937)

    val ErrorLight = Color(0xFFB91C1C)
    val ErrorDark = Color(0xFFF87171)
    val SuccessLight = Color(0xFF15803D)
    val SuccessDark = Color(0xFF4ADE80)
    val WarningLight = Color(0xFFB45309)
    val WarningDark = Color(0xFFFBBF24)
}

private val LightColors = lightColorScheme(
    primary = SpitiColors.AccentLight,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFDBEAFE),
    onPrimaryContainer = Color(0xFF1E3A8A),
    secondary = Color(0xFF334155),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFE2E8F0),
    onSecondaryContainer = SpitiColors.OnSurfaceLight,
    background = SpitiColors.BackgroundLight,
    onBackground = SpitiColors.OnSurfaceLight,
    surface = SpitiColors.SurfaceLight,
    onSurface = SpitiColors.OnSurfaceLight,
    surfaceVariant = SpitiColors.SurfaceVariantLight,
    onSurfaceVariant = SpitiColors.OnSurfaceVariantLight,
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFF8FAFC),
    surfaceContainer = Color(0xFFF1F5F9),
    surfaceContainerHigh = Color(0xFFE2E8F0),
    outline = SpitiColors.OutlineLight,
    outlineVariant = SpitiColors.OutlineVariantLight,
    error = SpitiColors.ErrorLight,
    onError = Color.White,
)

private val DarkColors = darkColorScheme(
    primary = SpitiColors.AccentDark,
    onPrimary = Color(0xFF0B1F44),
    primaryContainer = Color(0xFF1E3A8A),
    onPrimaryContainer = Color(0xFFDBEAFE),
    secondary = Color(0xFF94A3B8),
    onSecondary = Color(0xFF0F172A),
    secondaryContainer = Color(0xFF1E293B),
    onSecondaryContainer = SpitiColors.OnSurfaceDark,
    background = SpitiColors.BackgroundDark,
    onBackground = SpitiColors.OnSurfaceDark,
    surface = SpitiColors.SurfaceDark,
    onSurface = SpitiColors.OnSurfaceDark,
    surfaceVariant = SpitiColors.SurfaceVariantDark,
    onSurfaceVariant = SpitiColors.OnSurfaceVariantDark,
    surfaceContainerLowest = Color(0xFF090D14),
    surfaceContainerLow = Color(0xFF111827),
    surfaceContainer = Color(0xFF1E293B),
    surfaceContainerHigh = Color(0xFF334155),
    outline = SpitiColors.OutlineDark,
    outlineVariant = SpitiColors.OutlineVariantDark,
    error = SpitiColors.ErrorDark,
    onError = Color(0xFF450A0A),
)

fun FontSetting.toComposeFontFamily(): FontFamily = when (this) {
    FontSetting.Default -> FontFamily.SansSerif
    FontSetting.Serif -> FontFamily.Serif
    FontSetting.Mono -> FontFamily.Monospace
    is FontSetting.Custom -> FontFamily.SansSerif
}

fun buildSpitiTypography(appearance: AppearanceSettings = AppearanceSettings.DEFAULT): Typography {
    val bodyFamily = appearance.bodyFont.toComposeFontFamily()
    val headingFamily = appearance.effectiveHeadingFont.toComposeFontFamily()
    val scale = appearance.fontSize.scaleFactor

    return Typography(
        headlineLarge = TextStyle(
            fontFamily = headingFamily,
            fontWeight = FontWeight.Bold,
            fontSize = (28 * scale).sp,
            lineHeight = (34 * scale).sp,
        ),
        headlineMedium = TextStyle(
            fontFamily = headingFamily,
            fontWeight = FontWeight.SemiBold,
            fontSize = (22 * scale).sp,
            lineHeight = (28 * scale).sp,
        ),
        titleLarge = TextStyle(
            fontFamily = headingFamily,
            fontWeight = FontWeight.SemiBold,
            fontSize = (20 * scale).sp,
            lineHeight = (26 * scale).sp,
        ),
        titleMedium = TextStyle(
            fontFamily = headingFamily,
            fontWeight = FontWeight.SemiBold,
            fontSize = (16 * scale).sp,
            lineHeight = (22 * scale).sp,
        ),
        titleSmall = TextStyle(
            fontFamily = headingFamily,
            fontWeight = FontWeight.Medium,
            fontSize = (14 * scale).sp,
            lineHeight = (20 * scale).sp,
        ),
        bodyLarge = TextStyle(
            fontFamily = bodyFamily,
            fontWeight = FontWeight.Normal,
            fontSize = (16 * scale).sp,
            lineHeight = (24 * scale).sp,
        ),
        bodyMedium = TextStyle(
            fontFamily = bodyFamily,
            fontWeight = FontWeight.Normal,
            fontSize = (14 * scale).sp,
            lineHeight = (20 * scale).sp,
        ),
        bodySmall = TextStyle(
            fontFamily = bodyFamily,
            fontWeight = FontWeight.Normal,
            fontSize = (12 * scale).sp,
            lineHeight = (16 * scale).sp,
        ),
        labelLarge = TextStyle(
            fontFamily = bodyFamily,
            fontWeight = FontWeight.Medium,
            fontSize = (14 * scale).sp,
            lineHeight = (20 * scale).sp,
        ),
        labelMedium = TextStyle(
            fontFamily = bodyFamily,
            fontWeight = FontWeight.Medium,
            fontSize = (12 * scale).sp,
            lineHeight = (16 * scale).sp,
        ),
        labelSmall = TextStyle(
            fontFamily = bodyFamily,
            fontWeight = FontWeight.Medium,
            fontSize = (11 * scale).sp,
            lineHeight = (14 * scale).sp,
        ),
    )
}

@Composable
fun SpitiTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    appearance: AppearanceSettings = AppearanceSettings.DEFAULT,
    content: @Composable () -> Unit,
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        typography = buildSpitiTypography(appearance),
        content = content,
    )
}
