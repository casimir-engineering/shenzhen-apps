// How a nearby person was found (PROTOCOL.md found, capability nearby.found): the route icon of each method that sees
// them, then the helper's label ("Local network and Bluetooth"), at the start of a Nearby row's second line. A
// friend's row in the Friends list draws the icons under the time, with the route's, so their latest message keeps
// the line and no icon shows twice.

#import "mac/SZFriendsRowView.h"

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
    NSColor *iconColor = SZFriendsRouteColor(appearance, @"local");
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
    NSMutableArray<NSString *> *icons = [NSMutableArray arrayWithObject:glyph];
    if (live)
        for (NSString *method in seen)
            if (![method isEqualToString:glyph]) [icons addObject:method];
    if (routeFirst) *routeFirst = YES;
    if (tip) *tip = icons.count > 1 ? [NSString stringWithFormat:@"%@ · %@", routeLabel, foundLabel] : routeLabel;
    return icons;
}

// 13 pt each, 14 apart: tight, the last ending at `right`, the line's top at `top`.
NSRect SZFriendsListRouteIconsRect(NSUInteger count, CGFloat right, CGFloat top) {
    CGFloat width = count ? 13 + 14 * (count - 1) : 0;
    return NSMakeRect(right - width, top, width, 13);
}

CGFloat SZFriendsDrawListRouteIcons(NSArray<NSString *> *icons, NSString *routeKind, NSRect rect,
                                    SZFriendsAppearance *appearance) {
    for (NSUInteger i = 0; i < icons.count; i++)
        SZFriendsDrawRouteIcon(icons[i], NSMakeRect(NSMinX(rect) + 14 * i, NSMinY(rect), 13, 13),
                               SZFriendsRouteColor(appearance, i == 0 && routeKind ? routeKind : @"local"));
    return NSWidth(rect);
}
