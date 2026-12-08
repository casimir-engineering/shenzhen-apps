package app.shenzhen.friends.plugin

import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.GenericFontFamily
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import java.util.Locale

/**
 * How Friends looks in an app: the panel (a WebView, as CSS variables, apps/3d/src/friends/theme.css) and the native
 * sheets read the same values. [FriendsTheme.fromMaterial] takes them from the app's Material theme; [shenzhen] is
 * Shenzhen 3D's look. Pass a new one when the app's theme changes (dark mode, dynamic colour): the panel follows at once.
 */
@Immutable
data class FriendsTheme(
    val dark: Boolean,
    val colors: FriendsColors,
    val type: FriendsType = FriendsType(),
    val shapes: FriendsShapes = FriendsShapes(),
    val layout: FriendsLayout = FriendsLayout(),
    /** CSS appended after the tokens (for example an @font-face for a font of the app's): rarely needed. */
    val extraCss: String = "",
) {
    companion object {
        /** Shenzhen 3D's look: its palette, type, corners and compact layout. */
        fun shenzhen(dark: Boolean) = FriendsTheme(dark, if (dark) FriendsColors.ShenzhenDark else FriendsColors.ShenzhenLight)

        /**
         * The app's Material 3 theme: surfaces, text and outline colours, [accent] for Friends' own colour (the app's
         * primary unless given), body text size (following the system's font size), corners, and the touch layout.
         */
        @Composable
        fun fromMaterial(
            colorScheme: ColorScheme = MaterialTheme.colorScheme,
            typography: Typography = MaterialTheme.typography,
            shapes: Shapes = MaterialTheme.shapes,
            accent: Color = colorScheme.primary,
            onAccent: Color = colorScheme.onPrimary,
            density: FriendsDensity = FriendsDensity.Comfortable,
            dark: Boolean = colorScheme.surface.luminance() < 0.5f,
        ): FriendsTheme {
            val d = LocalDensity.current
            val body = typography.bodyMedium
            val size = (if (body.fontSize.isSp) body.fontSize.value else 14f) * d.fontScale
            return FriendsTheme(
                dark = dark,
                colors = FriendsColors(
                    bench = colorScheme.surfaceContainer,
                    surface = colorScheme.surface,
                    raised = colorScheme.surfaceContainerHigh,
                    inset = colorScheme.surfaceContainerHighest,
                    line = colorScheme.outlineVariant,
                    lineStrong = colorScheme.outline.copy(alpha = 0.7f),
                    ink = colorScheme.onSurface,
                    secondary = colorScheme.onSurfaceVariant,
                    muted = colorScheme.onSurfaceVariant.copy(alpha = 0.72f),
                    accent = accent,
                    accentWash = accent.copy(alpha = 0.12f),
                    accentInk = onAccent,
                    error = colorScheme.error,
                ),
                type = FriendsType(fontFamily = cssFamily(body.fontFamily), fontSize = size.dp),
                shapes = FriendsShapes(
                    xs = shapes.extraSmall.dp(d), s = shapes.small.dp(d), m = shapes.medium.dp(d),
                    l = shapes.large.dp(d), xl = shapes.extraLarge.dp(d), bubble = shapes.large.dp(d),
                ),
                layout = FriendsLayout(density = density, elevation = false),
            )
        }

        private fun CornerBasedShape.dp(density: Density): Dp {
            val px = topStart.toPx(Size(1000f, 1000f), density)
            return (px / density.density).dp
        }

        private fun cssFamily(family: FontFamily?): String = when ((family as? GenericFontFamily)?.name) {
            "serif" -> "serif"
            "monospace" -> "monospace"
            "cursive" -> "cursive"
            // The system's sans-serif (Roboto, or the phone maker's) for the default and any font the page can't load.
            else -> "sans-serif"
        }
    }

    /** The tokens as CSS, for the panel's page. */
    fun css(): String {
        val c = colors
        val t = LinkedHashMap<String, String>()
        t["bench"] = c.bench.css(); t["surface"] = c.surface.css(); t["raised"] = c.raised.css(); t["inset"] = c.inset.css()
        t["line"] = c.line.css(); t["line-strong"] = c.lineStrong.css()
        t["ink"] = c.ink.css(); t["secondary"] = c.secondary.css(); t["muted"] = c.muted.css()
        t["accent"] = c.accent.css(); t["accent-wash"] = c.accentWash.css(); t["accent-ink"] = c.accentInk.css()
        t["error"] = c.error.css(); t["on-color"] = c.onColor.css()
        t["route-lan"] = c.routeLan.css(); t["route-p2p-wifi"] = c.routeP2pWifi.css(); t["route-internet"] = c.routeInternet.css()
        t["route-bluetooth"] = c.routeBluetooth.css(); t["route-relay"] = c.routeRelay.css()
        c.bubbleIn?.let { t["bubble-in"] = it.css() }
        c.bubbleOut?.let { t["bubble-out"] = it.css() }
        c.bubbleOutInk?.let { t["bubble-out-ink"] = it.css() }
        t["header-bg"] = c.headerBackground.css()
        c.headerLine?.let { t["header-line"] = it.css() }
        if (!layout.elevation) for (s in listOf("panel", "menu", "popover", "float")) t["shadow-$s"] = "none"
        t["font"] = type.fontFamily
        t["font-mono"] = type.monoFamily
        type.fontSize?.let { t["font-size"] = it.css() }
        val scale = type.fontScale ?: type.fontSize?.let { it.value / 14f }
        scale?.let { t["font-scale"] = num(it) }
        t["radius-xs"] = shapes.xs.css(); t["radius-s"] = shapes.s.css(); t["radius-m"] = shapes.m.css()
        t["radius-l"] = shapes.l.css(); t["radius-xl"] = shapes.xl.css(); t["radius-pill"] = shapes.pill.css()
        t["avatar-radius"] = when (shapes.avatar) {
            FriendsAvatarShape.Circle -> "50%"
            FriendsAvatarShape.Rounded -> shapes.m.css()
            FriendsAvatarShape.Square -> "0"
        }
        shapes.bubble?.let { t["bubble-radius"] = it.css() }
        layout.rowHeight?.let { t["row-height"] = it.css() }
        layout.rowPadding?.let { t["row-padding"] = it.css() }
        layout.headerHeight?.let { t["header-height"] = it.css() }
        layout.controlHeight?.let { t["control-height"] = it.css() }
        layout.fieldHeight?.let { t["field-height"] = it.css() }
        val body = t.entries.joinToString(";") { "--szf-${it.key}:${it.value}" }
        return ":root{$body}" + extraCss
    }

    /** The attributes `<html>` carries: the light defaults and the density's sizes. */
    internal val htmlAttributes: Map<String, String?>
        get() = mapOf(
            "data-theme" to (if (dark) null else "light"),
            "data-szf-density" to (if (layout.density == FriendsDensity.Comfortable) "comfortable" else null),
        )
}

/** Friends' colours. [ShenzhenDark] and [ShenzhenLight] are Shenzhen 3D's (theme.css's defaults). */
@Immutable
data class FriendsColors(
    /** Behind a dialog, around the panel. */
    val bench: Color,
    /** The panel. */
    val surface: Color,
    /** Cards, a friend's messages, menus, a pressed row. */
    val raised: Color,
    /** Fields, the footer, notices. */
    val inset: Color,
    val line: Color,
    val lineStrong: Color,
    /** Text. */
    val ink: Color,
    /** Subtitles. */
    val secondary: Color,
    /** Times, notes, placeholders. */
    val muted: Color,
    /** Friends' own colour: primary buttons, links, unread, selection, reachable rings. */
    val accent: Color,
    /** Behind accent text: the selected tab, your messages, chips. */
    val accentWash: Color,
    /** Text on the accent. */
    val accentInk: Color,
    val error: Color,
    /** Initials on an avatar's colour, route icons on their colour. */
    val onColor: Color = Color.White,
    /** A friend's messages; null: [raised]. */
    val bubbleIn: Color? = null,
    /** Your messages; null: [accentWash]. */
    val bubbleOut: Color? = null,
    /** Text in your messages; null: [ink]. */
    val bubbleOutInk: Color? = null,
    /** The native sheets (Send to a friend, choose friends); null: [surface]. */
    val sheet: Color? = null,
    /** Behind a page's header (back, title). */
    val headerBackground: Color = Color.Transparent,
    /** Under a page's header; null: [line]. */
    val headerLine: Color? = null,
    val routeLan: Color = Color(0xFF22A35A),
    val routeP2pWifi: Color = Color(0xFF0EA5B0),
    val routeInternet: Color = Color(0xFF8B5CF6),
    val routeBluetooth: Color = Color(0xFFF59E0B),
    val routeRelay: Color = Color(0xFF3983F7),
) {
    companion object {
        val ShenzhenDark = FriendsColors(
            bench = Color(0xFF151C20), surface = Color(0xFF192226), raised = Color(0xFF202B30), inset = Color(0xFF11191D),
            line = Color(173, 201, 207).copy(alpha = 0.12f), lineStrong = Color(173, 201, 207).copy(alpha = 0.22f),
            ink = Color(0xFFEDF2F3), secondary = Color(0xFFA8BABF), muted = Color(0xFF718990),
            accent = Color(0xFF74DFB7), accentWash = Color(109, 221, 176).copy(alpha = 0.09f), accentInk = Color(0xFF102B22),
            error = Color(0xFFFFB2A3),
        )
        val ShenzhenLight = FriendsColors(
            bench = Color(0xFFF3F6F6), surface = Color(0xFFF7F9F9), raised = Color.White, inset = Color(0xFFE8EEEE),
            line = Color(32, 64, 76).copy(alpha = 0.12f), lineStrong = Color(32, 64, 76).copy(alpha = 0.22f),
            ink = Color(0xFF1A3039), secondary = Color(0xFF4F6871), muted = Color(0xFF6B8189),
            accent = Color(0xFF197655), accentWash = Color(32, 136, 97).copy(alpha = 0.08f), accentInk = Color.White,
            error = Color(0xFFA63221),
        )
    }
}

/** Friends' type: a CSS font family, the body text size, and a factor for every other size. */
@Immutable
data class FriendsType(
    /** A CSS font-family list; the WebView can use the system's fonts (sans-serif, serif, monospace). */
    val fontFamily: String = "-apple-system, BlinkMacSystemFont, \"Segoe UI\", sans-serif",
    val monoFamily: String = "\"IBM Plex Mono\", \"SFMono-Regular\", Consolas, monospace",
    /** The panel's body text; null: 12.5 dp, 14 dp on phones. */
    val fontSize: Dp? = null,
    /** Subtitles, times and badges grow by this; null: [fontSize] / 14 dp (1 without a [fontSize]). */
    val fontScale: Float? = null,
)

/** Friends' corners. */
@Immutable
data class FriendsShapes(
    /** Tags, mentions, thumbnails. */
    val xs: Dp = 4.dp,
    /** Buttons, fields, tabs. */
    val s: Dp = 6.dp,
    /** Rows, menus, cards, the message field. */
    val m: Dp = 8.dp,
    /** Files in a conversation, dialogs, the native sheets' buttons. */
    val l: Dp = 10.dp,
    /** The dropdown; the native sheets' top corners. */
    val xl: Dp = 12.dp,
    /** Pills, round buttons, badges: a large value keeps them round. */
    val pill: Dp = 999.dp,
    val avatar: FriendsAvatarShape = FriendsAvatarShape.Circle,
    /** Message bubbles; null: [xl]. */
    val bubble: Dp? = null,
)

enum class FriendsAvatarShape { Circle, Rounded, Square }

/** Compact: Shenzhen 3D's desktop sizes. Comfortable: taller rows, headers and controls, for touch. */
enum class FriendsDensity { Compact, Comfortable }

/** Friends' layout sizes; null keeps the density's. */
@Immutable
data class FriendsLayout(
    val density: FriendsDensity = FriendsDensity.Compact,
    /** A list row's least height. */
    val rowHeight: Dp? = null,
    /** Inside a list row. */
    val rowPadding: Dp? = null,
    /** A page's header (back, title). */
    val headerHeight: Dp? = null,
    /** Buttons and tabs. */
    val controlHeight: Dp? = null,
    /** Search and text fields. */
    val fieldHeight: Dp? = null,
    /** Shadows under menus, popovers and floating buttons; false for a flat app. */
    val elevation: Boolean = true,
)

internal fun Color.css(): String {
    val r = Math.round(red * 255); val g = Math.round(green * 255); val b = Math.round(blue * 255)
    return if (alpha >= 0.999f) String.format(Locale.ROOT, "#%02x%02x%02x", r, g, b)
    else String.format(Locale.ROOT, "rgba(%d,%d,%d,%s)", r, g, b, num(alpha))
}

internal fun Dp.css(): String = num(value) + "px"

private fun num(v: Float): String {
    val s = String.format(Locale.ROOT, "%.3f", v).trimEnd('0').trimEnd('.')
    return if (s.isEmpty() || s == "-0") "0" else s
}
