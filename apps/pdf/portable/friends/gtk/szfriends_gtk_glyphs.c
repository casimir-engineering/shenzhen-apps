/* The views' vector glyphs (szfriends_gtk_glyphs.h): mac/SZFriendsIcons.m's paths, stroked with GskPath. */

#include "gtk/szfriends_gtk_glyphs.h"

#include <math.h>

#define SZFRIENDS_GTK_TYPE_GLYPH (szfriends_gtk_glyph_get_type())
G_DECLARE_FINAL_TYPE(SZFriendsGtkGlyph, szfriends_gtk_glyph, SZFRIENDS_GTK, GLYPH, GtkWidget)

struct _SZFriendsGtkGlyph {
    GtkWidget parent;
    SZFriendsGtkGlyphKind kind;
    int size;
    gboolean shield; /* a VPN shield at the lower right, knocked out of the icon */
    GdkRGBA drawn;   /* the colour the last snapshot stroked with */
};

G_DEFINE_FINAL_TYPE(SZFriendsGtkGlyph, szfriends_gtk_glyph, GTK_TYPE_WIDGET)

/* An arc around (cx, cy) from `from` to `to` degrees, y down as in the mockups' SVGs: a growing angle turns
 * clockwise on screen, which is SVG's positive sweep. */
static void arc(GskPathBuilder *builder, float cx, float cy, float r, float from, float to) {
    double a = from * G_PI / 180, b = to * G_PI / 180;
    gsk_path_builder_move_to(builder, cx + r * (float)cos(a), cy + r * (float)sin(a));
    gsk_path_builder_svg_arc_to(builder, r, r, 0, fabsf(to - from) > 180, to > from, cx + r * (float)cos(b),
                                cy + r * (float)sin(b));
}

static void line(GskPathBuilder *builder, float x1, float y1, float x2, float y2) {
    gsk_path_builder_move_to(builder, x1, y1);
    gsk_path_builder_line_to(builder, x2, y2);
}

static void circle(GskPathBuilder *builder, float cx, float cy, float r) {
    gsk_path_builder_add_circle(builder, &GRAPHENE_POINT_INIT(cx, cy), r);
}

static void rounded(GskPathBuilder *builder, float x, float y, float width, float height, float radius) {
    GskRoundedRect rect;
    gsk_rounded_rect_init_from_rect(&rect, &GRAPHENE_RECT_INIT(x, y, width, height), radius);
    gsk_path_builder_add_rounded_rect(builder, &rect);
}

SZFriendsGtkGlyphKind szfriends_gtk_route_glyph(SZFriendsGtkRouteKind kind, SZFriendsGtkRouteMethod method) {
    if (kind == SZFRIENDS_GTK_ROUTE_OFFLINE) return SZFRIENDS_GTK_GLYPH_ROUTE_OFFLINE;
    if (kind == SZFRIENDS_GTK_ROUTE_CONNECTING) return SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET;
    if (kind != SZFRIENDS_GTK_ROUTE_LOCAL && kind != SZFRIENDS_GTK_ROUTE_ONLINE) return SZFRIENDS_GTK_GLYPH_NONE;
    switch (method) {
    case SZFRIENDS_GTK_METHOD_LAN: return SZFRIENDS_GTK_GLYPH_ROUTE_LAN;
    case SZFRIENDS_GTK_METHOD_P2P_WIFI: return SZFRIENDS_GTK_GLYPH_ROUTE_P2P_WIFI;
    case SZFRIENDS_GTK_METHOD_BLUETOOTH: return SZFRIENDS_GTK_GLYPH_ROUTE_BLUETOOTH;
    case SZFRIENDS_GTK_METHOD_INTERNET: return SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET;
    case SZFRIENDS_GTK_METHOD_RELAY: return SZFRIENDS_GTK_GLYPH_ROUTE_RELAY;
    case SZFRIENDS_GTK_METHOD_UNSET: break;
    }
    return kind == SZFRIENDS_GTK_ROUTE_LOCAL ? SZFRIENDS_GTK_GLYPH_ROUTE_LAN : SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET;
}

/* PROTOCOL.md found: the route glyph of each method seeing the person now (those this view draws, up to three, in
 * the helper's order), none without the helper's words for them. */
guint szfriends_gtk_found_glyphs(const SZFriendsGtkFound *found, SZFriendsGtkGlyphKind kinds[3]) {
    static const struct { const char *name; SZFriendsGtkRouteMethod method; } methods[] = {
        {"lan", SZFRIENDS_GTK_METHOD_LAN}, {"p2p_wifi", SZFRIENDS_GTK_METHOD_P2P_WIFI},
        {"bluetooth", SZFRIENDS_GTK_METHOD_BLUETOOTH}};
    guint count = 0;
    if (!found || !found->label || !*found->label) return 0;
    for (char **m = found->methods; m && *m && count < 3; m++) {
        SZFriendsGtkRouteMethod method = SZFRIENDS_GTK_METHOD_UNSET;
        for (gsize i = 0; i < G_N_ELEMENTS(methods); i++)
            if (!g_strcmp0(*m, methods[i].name)) method = methods[i].method;
        if (method == SZFRIENDS_GTK_METHOD_UNSET) continue; /* a method this view has no icon for */
        kinds[count++] = szfriends_gtk_route_glyph(SZFRIENDS_GTK_ROUTE_LOCAL, method);
    }
    return count;
}

const char *const szfriends_gtk_carried_classes[] = {"szfriends-carried-lan", "szfriends-carried-p2p_wifi",
                                                     "szfriends-carried-bluetooth", "szfriends-carried-internet",
                                                     "szfriends-carried-relay", "szfriends-carried-idle", NULL};

static const char *const route_method_names[] = {"lan", "p2p_wifi", "bluetooth", "internet", "relay"};

/* Whether `route` moved file bytes over `name` ("lan", ...) in the last moments (PROTOCOL.md Route, moving). */
static gboolean route_moving(const SZFriendsGtkRoute *route, const char *name) {
    if (!route || (route->kind != SZFRIENDS_GTK_ROUTE_LOCAL && route->kind != SZFRIENDS_GTK_ROUTE_ONLINE)) return FALSE;
    for (char **m = route->moving; m && *m; m++)
        if (!g_strcmp0(*m, name)) return TRUE;
    return FALSE;
}

const char *szfriends_gtk_route_icon_class(const SZFriendsGtkRoute *route) {
    if (!route) return szfriends_gtk_route_class(SZFRIENDS_GTK_ROUTE_NONE);
    if (route->kind != SZFRIENDS_GTK_ROUTE_LOCAL && route->kind != SZFRIENDS_GTK_ROUTE_ONLINE)
        return szfriends_gtk_route_class(route->kind);
    guint method = (guint)route->method;
    static const SZFriendsGtkRouteMethod order[] = {SZFRIENDS_GTK_METHOD_LAN, SZFRIENDS_GTK_METHOD_P2P_WIFI,
                                                    SZFRIENDS_GTK_METHOD_BLUETOOTH, SZFRIENDS_GTK_METHOD_INTERNET,
                                                    SZFRIENDS_GTK_METHOD_RELAY};
    for (gsize i = 0; i < G_N_ELEMENTS(order); i++)
        if (method == (guint)order[i] && route_moving(route, route_method_names[i])) return szfriends_gtk_carried_classes[i];
    return "szfriends-carried-idle";
}

const char *szfriends_gtk_route_tip(const SZFriendsGtkRoute *route) {
    if (!route) return NULL;
    gboolean moving = FALSE;
    for (gsize i = 0; i < G_N_ELEMENTS(route_method_names); i++) moving |= route_moving(route, route_method_names[i]);
    if (moving && route->moving_label && *route->moving_label) return route->moving_label;
    return route->label;
}

guint szfriends_gtk_carried_glyphs(const SZFriendsGtkRoute *route, SZFriendsGtkCarried out[SZFRIENDS_GTK_CARRIED_MAX],
                                   int *shield) {
    static const struct { const char *name; SZFriendsGtkGlyphKind glyph; } methods[] = {
        {"lan", SZFRIENDS_GTK_GLYPH_ROUTE_LAN}, {"p2p_wifi", SZFRIENDS_GTK_GLYPH_ROUTE_P2P_WIFI},
        {"bluetooth", SZFRIENDS_GTK_GLYPH_ROUTE_BLUETOOTH}, {"internet", SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET},
        {"relay", SZFRIENDS_GTK_GLYPH_ROUTE_RELAY}};
    guint count = 0;
    *shield = -1;
    if (!route || (route->kind != SZFRIENDS_GTK_ROUTE_LOCAL && route->kind != SZFRIENDS_GTK_ROUTE_ONLINE)) return 0;
    gboolean vpn = route->vpn && (route->vpn->ours || route->vpn->theirs);
    if (route->n_live_routes > 0) {
        /* Every route a link is up on (`live_routes`), in the route order: in its colour while it carries, grey while
         * it is up and idle. */
        for (gsize k = 0; k < route->n_live_routes && count < SZFRIENDS_GTK_CARRIED_MAX; k++) {
            const SZFriendsGtkLiveRoute *live = &route->live_routes[k];
            if (live->method == SZFRIENDS_GTK_METHOD_UNSET) continue; /* a method this view has no icon for */
            gsize i = (gsize)live->method - 1; /* SZFriendsGtkRouteMethod follows `methods`, after UNSET */
            if (i >= G_N_ELEMENTS(methods)) continue;
            gboolean again = FALSE;
            for (guint j = 0; j < count; j++) again |= out[j].glyph == methods[i].glyph;
            if (again) continue;
            if (vpn && *shield < 0 &&
                (methods[i].glyph == SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET || methods[i].glyph == SZFRIENDS_GTK_GLYPH_ROUTE_RELAY))
                *shield = (int)count;
            out[count].glyph = methods[i].glyph;
            out[count].css_class = live->state == SZFRIENDS_GTK_LIVE_CARRYING ? szfriends_gtk_carried_classes[i]
                                                                              : "szfriends-carried-idle";
            count++;
        }
        return count;
    }
    for (char **m = route->carried; m && *m && count < SZFRIENDS_GTK_CARRIED_MAX; m++) {
        gsize i = 0;
        while (i < G_N_ELEMENTS(methods) && g_strcmp0(*m, methods[i].name)) i++;
        if (i == G_N_ELEMENTS(methods)) continue; /* a method this view has no icon for */
        gboolean again = FALSE;
        for (guint j = 0; j < count; j++) again |= out[j].glyph == methods[i].glyph;
        if (again) continue;
        if (vpn && *shield < 0 &&
            (methods[i].glyph == SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET || methods[i].glyph == SZFRIENDS_GTK_GLYPH_ROUTE_RELAY))
            *shield = (int)count;
        out[count].glyph = methods[i].glyph;
        /* In its route's colour only while it moves data; grey while it is connected and idle. */
        out[count].css_class = route_moving(route, methods[i].name) ? szfriends_gtk_carried_classes[i]
                                                                     : "szfriends-carried-idle";
        count++;
    }
    return count;
}

/* The VPN shield in the 12-unit route box, y down: the filled shield, and the larger outline knocked out of the icon
 * under it so it reads over the globe (mac/SZFriendsIcons.m and the phone draw the same two paths). */
static void shield_path(GskPathBuilder *builder, gboolean knock_out) {
    if (knock_out) {
        gsk_path_builder_move_to(builder, 9.3f, 5.25f);
        gsk_path_builder_line_to(builder, 12.5f, 6.35f);
        gsk_path_builder_line_to(builder, 12.5f, 8.9f);
        gsk_path_builder_cubic_to(builder, 12.5f, 10.8f, 11.1f, 12.1f, 9.3f, 12.85f);
        gsk_path_builder_cubic_to(builder, 7.5f, 12.1f, 6.1f, 10.8f, 6.1f, 8.9f);
        gsk_path_builder_line_to(builder, 6.1f, 6.35f);
    } else {
        gsk_path_builder_move_to(builder, 9.3f, 6.2f);
        gsk_path_builder_line_to(builder, 11.6f, 7);
        gsk_path_builder_line_to(builder, 11.6f, 8.9f);
        gsk_path_builder_cubic_to(builder, 11.6f, 10.3f, 10.6f, 11.3f, 9.3f, 11.9f);
        gsk_path_builder_cubic_to(builder, 8, 11.3f, 7, 10.3f, 7, 8.9f);
        gsk_path_builder_line_to(builder, 7, 7);
    }
    gsk_path_builder_close(builder);
}

/* The stroked outline of `kind` in its unit box; `width` is the stroke and `dots` up to two filled circles (x, y, r;
 * r 0 for none) for the glyphs that carry them. Returns the box's side in units. The route icons are
 * mac/SZFriendsIcons.m's SZFRoutePaths, point for point. */
static float build(SZFriendsGtkGlyphKind kind, GskPathBuilder *builder, float *width, float dots[2][3]) {
    switch (kind) {
    case SZFRIENDS_GTK_GLYPH_CHECK:
        *width = 1.8f;
        gsk_path_builder_move_to(builder, 3, 8.5f);
        gsk_path_builder_line_to(builder, 6.5f, 12);
        gsk_path_builder_line_to(builder, 13, 4.5f);
        return 16;
    case SZFRIENDS_GTK_GLYPH_CLOSE:
        *width = 1.5f;
        line(builder, 4.5f, 4.5f, 11.5f, 11.5f);
        line(builder, 11.5f, 4.5f, 4.5f, 11.5f);
        return 16;
    case SZFRIENDS_GTK_GLYPH_BLOCK:
        *width = 1.6f;
        circle(builder, 8, 8, 6);
        line(builder, 3.8f, 12.2f, 12.2f, 3.8f);
        return 16;
    case SZFRIENDS_GTK_GLYPH_ROUTE_LAN:
        *width = 1.2f;
        for (int i = 0; i < 2; i++) {
            float r = i ? 5.8f : 3.4f;
            arc(builder, 6, 6, r, 135, 225);
            arc(builder, 6, 6, r, -45, 45);
        }
        dots[0][0] = 6, dots[0][1] = 6, dots[0][2] = 1.4f;
        return 12;
    case SZFRIENDS_GTK_GLYPH_ROUTE_P2P_WIFI:
        /* Two laptops joined by a wave arching over them (mac/SZFriendsIcons.m, the same paths). */
        *width = 1.1f;
        rounded(builder, 1.3f, 4.4f, 3.2f, 2.6f, 0.5f);
        rounded(builder, 7.5f, 4.4f, 3.2f, 2.6f, 0.5f);
        line(builder, 0.8f, 9.27f, 5, 9.27f);
        line(builder, 7, 9.27f, 11.2f, 9.27f);
        gsk_path_builder_move_to(builder, 3.4f, 2.4f);
        gsk_path_builder_cubic_to(builder, 4.8f, 0.5f, 7.2f, 0.5f, 8.6f, 2.4f);
        return 12;
    case SZFRIENDS_GTK_GLYPH_ROUTE_BLUETOOTH:
        *width = 1.1f;
        gsk_path_builder_move_to(builder, 3.5f, 3.75f);
        gsk_path_builder_line_to(builder, 8.4f, 8.25f);
        gsk_path_builder_line_to(builder, 6.1f, 10.5f);
        gsk_path_builder_line_to(builder, 6.1f, 1.5f);
        gsk_path_builder_line_to(builder, 8.4f, 3.75f);
        gsk_path_builder_line_to(builder, 3.5f, 8.25f);
        return 12;
    case SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET: {
        *width = 1.1f;
        circle(builder, 6, 6, 4.6f);
        line(builder, 1.4f, 6, 10.6f, 6);
        GskRoundedRect meridian;
        gsk_rounded_rect_init(&meridian, &GRAPHENE_RECT_INIT(4, 1.4f, 4, 9.2f), &GRAPHENE_SIZE_INIT(2, 4.6f),
                              &GRAPHENE_SIZE_INIT(2, 4.6f), &GRAPHENE_SIZE_INIT(2, 4.6f),
                              &GRAPHENE_SIZE_INIT(2, 4.6f));
        gsk_path_builder_add_rounded_rect(builder, &meridian);
        return 12;
    }
    case SZFRIENDS_GTK_GLYPH_ROUTE_RELAY:
        *width = 1.1f;
        rounded(builder, 1.5f, 1.5f, 9, 4, 1);
        rounded(builder, 1.5f, 6.5f, 9, 4, 1);
        dots[0][0] = 3.6f, dots[0][1] = 3.5f, dots[0][2] = 0.75f;
        dots[1][0] = 3.6f, dots[1][1] = 8.5f, dots[1][2] = 0.75f;
        return 12;
    case SZFRIENDS_GTK_GLYPH_ROUTE_OFFLINE:
        /* A hollow dot crossed out, "not reachable now"; a dashed ring read as a loading spinner. */
        *width = 1.2f;
        circle(builder, 6, 6, 3.6f);
        line(builder, 1.6f, 10.4f, 10.4f, 1.6f);
        return 12;
    case SZFRIENDS_GTK_GLYPH_INFO:
        *width = 1.4f;
        circle(builder, 8, 8, 6.5f);
        line(builder, 8, 7.5f, 8, 11.5f);
        dots[0][0] = 8, dots[0][1] = 5, dots[0][2] = 0.9f;
        return 16;
    case SZFRIENDS_GTK_GLYPH_COPY: {
        *width = 1.4f;
        GskRoundedRect front;
        gsk_rounded_rect_init_from_rect(&front, &GRAPHENE_RECT_INIT(5, 5, 8.5f, 8.5f), 1.5f);
        gsk_path_builder_add_rounded_rect(builder, &front);
        gsk_path_builder_move_to(builder, 3, 10.5f);
        gsk_path_builder_line_to(builder, 3, 3.5f);
        gsk_path_builder_svg_arc_to(builder, 1, 1, 0, FALSE, TRUE, 4, 2.5f);
        gsk_path_builder_line_to(builder, 10.5f, 2.5f);
        return 16;
    }
    case SZFRIENDS_GTK_GLYPH_PENCIL:
        *width = 1.4f;
        gsk_path_builder_move_to(builder, 3, 13);
        gsk_path_builder_line_to(builder, 4, 9.5f);
        gsk_path_builder_line_to(builder, 11, 2.5f);
        gsk_path_builder_line_to(builder, 13.5f, 5);
        gsk_path_builder_line_to(builder, 6.5f, 12);
        gsk_path_builder_close(builder);
        return 16;
    case SZFRIENDS_GTK_GLYPH_PAPERCLIP:
        /* mac/SZFriendsIcons.m's SZFriendsDrawPaperclipIcon: three half turns joined by straight legs. */
        *width = 1.3f;
        gsk_path_builder_move_to(builder, 11.54f, 8);
        gsk_path_builder_line_to(builder, 7.47f, 12.07f);
        gsk_path_builder_svg_arc_to(builder, 2.5f, 2.5f, 0, FALSE, TRUE, 3.93f, 8.53f);
        gsk_path_builder_line_to(builder, 9.24f, 3.23f);
        gsk_path_builder_svg_arc_to(builder, 1.75f, 1.75f, 0, FALSE, TRUE, 11.71f, 5.7f);
        gsk_path_builder_line_to(builder, 6.76f, 10.65f);
        gsk_path_builder_svg_arc_to(builder, 0.75f, 0.75f, 0, FALSE, TRUE, 5.7f, 9.59f);
        gsk_path_builder_line_to(builder, 9.41f, 5.88f);
        return 16;
    case SZFRIENDS_GTK_GLYPH_ARC:
        *width = 1.8f;
        arc(builder, 8, 8, 6, -90, 180);
        return 16;
    case SZFRIENDS_GTK_GLYPH_NONE: break;
    }
    return 0;
}

static void glyph_snapshot(GtkWidget *widget, GtkSnapshot *snapshot) {
    SZFriendsGtkGlyph *glyph = SZFRIENDS_GTK_GLYPH(widget);
    GskPathBuilder *builder = gsk_path_builder_new();
    float width = 1, dots[2][3] = {{0, 0, 0}, {0, 0, 0}};
    float units = build(glyph->kind, builder, &width, dots);
    GskPath *path = gsk_path_builder_free_to_path(builder);
    int w = gtk_widget_get_width(widget), h = gtk_widget_get_height(widget);
    if (units > 0 && w > 0 && h > 0) {
        float scale = MIN(w, h) / units;
        GdkRGBA color;
        gtk_widget_get_color(widget, &color);
        glyph->drawn = color;
        gtk_snapshot_save(snapshot);
        gtk_snapshot_translate(snapshot, &GRAPHENE_POINT_INIT((w - units * scale) / 2, (h - units * scale) / 2));
        gtk_snapshot_scale(snapshot, scale, scale);
        gboolean shield = glyph->shield && units == 12;
        if (shield) {
            /* Everything but the knock-out: the icon's strokes stop short of the shield, whatever is behind. */
            GskPathBuilder *clip = gsk_path_builder_new();
            gsk_path_builder_add_rect(clip, &GRAPHENE_RECT_INIT(-2, -2, units + 4, units + 4));
            shield_path(clip, TRUE);
            GskPath *clip_path = gsk_path_builder_free_to_path(clip);
            gtk_snapshot_push_fill(snapshot, clip_path, GSK_FILL_RULE_EVEN_ODD);
            gsk_path_unref(clip_path);
        }
        GskStroke *stroke = gsk_stroke_new(width);
        gsk_stroke_set_line_cap(stroke, GSK_LINE_CAP_ROUND);
        gsk_stroke_set_line_join(stroke, GSK_LINE_JOIN_ROUND);
        gtk_snapshot_append_stroke(snapshot, path, stroke, &color);
        gsk_stroke_free(stroke);
        if (dots[0][2] > 0) {
            GskPathBuilder *fill = gsk_path_builder_new();
            for (int i = 0; i < 2; i++)
                if (dots[i][2] > 0) circle(fill, dots[i][0], dots[i][1], dots[i][2]);
            GskPath *filled = gsk_path_builder_free_to_path(fill);
            gtk_snapshot_append_fill(snapshot, filled, GSK_FILL_RULE_WINDING, &color);
            gsk_path_unref(filled);
        }
        if (shield) {
            gtk_snapshot_pop(snapshot);
            GskPathBuilder *fill = gsk_path_builder_new();
            shield_path(fill, FALSE);
            GskPath *filled = gsk_path_builder_free_to_path(fill);
            gtk_snapshot_append_fill(snapshot, filled, GSK_FILL_RULE_WINDING, &color);
            gsk_path_unref(filled);
        }
        gtk_snapshot_restore(snapshot);
    }
    gsk_path_unref(path);
}

static void glyph_measure(GtkWidget *widget, GtkOrientation orientation, int for_size, int *minimum, int *natural,
                          int *minimum_baseline, int *natural_baseline) {
    (void)orientation, (void)for_size, (void)minimum_baseline, (void)natural_baseline;
    *minimum = *natural = SZFRIENDS_GTK_GLYPH(widget)->size;
}

/* A glyph strokes in its CSS `color`, which GTK does not treat as a reason to redraw custom drawing: after a live
 * switch to dark, the glyphs that inherit their colour (the footer's pencil and copy marks, a request's Decline) kept
 * their light ink on the dark page (UX verification, wave 6c). Once the new style is in, a changed colour redraws. */
static void glyph_css_changed(GtkWidget *widget, GtkCssStyleChange *change) {
    GTK_WIDGET_CLASS(szfriends_gtk_glyph_parent_class)->css_changed(widget, change);
    GdkRGBA color;
    gtk_widget_get_color(widget, &color);
    if (!gdk_rgba_equal(&color, &SZFRIENDS_GTK_GLYPH(widget)->drawn)) gtk_widget_queue_draw(widget);
}

static void szfriends_gtk_glyph_class_init(SZFriendsGtkGlyphClass *klass) {
    GTK_WIDGET_CLASS(klass)->snapshot = glyph_snapshot;
    GTK_WIDGET_CLASS(klass)->css_changed = glyph_css_changed;
    GTK_WIDGET_CLASS(klass)->measure = glyph_measure;
    gtk_widget_class_set_css_name(GTK_WIDGET_CLASS(klass), "szfriends-glyph");
    gtk_widget_class_set_accessible_role(GTK_WIDGET_CLASS(klass), GTK_ACCESSIBLE_ROLE_PRESENTATION);
}

static void szfriends_gtk_glyph_init(SZFriendsGtkGlyph *glyph) {
    glyph->size = 16;
    gtk_widget_set_can_target(GTK_WIDGET(glyph), FALSE); /* clicks belong to the control around it */
}

GtkWidget *szfriends_gtk_glyph_new(SZFriendsGtkGlyphKind kind, int size) {
    SZFriendsGtkGlyph *glyph = g_object_new(SZFRIENDS_GTK_TYPE_GLYPH, NULL);
    glyph->kind = kind;
    glyph->size = size > 0 ? size : 16;
    gtk_widget_set_halign(GTK_WIDGET(glyph), GTK_ALIGN_CENTER);
    gtk_widget_set_valign(GTK_WIDGET(glyph), GTK_ALIGN_CENTER);
    return GTK_WIDGET(glyph);
}

void szfriends_gtk_glyph_set_kind(GtkWidget *widget, SZFriendsGtkGlyphKind kind) {
    g_return_if_fail(SZFRIENDS_GTK_IS_GLYPH(widget));
    if (SZFRIENDS_GTK_GLYPH(widget)->kind == kind) return;
    SZFRIENDS_GTK_GLYPH(widget)->kind = kind;
    gtk_widget_queue_draw(widget);
}

SZFriendsGtkGlyphKind szfriends_gtk_glyph_get_kind(GtkWidget *widget) {
    return SZFRIENDS_GTK_IS_GLYPH(widget) ? SZFRIENDS_GTK_GLYPH(widget)->kind : SZFRIENDS_GTK_GLYPH_NONE;
}

void szfriends_gtk_glyph_set_size(GtkWidget *widget, int size) {
    g_return_if_fail(SZFRIENDS_GTK_IS_GLYPH(widget));
    if (size <= 0 || SZFRIENDS_GTK_GLYPH(widget)->size == size) return;
    SZFRIENDS_GTK_GLYPH(widget)->size = size;
    gtk_widget_queue_resize(widget);
}

void szfriends_gtk_glyph_set_shield(GtkWidget *widget, gboolean shield) {
    g_return_if_fail(SZFRIENDS_GTK_IS_GLYPH(widget));
    if (SZFRIENDS_GTK_GLYPH(widget)->shield == !!shield) return;
    SZFRIENDS_GTK_GLYPH(widget)->shield = !!shield;
    gtk_widget_queue_draw(widget);
}

gboolean szfriends_gtk_glyph_get_shield(GtkWidget *widget) {
    return SZFRIENDS_GTK_IS_GLYPH(widget) && SZFRIENDS_GTK_GLYPH(widget)->shield;
}

void szfriends_gtk_glyph_show_carried(GtkWidget *glyph, const SZFriendsGtkCarried *carried, gboolean shield,
                                      gboolean on) {
    for (const char *const *c = szfriends_gtk_carried_classes; *c; c++)
        if (!on || g_strcmp0(*c, carried->css_class)) gtk_widget_remove_css_class(glyph, *c);
    if (on) {
        gtk_widget_add_css_class(glyph, carried->css_class);
        szfriends_gtk_glyph_set_kind(glyph, carried->glyph);
    }
    szfriends_gtk_glyph_set_shield(glyph, on && shield);
}

void szfriends_gtk_glyphs_show_carried(GtkWidget *const glyphs[], guint n_glyphs, const SZFriendsGtkCarried *carried,
                                       guint n_carried, int shield) {
    for (guint i = 0; i < n_glyphs; i++) {
        gboolean show = i < n_carried;
        if (show) szfriends_gtk_glyph_show_carried(glyphs[i], &carried[i], (int)i == shield, TRUE);
        gtk_widget_set_visible(glyphs[i], show);
    }
}

/* ---- A route's icons on the right of a line --------------------------------------------------------------- */

const char *szfriends_gtk_route_class(SZFriendsGtkRouteKind kind) {
    switch (kind) {
    case SZFRIENDS_GTK_ROUTE_LOCAL: return "szfriends-route-local";
    case SZFRIENDS_GTK_ROUTE_ONLINE: return "szfriends-route-online";
    default: return "szfriends-route-offline";
    }
}

GtkWidget *szfriends_gtk_route_icons_new(int size, int spacing) {
    GtkWidget *icons = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, spacing);
    gtk_widget_add_css_class(icons, "szfriends-route-icons");
    gtk_widget_set_valign(icons, GTK_ALIGN_CENTER);
    gtk_widget_set_can_target(icons, TRUE); /* for its tooltip; a click still reaches what is under it */
    for (guint i = 0; i < SZFRIENDS_GTK_CARRIED_MAX; i++) {
        GtkWidget *glyph = szfriends_gtk_glyph_new(SZFRIENDS_GTK_GLYPH_NONE, size);
        gtk_widget_set_visible(glyph, FALSE);
        gtk_box_append(GTK_BOX(icons), glyph);
    }
    gtk_widget_set_visible(icons, FALSE);
    return icons;
}

gboolean szfriends_gtk_route_icons_set(GtkWidget *icons, const SZFriendsGtkRoute *route) {
    GtkWidget *glyphs[SZFRIENDS_GTK_CARRIED_MAX];
    guint n_glyphs = 0;
    for (GtkWidget *child = gtk_widget_get_first_child(icons); child && n_glyphs < SZFRIENDS_GTK_CARRIED_MAX;
         child = gtk_widget_get_next_sibling(child))
        glyphs[n_glyphs++] = child;
    SZFriendsGtkCarried carried[SZFRIENDS_GTK_CARRIED_MAX];
    int shield = -1;
    guint n_carried = szfriends_gtk_carried_glyphs(route, carried, &shield);
    for (guint i = 0; i < n_glyphs; i++)
        for (int kind = SZFRIENDS_GTK_ROUTE_UNKNOWN; kind <= SZFRIENDS_GTK_ROUTE_CONNECTING; kind++)
            gtk_widget_remove_css_class(glyphs[i], szfriends_gtk_route_class((SZFriendsGtkRouteKind)kind));
    gboolean drawn = n_carried > 0;
    if (drawn) {
        szfriends_gtk_glyphs_show_carried(glyphs, n_glyphs, carried, n_carried, shield);
    } else if (n_glyphs) {
        /* Without `carried`, the route's one icon: grey while up and idle, the offline colour while not up. */
        SZFriendsGtkGlyphKind kind = route ? szfriends_gtk_route_glyph(route->kind, route->method)
                                           : SZFRIENDS_GTK_GLYPH_NONE;
        szfriends_gtk_glyphs_show_carried(glyphs, n_glyphs, NULL, 0, -1);
        szfriends_gtk_glyph_show_carried(glyphs[0], NULL, FALSE, FALSE);
        szfriends_gtk_glyph_set_kind(glyphs[0], kind);
        if (route) gtk_widget_add_css_class(glyphs[0], szfriends_gtk_route_icon_class(route));
        drawn = kind != SZFRIENDS_GTK_GLYPH_NONE;
        gtk_widget_set_visible(glyphs[0], drawn);
    }
    const char *tip = drawn ? szfriends_gtk_route_tip(route) : NULL;
    gtk_widget_set_tooltip_text(icons, tip && *tip ? tip : NULL);
    gtk_widget_set_visible(icons, drawn);
    return drawn;
}
