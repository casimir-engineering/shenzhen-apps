// How a nearby person was found (PROTOCOL.md found, capability nearby.found): the route icon of each method that sees
// them, then the helper's label ("Local network and Bluetooth"), at the start of a Nearby row's second line. A
// friend's row in the Friends list draws the icons under the time, with the route's, so their latest message keeps
// the line and no icon shows twice.

#import "mac/SZFriendsRowView.h"

#import "mac/SZFriendsTransferProgress.h"

static const CGFloat SZFFoundIconSide = 11;
static const CGFloat SZFFoundIconGap = 3;

NSArray<NSString *> *SZFriendsFoundMethods(NSDictionary *found) {
    NSMutableArray *methods = [NSMutableArray array];
    if (!SZFStr(found, @"label").length) return methods; // nothing to say, so no icons either
    for (NSString *method in SZFArr(found, @"methods"))
        if ([@[ @"lan", @"p2p_wifi", @"bluetooth" ] containsObject:method] && ![methods containsObject:method])
            [methods addObject:method];
    return methods;
}

CGFloat SZFriendsDrawFound(NSArray<NSString *> *methods, NSString *label, NSRect line,
                           SZFriendsAppearance *appearance) {
    if ((!label.length && !methods.count) || NSWidth(line) <= 0) return 0;
    CGFloat x = NSMinX(line), right = NSMaxX(line);
    NSColor *iconColor = appearance.secondaryTextColor; // seen nearby, moving nothing: never a route's colour
    for (NSString *method in methods) {
        if (x + SZFFoundIconSide > right) break;
        NSRect icon = NSMakeRect(x, floor(NSMidY(line) - SZFFoundIconSide / 2), SZFFoundIconSide, SZFFoundIconSide);
        SZFriendsDrawRouteIcon(method, icon, iconColor);
        x += SZFFoundIconSide + SZFFoundIconGap;
    }
    if (!label.length) return x - NSMinX(line);
    if (methods.count) x += 1;
    NSFont *font = appearance.secondaryFont;
    CGFloat width = MIN(SZFriendsTextWidth(label, font), MAX(0, right - x));
    if (width > 0) {
        NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
        paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
        [label drawWithRect:NSMakeRect(x, NSMinY(line), width, NSHeight(line))
                    options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
                 attributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : appearance.secondaryTextColor,
                              NSParagraphStyleAttributeName : paragraph}];
    }
    return x + width - NSMinX(line);
}

NSArray<NSString *> *SZFriendsListRouteIcons(NSDictionary *route, NSArray<NSString *> *foundMethods,
                                             NSString *foundLabel, BOOL *routeFirst, NSString **tip) {
    NSString *kind = SZFStr(route, @"kind"), *routeLabel = SZFStr(route, @"label");
    BOOL live = [kind isEqualToString:@"local"] || [kind isEqualToString:@"online"];
    NSArray<NSString *> *seen = foundLabel.length ? foundMethods : @[];
    if (routeFirst) *routeFirst = NO;
    if (tip) *tip = nil;
    if (!live && seen.count) {
        if (tip) *tip = foundLabel;
        return seen;
    }
    NSString *glyph = SZFriendsRouteGlyph(route);
    if (!glyph || !routeLabel.length) return @[];
    // What it is connected by now (ADR 0027), else the route's own icon; then the found methods not already shown.
    // Only the ones moving data are drawn in their colours (SZFriendsDrawListRouteIcons); the tooltip then says what
    // moves.
    NSArray<NSString *> *carried = SZFriendsCarriedGlyphs(route);
    NSMutableArray<NSString *> *icons = carried.count ? [carried mutableCopy] : [NSMutableArray arrayWithObject:glyph];
    NSUInteger shown = icons.count;
    if (live)
        for (NSString *method in seen)
            if (![icons containsObject:method]) [icons addObject:method];
    if (routeFirst) *routeFirst = YES;
    NSString *routeTip = SZFriendsRouteTip(route) ?: routeLabel;
    if (tip) *tip = icons.count > shown ? [NSString stringWithFormat:@"%@ · %@", routeTip, foundLabel] : routeTip;
    return icons;
}

// 13 pt each, 14 apart: tight, the last ending at `right`, the line's top at `top`.
NSRect SZFriendsListRouteIconsRect(NSUInteger count, CGFloat right, CGFloat top) {
    CGFloat width = count ? 13 + 14 * (count - 1) : 0;
    return NSMakeRect(right - width, top, width, 13);
}

CGFloat SZFriendsDrawListRouteIcons(NSArray<NSString *> *icons, NSString *routeKind, NSDictionary *route, NSRect rect,
                                    SZFriendsAppearance *appearance) {
    NSArray<NSString *> *carried = routeKind ? SZFriendsCarriedGlyphs(route) : @[];
    NSInteger shield = SZFriendsCarriedShieldIndex(carried, route);
    for (NSUInteger i = 0; i < icons.count; i++) {
        NSRect icon = NSMakeRect(NSMinX(rect) + 14 * i, NSMinY(rect), 13, 13);
        // In its route's colour only while that route moves data; grey while it is up or seen and idle; the offline
        // colour for a route that is not up.
        NSColor *color = routeKind ? SZFriendsRouteIconColor(appearance, route, icons[i]) : appearance.secondaryTextColor;
        SZFriendsDrawRouteIconVPN(icons[i], icon, color, i < carried.count && (NSInteger)i == shield);
    }
    return NSWidth(rect);
}
