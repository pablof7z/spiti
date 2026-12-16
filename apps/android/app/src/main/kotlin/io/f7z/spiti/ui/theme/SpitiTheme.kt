package io.f7z.spiti.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ButtonColors
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import io.f7z.spiti.domain.views.AppearanceSettings
import io.f7z.spiti.domain.views.FontSetting

object SpitiColors {
    val AccentLight = Color(0xFFA8491D)
    val AccentDark = Color(0xFFBC5626)

    val BackgroundLight = Color(0xFFFAFAFA)
    val SurfaceLight = Color(0xFFFFFFFF)
    val SurfaceVariantLight = Color(0xFFF2F2F2)
    val OnSurfaceLight = Color(0xFF171717)
    val OnSurfaceVariantLight = Color(0xFF525252)
    val OutlineLight = Color(0xFFCCCCCC)
    val OutlineVariantLight = Color(0xFFE5E5E5)

    val BackgroundDark = Color(0xFF101010)
    val SurfaceDark = Color(0xFF181818)
    val SurfaceVariantDark = Color(0xFF262626)
    val OnSurfaceDark = Color(0xFFF8F8F8)
    val OnSurfaceVariantDark = Color(0xFFADADAD)
    val OutlineDark = Color(0xFF424242)
    val OutlineVariantDark = Color(0xFF333333)

    val ErrorLight = Color(0xFFB91C1C)
    val ErrorDark = Color(0xFFF87171)
    val SuccessLight = Color(0xFF15803D)
    val SuccessDark = Color(0xFF4ADE80)
    val WarningLight = Color(0xFFB45309)
    val WarningDark = Color(0xFFFBBF24)
}

private val LightColors = lightColorScheme(
    primary = Color(0xFF303030),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE5E5E5),
    onPrimaryContainer = Color(0xFF303030),
    secondary = Color(0xFF424242),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFE5E5E5),
    onSecondaryContainer = SpitiColors.OnSurfaceLight,
    tertiary = Color(0xFF525252),
    onTertiary = Color.White,
    tertiaryContainer = Color(0xFFE5E5E5),
    onTertiaryContainer = SpitiColors.OnSurfaceLight,
    background = SpitiColors.BackgroundLight,
    onBackground = SpitiColors.OnSurfaceLight,
    surface = SpitiColors.SurfaceLight,
    onSurface = SpitiColors.OnSurfaceLight,
    surfaceVariant = SpitiColors.SurfaceVariantLight,
    onSurfaceVariant = SpitiColors.OnSurfaceVariantLight,
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFF8F8F8),
    surfaceContainer = Color(0xFFF2F2F2),
    surfaceContainerHigh = Color(0xFFE5E5E5),
    outline = SpitiColors.OutlineLight,
    outlineVariant = SpitiColors.OutlineVariantLight,
    error = SpitiColors.ErrorLight,
    onError = Color.White,
)

private val DarkColors = darkColorScheme(
    primary = Color(0xFFE5E5E5),
    onPrimary = Color(0xFF171717),
    primaryContainer = Color(0xFF303030),
    onPrimaryContainer = Color(0xFFE5E5E5),
    secondary = Color(0xFFADADAD),
    onSecondary = Color(0xFF171717),
    secondaryContainer = Color(0xFF262626),
    onSecondaryContainer = SpitiColors.OnSurfaceDark,
    tertiary = Color(0xFFBDBDBD),
    onTertiary = SpitiColors.OnSurfaceLight,
    tertiaryContainer = Color(0xFF303030),
    onTertiaryContainer = SpitiColors.OnSurfaceDark,
    background = SpitiColors.BackgroundDark,
    onBackground = SpitiColors.OnSurfaceDark,
    surface = SpitiColors.SurfaceDark,
    onSurface = SpitiColors.OnSurfaceDark,
    surfaceVariant = SpitiColors.SurfaceVariantDark,
    onSurfaceVariant = SpitiColors.OnSurfaceVariantDark,
    surfaceContainerLowest = Color(0xFF0B0B0B),
    surfaceContainerLow = Color(0xFF181818),
    surfaceContainer = Color(0xFF262626),
    surfaceContainerHigh = Color(0xFF424242),
    outline = SpitiColors.OutlineDark,
    outlineVariant = SpitiColors.OutlineVariantDark,
    error = SpitiColors.ErrorDark,
    onError = Color(0xFF450A0A),
)

@Composable
fun spitiPrimaryActionColors(): ButtonColors = ButtonDefaults.buttonColors(
    containerColor = if (MaterialTheme.colorScheme.surface.luminance() < 0.5f) {
        SpitiColors.AccentDark
    } else {
        SpitiColors.AccentLight
    },
    contentColor = Color.White,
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
