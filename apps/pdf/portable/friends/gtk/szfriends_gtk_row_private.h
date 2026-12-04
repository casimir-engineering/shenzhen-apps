/* SZFriendsGtkRow's state, shared by szfriends_gtk_row.c (what the row shows, clicks, construction) and
 * szfriends_gtk_row_drops.c (drags and drops, and whose row a press or a drag belongs to). Not for other files. */

#ifndef SZFRIENDS_GTK_ROW_PRIVATE_H
#define SZFRIENDS_GTK_ROW_PRIVATE_H

#include "gtk/szfriends_gtk_glyphs.h"
#include "gtk/szfriends_gtk_row.h"

G_BEGIN_DECLS

#define SZFRIENDS_GTK_TYPE_ROW (szfriends_gtk_row_get_type())
G_DECLARE_FINAL_TYPE(SZFriendsGtkRow, szfriends_gtk_row, SZFRIENDS_GTK, ROW, GtkWidget)

struct _SZFriendsGtkRow {
    GtkWidget parent;
    SZFriendsGtkLink *link;
    SZFriendsGtkRowFacts facts;
    char *conversation_id, *nearby_id, *drop_label, *drop_refusal, *route_label, *found_words;
    gboolean clickable, dimmed, hovered, value_loaded, refusal_above;
    /* Rows are reused by position: `tenure` counts the people who have held this row, so a press or a drag that
     * began under one person is never completed for the next (security review, wave 6b). */
    guint tenure, press_tenure, drag_tenure;
    gboolean pressing, dragging;
    SZFriendsGtkDropVerdict verdict; /* of the files over the row now; NONE outside a drag */
    SZFriendsGtkRowDrop drop;
    SZFriendsGtkRowLook look;
    GtkWidget *lead, *bar, *dot, *avatar, *title, *check, *subtitle;
    GtkWidget *time_box, *time, *pill, *route, *actions, *accessory, *status, *drop_pill;
    GtkWidget *route_box, *route_found[3];         /* under the time: the route's icon, then found methods' */
    /* Before the route's icon in that box: one per route carrying data now (PROTOCOL.md Route, carried), drawn in
     * its place while the helper says them. */
    GtkWidget *route_carried[SZFRIENDS_GTK_CARRIED_MAX];
    SZFriendsGtkCarried carried[SZFRIENDS_GTK_CARRIED_MAX];
    guint n_carried;
    int carried_shield; /* the carried icon wearing the VPN shield, -1 for none */
    SZFriendsGtkGlyphKind list_found[3];           /* a list row's found methods, as glyphs */
    guint n_list_found;
    GtkWidget *found, *found_icons, *found_label; /* how someone nearby was found, before the subtitle (Nearby) */
    GtkDropTarget *target;
    /* The row's menu (PROTOCOL.md list_row menu), its known items only: labels, and each item's index in `menu`. */
    GPtrArray *menu_labels; /* char * */
    GArray *menu_index;     /* guint */
    GArray *menu_destructive; /* gboolean */
    GtkWidget *menu_popover;  /* while open, or until the next one */
    guint menu_tenure;        /* who the open menu was opened for */
    SZFriendsGtkRowHandlers handlers;
    gpointer handlers_data;
};

/* NULL for anything but a row. */
SZFriendsGtkRow *szfriends_gtk_row_of(GtkWidget *widget);
/* Shows what the facts, the drag and the fade say. */
void szfriends_gtk_row_refresh(SZFriendsGtkRow *row);
/* What a drag over the row means now: nothing once someone else holds the row. */
SZFriendsGtkRowDrop szfriends_gtk_row_drop_now(const SZFriendsGtkRow *row);
/* The drop target and the click gesture's press and release (szfriends_gtk_row_drops.c). */
void szfriends_gtk_row_install_targets(SZFriendsGtkRow *row);
/* The row's menu (szfriends_gtk_row_menu.c): its gestures and actions, the items a list row brings, and closing an
 * open menu when someone else takes the row. */
void szfriends_gtk_row_install_menu(SZFriendsGtkRow *row);
void szfriends_gtk_row_set_menu(SZFriendsGtkRow *row, const SZFriendsGtkAction *menu, gsize count);
void szfriends_gtk_row_close_menu(SZFriendsGtkRow *row);
void szfriends_gtk_row_free_menu(SZFriendsGtkRow *row);

G_END_DECLS

#endif /* SZFRIENDS_GTK_ROW_PRIVATE_H */
