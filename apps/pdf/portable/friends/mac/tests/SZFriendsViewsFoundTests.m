// Shenzhen Friends views tests: how a nearby person was found (PROTOCOL.md found, capability nearby.found). Nearby rows
// draw one route icon per method and the helper's label before the subtitle; a nearby friend's list row draws the
// icons under the time, after its route's; a row without `found` (not nearby, or an older helper) draws neither. The snapshots are written here as the spec gives them.

#import "SZFriendsViewsTestSupport.h"
#import "mac/SZFriendsTransferProgress.h"

static NSDictionary *SZFFound(NSArray *methods, NSString *label) {
    return @{@"methods" : methods, @"label" : label};
}

// Nearby with Kenji over the local network, Lena over Bluetooth and Mei over both.
NSDictionary *SZFTestFoundNearby(void) {
    NSMutableDictionary *data = [SZFTestSnapshot(@"nearby-visible-bluetooth-off") mutableCopy];
    NSMutableArray *people = [NSMutableArray array];
    NSArray *found = @[
        SZFFound(@[ @"lan" ], @"Local network"), SZFFound(@[ @"bluetooth" ], @"Bluetooth"),
        SZFFound(@[ @"lan", @"bluetooth" ], @"Local network and Bluetooth")
    ];
    [data[@"people"] enumerateObjectsUsingBlock:^(NSDictionary *source, NSUInteger index, BOOL *stop) {
        (void)stop;
        NSMutableDictionary *person = [source mutableCopy];
        person[@"found"] = index < found.count ? found[index] : [NSNull null];
        [people addObject:person];
    }];
    data[@"people"] = people;
    return data;
}

// The list with Mei seen nearby over both, and everyone else not nearby (found null).
NSDictionary *SZFTestFoundList(void) {
    NSMutableDictionary *data = [SZFTestSnapshot(@"list") mutableCopy];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *source in data[@"rows"]) {
        NSMutableDictionary *row = [source mutableCopy];
        row[@"found"] = [row[@"conversation_id"] isEqual:@"c_mei"]
                            ? SZFFound(@[ @"lan", @"bluetooth" ], @"Local network and Bluetooth")
                            : (id)[NSNull null];
        [rows addObject:row];
    }
    data[@"rows"] = rows;
    return data;
}

// How many pixels of the route colour lie in `rect` of `view`'s rendering.
static NSUInteger SZFRoutePixels(NSView *view, NSRect rect, uint32_t route) {
    NSBitmapImageRep *rep = SZFTestBitmap(view);
    CGFloat scale = rep.pixelsWide / NSWidth(view.bounds);
    NSUInteger count = 0;
    for (CGFloat y = NSMinY(rect); y < NSMaxY(rect); y += 0.5)
        for (CGFloat x = NSMinX(rect); x < NSMaxX(rect); x += 0.5)
            if (SZFTestSameColor(SZFTestBitmapPixel(rep, (NSInteger)(x * scale), (NSInteger)(y * scale)), route, 40))
                count++;
    return count;
}

void SZFTestFoundRows(void) {
    SZFriendsContext *context = SZFTestContext([SZFTestHost new], SZFTestReadyLink(NULL));
    SZFriendsListPage *page = [[SZFriendsListPage alloc] initWithContext:context];
    NSWindow *window = SZFTestHostWindow(page, NSMakeSize(400, 640), NSAppearanceNameAqua);
    [page showNearby:YES];
    [page applyNearbySnapshot:SZFTestFoundNearby()];
    [window.contentView layoutSubtreeIfNeeded];
    NSArray<SZFriendsRowView *> *rows = page.nearbyPane.personRows;
    SZFExpect(rows.count >= 3, @"three people nearby: %lu", (unsigned long)rows.count);
    if (rows.count < 3) return;
    SZFExpect([rows[0].foundMethods isEqual:@[ @"lan" ]] && [rows[0].foundLabel isEqualToString:@"Local network"],
              @"Kenji: %@ %@", rows[0].foundMethods, rows[0].foundLabel);
    SZFExpect([rows[1].foundMethods isEqual:@[ @"bluetooth" ]] && [rows[1].foundLabel isEqualToString:@"Bluetooth"],
              @"Lena: %@ %@", rows[1].foundMethods, rows[1].foundLabel);
    SZFExpect([rows[2].foundMethods isEqual:(@[ @"lan", @"bluetooth" ])] &&
                  [rows[2].foundLabel isEqualToString:@"Local network and Bluetooth"],
              @"Mei: %@ %@", rows[2].foundMethods, rows[2].foundLabel);
    // The icons sit at the start of the second line, grey (seen nearby, moving nothing), as their words: one for
    // Kenji, two for Mei (after one icon the words begin where Mei's second icon stands).
    uint32_t grey = SZFTestResolved(context.appearance.secondaryTextColor, NSAppearanceNameAqua);
    for (NSUInteger i = 0; i < 3; i++) {
        SZFriendsRowView *row = rows[i];
        CGFloat textX = 8 + 34 + 10, midY = NSMidY(row.bounds);
        NSUInteger first = SZFRoutePixels(row, NSMakeRect(textX, midY + 3, 11, 13), grey);
        NSUInteger second = SZFRoutePixels(row, NSMakeRect(textX + 14, midY + 3, 11, 13), grey);
        SZFExpect(first > 4, @"row %lu draws its first icon (%lu pixels)", (unsigned long)i, (unsigned long)first);
        if (i == 2)
            SZFExpect(second > 4, @"row %lu: a second icon for both methods (%lu pixels)", (unsigned long)i,
                      (unsigned long)second);
    }

    // An unknown method draws no icon but keeps the label; no label, nothing at all.
    NSMutableDictionary *person = [SZFTestFoundNearby()[@"people"][0] mutableCopy];
    person[@"found"] = SZFFound(@[ @"carrier_pigeon", @"lan" ], @"Local network");
    [rows[0] configureWithNearbyPerson:person];
    SZFExpect([rows[0].foundMethods isEqual:@[ @"lan" ]], @"unknown methods dropped: %@", rows[0].foundMethods);
    person[@"found"] = SZFFound(@[ @"lan" ], @"");
    [rows[0] configureWithNearbyPerson:person];
    SZFExpect(rows[0].foundMethods.count == 0 && !rows[0].foundLabel.length, @"no label, no icons");
    [person removeObjectForKey:@"found"];
    [rows[0] configureWithNearbyPerson:person];
    SZFExpect(rows[0].foundMethods.count == 0 && !rows[0].foundLabel, @"an older helper: nothing");

    // The list: only Mei, seen nearby, says how, under the time after her route's icon; nothing before her message.
    // Her route on the network moves data, so its icon is in the network's colour; Bluetooth, only seen, is grey.
    [page showNearby:NO];
    NSMutableDictionary *list = [SZFTestFoundList() mutableCopy];
    NSMutableArray *listRows = [NSMutableArray array];
    for (NSDictionary *row in list[@"rows"]) {
        if (![row[@"conversation_id"] isEqual:@"c_mei"]) {
            [listRows addObject:row];
            continue;
        }
        NSMutableDictionary *mei = [row mutableCopy], *meiRoute = [row[@"route"] mutableCopy];
        meiRoute[@"moving"] = @[ @"lan" ];
        mei[@"route"] = meiRoute;
        [listRows addObject:mei];
    }
    list[@"rows"] = listRows;
    [page applySnapshot:list];
    uint32_t route = SZFTestResolved(SZFriendsTransferRouteColor(@"lan"), NSAppearanceNameAqua);
    [window.contentView layoutSubtreeIfNeeded];
    for (SZFriendsRowView *row in page.rows) {
        BOOL mei = [row.conversationID isEqualToString:@"c_mei"];
        SZFExpect(mei ? [row.foundLabel isEqualToString:@"Local network and Bluetooth"] && row.foundMethods.count == 2
                      : row.foundLabel == nil && row.foundMethods.count == 0,
                  @"%@: %@", row.conversationID, row.foundLabel);
        if (!mei) continue;
        SZFExpect([row.listRouteIcons isEqual:(@[ @"lan", @"bluetooth" ])] &&
                      [row.listRouteTip isEqualToString:@"Nearby, on your network · Local network and Bluetooth"],
                  @"Mei under the time: %@ %@", row.listRouteIcons, row.listRouteTip);
        CGFloat textX = 22 + 34 + 10, midY = NSMidY(row.bounds), right = NSWidth(row.bounds) - 8;
        NSUInteger before = SZFRoutePixels(row, NSMakeRect(textX, midY + 3, 25, 13), route);
        NSUInteger lan = SZFRoutePixels(row, NSMakeRect(right - 27, 27, 13, 13), route);
        NSUInteger bluetooth = SZFRoutePixels(row, NSMakeRect(right - 13, 27, 13, 13), grey);
        SZFExpect(!before && lan > 4 && bluetooth > 4, @"Mei: %lu before the message, %lu and %lu under the time",
                  (unsigned long)before, (unsigned long)lan, (unsigned long)bluetooth);
    }
    // Not connected but seen: the found icons alone, with their words; not seen at all, the crossed circle.
    NSMutableDictionary *priya = [[SZFTestFoundList()[@"rows"] filteredArrayUsingPredicate:
                                      [NSPredicate predicateWithFormat:@"conversation_id == 'c_priya'"]]
                                      .firstObject mutableCopy];
    SZFriendsRowView *probe = [[SZFriendsRowView alloc] initWithContext:context];
    probe.frame = NSMakeRect(0, 0, 380, SZFriendsRowHeight);
    [probe configureWithListRow:priya];
    [probe layoutSubtreeIfNeeded];
    SZFExpect([probe.listRouteIcons isEqual:@[ @"offline" ]] &&
                  [probe.listRouteTip isEqualToString:@"Not nearby right now"],
              @"Priya not seen: %@ %@", probe.listRouteIcons, probe.listRouteTip);
    priya[@"found"] = SZFFound(@[ @"bluetooth" ], @"Bluetooth");
    [probe configureWithListRow:priya];
    [probe layoutSubtreeIfNeeded];
    SZFExpect([probe.listRouteIcons isEqual:@[ @"bluetooth" ]] && [probe.listRouteTip isEqualToString:@"Bluetooth"],
              @"Priya seen over Bluetooth: %@ %@", probe.listRouteIcons, probe.listRouteTip);
    // The helper's own golden snapshots: every row with `found` draws its label and methods.
    [page applySnapshot:SZFTestSnapshot(@"list-found")];
    [page showNearby:YES];
    [page applyNearbySnapshot:SZFTestSnapshot(@"nearby-found")];
    NSArray *goldenRows = [SZFTestSnapshot(@"list-found")[@"rows"] arrayByAddingObjectsFromArray:
                                                                       SZFTestSnapshot(@"nearby-found")[@"people"]];
    NSArray<SZFriendsRowView *> *shown = [page.rows arrayByAddingObjectsFromArray:page.nearbyPane.personRows];
    NSUInteger withFound = 0;
    for (NSUInteger i = 0; i < MIN(goldenRows.count, shown.count); i++) {
        id found = goldenRows[i][@"found"];
        BOOL has = [found isKindOfClass:NSDictionary.class];
        withFound += has;
        SZFExpect(has ? [shown[i].foundLabel isEqualToString:found[@"label"]] &&
                            shown[i].foundMethods.count == [found[@"methods"] count]
                      : shown[i].foundLabel == nil,
                  @"golden row %lu: %@ / %@", (unsigned long)i, shown[i].foundLabel, found);
    }
    SZFExpect(goldenRows.count == shown.count && withFound >= 3, @"%lu rows, %lu with found",
              (unsigned long)shown.count, (unsigned long)withFound);
    SZFExpect([[SZFriendsClientTransport capabilitiesForHost:[SZFTestHost new]] containsObject:@"nearby.found"],
              @"the views ask to be told how people were found");
}
