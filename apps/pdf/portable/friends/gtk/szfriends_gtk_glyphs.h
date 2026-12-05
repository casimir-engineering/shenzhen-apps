/* Shenzhen Friends GTK views: the small vector glyphs the rows, footer and Nearby draw (internal to gtk/).
 *
 * The same 16-unit paths as mac/SZFriendsIcons.m (12 units for the route icons), so both toolkits draw one set: the
 * route icons and the circle with a slash have no equivalent in an icon theme, and a theme the host does not ship
 * would draw nothing. A glyph strokes in its CSS `color`, so styles pick it (@szfriends_local_route, a destructive
 * Block); it is decorative, since the control around it carries the words. Both suites check the route icons
 * against one table of their shapes (tests/szfriends_gtk_route_cells.h). */

#ifndef SZFRIENDS_GTK_GLYPHS_H
#define SZFRIENDS_GTK_GLYPHS_H

#include "gtk/szfriends_gtk_snapshot.h"

#include <gtk/gtk.h>

G_BEGIN_DECLS

typedef enum {
    SZFRIENDS_GTK_GLYPH_NONE,
    SZFRIENDS_GTK_GLYPH_CHECK,   /* Accept, and the confirmed-ID mark */
    SZFRIENDS_GTK_GLYPH_CLOSE,   /* Decline */
    SZFRIENDS_GTK_GLYPH_BLOCK,   /* a circle with a slash: "no entry", never a hand or a stop sign */
    SZFRIENDS_GTK_GLYPH_ROUTE_LAN,       /* waves either side of a dot: nearby, on the same network */
    SZFRIENDS_GTK_GLYPH_ROUTE_P2P_WIFI,  /* two laptops joined by a wave: Wi-Fi straight between the two Macs */
    SZFRIENDS_GTK_GLYPH_ROUTE_BLUETOOTH, /* the Bluetooth rune */
    SZFRIENDS_GTK_GLYPH_ROUTE_INTERNET,  /* a globe: straight to their Mac over the internet */
    SZFRIENDS_GTK_GLYPH_ROUTE_RELAY,     /* a server: through the Friends relay */
    SZFRIENDS_GTK_GLYPH_ROUTE_OFFLINE,   /* a hollow dot with a slash: not reachable now */
    SZFRIENDS_GTK_GLYPH_INFO,
    SZFRIENDS_GTK_GLYPH_COPY,
    SZFRIENDS_GTK_GLYPH_PENCIL,
    SZFRIENDS_GTK_GLYPH_ARC,     /* "still looking": an open ring, not an animated spinner */
    SZFRIENDS_GTK_GLYPH_PAPERCLIP /* Attach files: a paperclip leaning right */
} SZFriendsGtkGlyphKind;

/* The route icon for a PROTOCOL.md route: its `method` when the helper names one, else by `kind` (local: the LAN
 * waves, online: the globe); the globe for connecting (styles draw it in the offline colour), OFFLINE for a route
 * that is down, NONE for kind none or one this view does not know. */
SZFriendsGtkGlyphKind szfriends_gtk_route_glyph(SZFriendsGtkRouteKind kind, SZFriendsGtkRouteMethod method);
/* PROTOCOL.md found: the route glyph of each method seeing the person now (those drawn here, up to three, in the
 * helper's order) into `kinds`; none without the helper's words for them. Returns how many. */
guint szfriends_gtk_found_glyphs(const SZFriendsGtkFound *found, SZFriendsGtkGlyphKind kinds[3]);

/* PROTOCOL.md route `carried` (ADR 0027): the glyph of each method connected now, the session's first, each once,
 * those this view draws (up to five), and the CSS class drawing it: in that route's colour ("szfriends-carried-lan",
 * the transfer palette) only while it moves data (`moving`), grey ("szfriends-carried-idle") otherwise. Only for a
 * live route (local, online); none otherwise or without `carried`. With `live_routes`, those instead: every route a
 * link is up on, in the route order, in its colour while `carrying`, grey while `idle`. `shield` is the index of the icon that wears the VPN shield (the first Internet or relay one while `vpn`
 * says ours or theirs), -1 for none. Returns how many. */
#define SZFRIENDS_GTK_CARRIED_MAX 5
typedef struct {
    SZFriendsGtkGlyphKind glyph;
    const char *css_class; /* static */
} SZFriendsGtkCarried;
guint szfriends_gtk_carried_glyphs(const SZFriendsGtkRoute *route, SZFriendsGtkCarried out[SZFRIENDS_GTK_CARRIED_MAX],
                                   int *shield);
/* Every class szfriends_gtk_carried_glyphs hands out, NULL-terminated: to take them off a reused glyph. */
extern const char *const szfriends_gtk_carried_classes[];

/* A `size` px square drawing `kind`; NONE draws nothing. */
GtkWidget *szfriends_gtk_glyph_new(SZFriendsGtkGlyphKind kind, int size);
void szfriends_gtk_glyph_set_kind(GtkWidget *glyph, SZFriendsGtkGlyphKind kind);
SZFriendsGtkGlyphKind szfriends_gtk_glyph_get_kind(GtkWidget *glyph);
void szfriends_gtk_glyph_set_size(GtkWidget *glyph, int size);
/* A route icon going through a VPN: a small filled shield at its lower right, knocked out of the icon, in its colour. */
void szfriends_gtk_glyph_set_shield(GtkWidget *glyph, gboolean shield);
gboolean szfriends_gtk_glyph_get_shield(GtkWidget *glyph);
/* Shows `carried` (szfriends_gtk_carried_glyphs) on `glyph`: its kind, its route's colour class (each other carried
 * class off) and the shield; `on` FALSE takes the colour class and the shield off again. */
void szfriends_gtk_glyph_show_carried(GtkWidget *glyph, const SZFriendsGtkCarried *carried, gboolean shield,
                                      gboolean on);
/* Shows the first `n_carried` of `carried` on `glyphs` in order, the one at `shield` with the VPN shield, and hides
 * the rest of the `n_glyphs`: a friend's row, a row of Your computers and the conversation header draw them alike. */
void szfriends_gtk_glyphs_show_carried(GtkWidget *const glyphs[], guint n_glyphs, const SZFriendsGtkCarried *carried,
                                       guint n_carried, int shield);

/* The colour class of a route's icon and words by its kind (szfriends-route-local, -online, -offline). */
const char *szfriends_gtk_route_class(SZFriendsGtkRouteKind kind);
/* The colour class of a route's one icon: its route's colour while its method moves data, grey while up and idle, the
 * offline colour while not up. */
const char *szfriends_gtk_route_icon_class(const SZFriendsGtkRoute *route);
/* The route icons' tooltip: what moves now ("Sending over Bluetooth") while something does, else the route's label. */
const char *szfriends_gtk_route_tip(const SZFriendsGtkRoute *route);

/* A route's icons on the right of a line (PROTOCOL.md Route, carried and VPN): one `size` px icon per method connected
 * now, `spacing` px apart, each in its route's colour only while it moves data (grey otherwise), the Internet or relay
 * one wearing the VPN shield; a route without `carried` draws its one icon the same way, and kind none nothing.
 * szfriends_gtk_route_tip is the icons' tooltip. Hidden while nothing is drawn; szfriends_gtk_route_icons_set returns whether anything is. */
GtkWidget *szfriends_gtk_route_icons_new(int size, int spacing);
gboolean szfriends_gtk_route_icons_set(GtkWidget *icons, const SZFriendsGtkRoute *route);

G_END_DECLS

#endif /* SZFRIENDS_GTK_GLYPHS_H */
