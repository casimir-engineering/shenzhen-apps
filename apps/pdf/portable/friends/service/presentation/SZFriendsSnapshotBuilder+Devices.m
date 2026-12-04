// One profile on several computers in snapshots (SZFriendsPresentationDevices.h, PROTOCOL.md § Devices). The reader is
// the person at one of their own computers: rows and labels speak of computers (this one, the others, when each last
// connected) and of where things go, never of how a computer belongs to the profile.

#import "service/presentation/SZFriendsPresentationDevices.h"
#import "service/presentation/SZFriendsPresentationPrivate.h"
#import "service/store/SZFriendsTransfers.h"

static NSString *const SZFriendsYouID = @"you";
static const NSUInteger SZFriendsDeviceNameMaxBytes = 64;

@implementation SZFriendsDeviceFacts
@end

@implementation SZFriendsDeviceFileFacts
@end

@implementation SZFriendsDevicesFacts

- (instancetype)init {
    if ((self = [super init])) {
        _computers = @[];
        _youItemsEverywhere = [NSSet set];
        _youItemsListed = [NSSet set];
        _youCopying = @{};
        _files = @{};
        _now = [NSDate dateWithTimeIntervalSince1970:0];
    }
    return self;
}

@end

@implementation SZFriendsStrings (SZFriendsDevices)

- (nullable NSString *)devicesMessageForErrorCode:(NSString *)code reason:(NSString *)reason {
    NSDictionary<NSString *, NSString *> *keys = @{
        @"not_found/device" : @"error.not_found.device",
        @"not_found/fetch" : @"error.not_found.fetch",
        @"not_found/again" : @"error.not_found.again",
        @"name_invalid/empty" : @"error.name_invalid.device.empty",
        @"name_invalid/invalid" : @"error.name_invalid.device",
        @"not_allowed/device_removed" : @"error.not_allowed.device_removed",
    };
    NSString *key = keys[[NSString stringWithFormat:@"%@/%@", code, reason]];
    return key ? [self text:key] : nil;
}

- (nullable NSString *)phoneSystemKey:(NSString *)system {
    NSString *lower = system.lowercaseString;
    if ([lower hasPrefix:@"android"]) return @"devices.system.android";
    if ([lower hasPrefix:@"ios"] || [lower hasPrefix:@"ipados"]) return @"devices.system.ios";
    return nil;
}

- (BOOL)isPhoneSystem:(NSString *)system {
    return [self phoneSystemKey:system] != nil;
}

- (NSString *)deviceSystemLabel:(NSString *)system {
    NSString *key = [self phoneSystemKey:system];
    return key ? [self text:key] : system;
}

@end

@implementation SZFriendsSnapshotBuilder (SZFriendsDevices)

- (BOOL)deletesOnEveryComputer {
    return self.devices.computers.count >= 2;
}

#pragma mark - Your computers

// How another computer is connected now, as a friend's route shows it; nothing for this computer or one that is not.
- (NSDictionary<NSString *, id> *)routeForDevice:(SZFriendsDeviceFacts *)device {
    NSDictionary *live = device.thisComputer || !device.connected
                             ? nil
                             : [self routeForLiveMethod:device.routeMethod
                                                   found:device.foundMethods
                                                 carried:[SZFriendsCarried carriedForDevice:device]];
    return live ?: [self routeForKind:SZFriendsRouteKindNone method:SZFriendsRouteMethodNone];
}

// The You row's and the You conversation header's route: the worst way any of the person's other computers is connected now (SZFriendsRouteRank, the
// relay last), with every connected computer and its route in the tooltip, one per line, so a slow one is never
// hidden behind a fast one. While none is connected, the crossed-out icon of a route that is not up, saying whether
// there is no other computer yet or none is connected now. `spoken` gets the same, read aloud.
- (NSDictionary<NSString *, id> *)youRouteSpoken:(NSString *_Nullable *_Nonnull)spoken {
    SZFriendsStrings *s = self.strings;
    SZFriendsRouteMethod worst = SZFriendsRouteMethodNone;
    NSDictionary *worstRoute = nil;
    NSMutableArray<NSString *> *lines = [NSMutableArray array], *said = [NSMutableArray array];
    // What moves with any of them now, each computer named: "Mac mini · Sending over Bluetooth".
    NSMutableArray<NSNumber *> *moving = [NSMutableArray array];
    NSMutableArray<NSString *> *movingLines = [NSMutableArray array];
    for (SZFriendsDeviceFacts *device in self.devices.computers) {
        NSDictionary *route = [self routeForDevice:device];
        NSString *label = [route[@"label"] isKindOfClass:NSString.class] ? route[@"label"] : nil;
        if (!label.length) continue;
        if (worst == SZFriendsRouteMethodNone || SZFriendsRouteIsBetter(worst, device.routeMethod)) {
            worst = device.routeMethod;
            worstRoute = route;
        }
        [lines addObject:[s text:@"you.route.device" values:@{@"device" : device.name, @"route" : label}]];
        NSString *routeSpoken = [self spoken:[s spokenFragment:label] withMoving:[SZFriendsCarried carriedForDevice:device]];
        [said addObject:[s text:@"you.route.spoken" values:@{@"device" : device.name, @"route" : routeSpoken}]];
        NSString *words = [route[@"moving_label"] isKindOfClass:NSString.class] ? route[@"moving_label"] : nil;
        if (words != nil) {
            [movingLines addObject:[s text:@"you.route.device" values:@{@"device" : device.name, @"route" : words}]];
            for (NSNumber *method in device.moving)
                if (![moving containsObject:method]) [moving addObject:method];
        }
    }
    *spoken = said.count ? [said componentsJoinedByString:@"; "] : nil;
    NSDictionary *route = [self routeForLiveMethod:worst];
    if (route == nil) {
        BOOL others = NO;
        for (SZFriendsDeviceFacts *device in self.devices.computers) others = others || !device.thisComputer;
        NSString *label = [self youOthersText:others ? @"you.route.none_connected" : @"you.route.alone" values:@{}];
        *spoken = [s spokenFragment:label];
        return @{@"kind" : @"offline", @"method" : [NSNull null], @"label" : label};
    }
    NSMutableDictionary *result = [route mutableCopy];
    result[@"label"] = [lines componentsJoinedByString:@"\n"];
    // What carries data with that computer, drawn on the row as a friend's.
    for (NSString *key in @[ @"carried", @"vpn" ]) {
        if (worstRoute[key] != nil) result[key] = worstRoute[key];
    }
    // And what moves with any of them, among the icons and in their colours.
    if (movingLines.count) {
        NSMutableArray *carried = [result[@"carried"] isKindOfClass:NSArray.class] ? [result[@"carried"] mutableCopy]
                                                                                    : [NSMutableArray array];
        if (carried.count == 0) [carried addObject:[self routeMethodName:worst]];
        NSMutableArray *names = [NSMutableArray array];
        for (NSNumber *method in @[ @(SZFriendsRouteMethodLAN), @(SZFriendsRouteMethodPeerToPeerWiFi),
                                    @(SZFriendsRouteMethodInternet), @(SZFriendsRouteMethodBluetooth),
                                    @(SZFriendsRouteMethodRelay) ]) {
            if (![moving containsObject:method]) continue;
            id name = [self routeMethodName:(SZFriendsRouteMethod)method.integerValue];
            if (![carried containsObject:name]) [carried addObject:name];
            [names addObject:name];
        }
        result[@"carried"] = carried;
        if (result[@"vpn"] == nil) result[@"vpn"] = [NSNull null];
        result[@"moving"] = names;
        result[@"moving_label"] = [movingLines componentsJoinedByString:@"\n"];
    }
    return result;
}

- (NSDictionary<NSString *, id> *)rowForDevice:(SZFriendsDeviceFacts *)device
                                       removed:(BOOL)removed
                                           now:(NSDate *)now {
    SZFriendsStrings *s = self.strings;
    NSString *last, *spoken, *state = @"not_connected", *spokenKey = @"devices.accessibility.seen";
    if (device.thisComputer) {
        last = [s text:@"devices.last.this_computer"];
        state = @"connected";
        spokenKey = @"devices.accessibility.this_computer";
    } else if (device.connected) {
        last = [s text:@"devices.last.now"];
        state = @"connected";
        spokenKey = @"devices.accessibility.now";
    } else if (device.lastSeenAt == nil) {
        last = [s text:@"devices.last.never"];
        state = @"never_connected";
        spokenKey = @"devices.accessibility.never";
    } else {
        NSTimeInterval ago = MAX(0, [now timeIntervalSinceDate:device.lastSeenAt]);
        NSInteger minutes = MAX((NSInteger)1, (NSInteger)floor(ago / 60));
        if (ago < 3600) {
            last = [s text:@"devices.last.minutes" count:minutes values:nil];
            spoken = [s text:@"devices.last.minutes.spoken" count:minutes values:nil];
        } else {
            last = [s timeLabelForDate:device.lastSeenAt now:now];
            spoken = [s timeAccessibilityLabelForDate:device.lastSeenAt now:now];
        }
    }
    NSString *system = [s deviceSystemLabel:device.system];
    NSDictionary *values = @{@"name" : device.name, @"system" : system, @"last" : last, @"device" : device.name};
    NSMutableDictionary *said = [values mutableCopy];
    said[@"last"] = spoken ?: last;
    id remove = [NSNull null];
    if (!device.thisComputer && !removed) {
        NSMutableDictionary *action = [self action:@"revoke_device" label:[s text:@"devices.remove"]
                                             style:@"destructive"];
        action[@"device_id"] = device.deviceID;
        action[@"confirm"] = [self confirmWithTitle:@"devices.remove.confirm.title"
                                               body:@"devices.remove.confirm.body"
                                       confirmLabel:@"devices.remove.confirm.button"
                                             values:values
                                        destructive:YES];
        remove = action;
    }
    id rename = device.thisComputer && !removed ? @{
        @"label" : [s text:@"devices.rename.label"],
        @"placeholder" : [s text:@"devices.rename.placeholder"],
        @"button_label" : [s text:@"devices.rename.button"],
        @"max_bytes" : @(SZFriendsDeviceNameMaxBytes)
    } : [NSNull null];
    return @{
        @"device_id" : device.deviceID,
        @"name" : device.name,
        @"system" : system,
        @"last_connected" : last,
        @"detail" : [s text:@"devices.detail" values:values],
        @"this_computer" : SZFriendsBool(device.thisComputer),
        @"state" : state,
        @"route" : [self routeForDevice:device],
        @"accessibility_label" : [s text:spokenKey values:said],
        @"rename" : rename,
        @"remove" : remove
    };
}

- (NSDictionary<NSString *, id> *)devicesSectionWithFacts:(SZFriendsDevicesFacts *)facts now:(NSDate *)now {
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    BOOL phones = NO;
    for (SZFriendsDeviceFacts *device in facts.computers) {
        [rows addObject:[self rowForDevice:device removed:facts.removed now:now]];
        phones = phones || [self.strings isPhoneSystem:device.system];
    }
    // "Your computers and phones" once one of them is a phone: the heading names what the rows are.
    NSString *title = [self.strings text:phones ? @"devices.title.phones" : @"devices.title"];
    return @{@"title" : title, @"add" : [self addDeviceWithFacts:facts],
             @"rows" : rows};
}

// How to add another computer or phone, said from this one: what to do there, the ID to type, and Approve here.
- (id)addDeviceWithFacts:(SZFriendsDevicesFacts *)facts {
    if (facts.removed || facts.friendsID.length == 0) return [NSNull null];
    SZFriendsStrings *s = self.strings;
    return @{
        @"title" : [s text:@"devices.add.title"],
        @"steps" : @[
            [s text:@"devices.add.step.open"],
            [s text:@"devices.add.step.id" values:@{@"id" : [s displayID:facts.friendsID]}],
            [s text:@"devices.add.step.approve"]
        ],
        @"friends_id" : facts.friendsID
    };
}

#pragma mark - Using an existing profile here

// The button that offers the person's existing profile here (PROTOCOL.md § Joining, Offering it): the join view at
// once while this computer has nobody to lose, else Reset Friends first, with a confirmation that says what goes, and
// the join view after it (`then`, which the view keeps to itself).
- (nullable NSDictionary<NSString *, id> *)joinOfferActionWithStyle:(NSString *)style {
    SZFriendsDevicesFacts *facts = self.devices;
    if (facts == nil || facts.removed || !(facts.joinOffered || facts.joinReplaces)) return nil;
    NSString *label = [self.strings text:@"join.offer.action"];
    if (facts.joinOffered) return [self action:@"open_join" label:label style:style];
    NSMutableDictionary *action = [self action:@"reset_friends" label:label style:style];
    action[@"confirm"] = [self confirmWithTitle:@"join.offer.confirm.title"
                                           body:[self deletionBodyKey:@"join.offer.confirm.body"]
                                   confirmLabel:@"join.offer.confirm.button"
                                         values:@{@"id" : [self.strings displayID:facts.friendsID ?: @""]}
                                    destructive:YES];
    action[@"then"] = @"open_join";
    return action;
}

- (nullable NSDictionary<NSString *, id> *)settingsJoin {
    NSDictionary *action = [self joinOfferActionWithStyle:@"secondary"];
    if (action == nil) return nil;
    return @{@"label" : [self.strings text:@"settings.join.label"], @"note" : [self.strings text:@"join.offer.note"],
             @"action" : action};
}

#pragma mark - The list

- (NSDictionary<NSString *, id> *)removedBlock {
    NSMutableDictionary *action = [self action:@"reset_friends" label:[self.strings text:@"device_removed.action"]
                                         style:@"primary"];
    action[@"confirm"] = [self confirmWithTitle:@"device_removed.confirm.title"
                                           body:@"device_removed.confirm.body"
                                   confirmLabel:@"device_removed.confirm.button"
                                         values:nil
                                    destructive:YES];
    return @{@"title" : [self.strings text:@"device_removed.title"],
             @"body" : [self.strings text:@"device_removed.body"], @"action" : action};
}

- (id)dropRefusalOnRemovedComputer {
    BOOL drops = [self.audience.capabilities containsObject:@"drop.files"];
    return drops ? [self.strings text:@"device_removed.drop_refusal"] : [NSNull null];
}

// The person's own avatar, exactly as the list's footer draws it.
- (NSDictionary<NSString *, id> *)ownAvatarForYou:(SZFriendsPersonFacts *)you {
    NSString *name = [you.name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [self avatarForPicture:you.picture seed:you.friendsID ?: SZFriendsYouID
                      displayName:name.length ? name : (you.friendsID ?: @"")];
}

// What the You row says of its newest item: the message's words or the file's name.
- (nullable NSString *)youPreviewText:(nullable SZFriendsItemFacts *)item {
    if (item.kind == SZFriendsItemFactsKindTransfer) return item.fileName.length ? item.fileName : nil;
    if (item.kind != SZFriendsItemFactsKindMessage) return nil;
    NSString *text = [item.text stringByReplacingOccurrencesOfString:@"￼" withString:@""];
    NSArray *lines = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    text = [[lines componentsJoinedByString:@" "]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return text.length ? text : nil;
}

- (NSDictionary<NSString *, id> *)youRowWithNow:(NSDate *)now mentions:(BOOL)mentions {
    SZFriendsStrings *s = self.strings;
    SZFriendsDevicesFacts *facts = self.devices;
    SZFriendsPersonFacts *you = facts.you;
    NSString *preview = [self youPreviewText:facts.youPreview];
    NSString *time = [s timeLabelForDate:you.lastInteractionAt now:now];
    NSString *spoken = preview ? [s text:@"you.row.accessibility"
                                   values:@{@"preview" : preview,
                                            @"time" : [s timeAccessibilityLabelForDate:you.lastInteractionAt now:now]}]
                               : [s text:@"you.row.accessibility.empty"];
    NSString *spokenRoute = nil;
    NSDictionary *route = [self youRouteSpoken:&spokenRoute];
    if (spokenRoute.length) spoken = [NSString stringWithFormat:@"%@, %@", spoken, spokenRoute];
    BOOL drops = [self.audience.capabilities containsObject:@"drop.files"] ||
                 [self.audience.capabilities containsObject:@"send.files"];
    NSMutableDictionary *row = [@{
        @"conversation_id" : SZFriendsYouID,
        @"kind" : @"you",
        @"avatar" : [self ownAvatarForYou:you],
        @"title" : [s text:@"you.title"],
        @"subtitle" : preview ?: [s text:@"you.subtitle.empty"],
        @"time_label" : time,
        @"route" : route,
        @"unread" : SZFriendsBool(you.unreadCount > 0),
        @"waiting" : [NSNull null],
        @"blocked" : @NO,
        @"id_confirmed" : @NO,
        @"id_confirmed_label" : [NSNull null],
        @"style" : @"normal",
        @"drop_label" : drops && !facts.removed ? [self youOthersText:@"you.drop_label" values:@{}] : [NSNull null],
        @"drop_refusal" : facts.removed ? [self dropRefusalOnRemovedComputer] : [NSNull null],
        @"accessibility_label" : spoken,
        @"actions" : @[]
    } mutableCopy];
    if (mentions) row[@"mentionable"] = @NO; // nobody mentions themselves
    if ([self.audience.capabilities containsObject:@"list.menu"]) row[@"menu"] = @[]; // nothing to remove
    return [self row:row foundWithMethods:nil]; // this computer is found nowhere
}

- (NSDictionary<NSString *, id> *)listWithDevices:(NSDictionary<NSString *, id> *)list
                                           people:(NSArray<SZFriendsPersonFacts *> *)people
                                            query:(NSString *)query
                                              now:(NSDate *)now {
    SZFriendsDevicesFacts *facts = self.devices;
    if (facts == nil) return list;
    NSMutableDictionary *result = [list mutableCopy];
    result[@"state"] = facts.removed ? @"device_removed" : @"normal";
    result[@"removed"] = facts.removed ? [self removedBlock] : [NSNull null];
    if (facts.removed || result[@"join_requests"] == nil) result[@"join_requests"] = @[];
    NSMutableDictionary<NSString *, NSDate *> *latest = [NSMutableDictionary dictionary];
    for (SZFriendsPersonFacts *person in people) latest[person.conversationID] = person.lastInteractionAt;
    NSMutableArray *rows = [NSMutableArray array];
    BOOL mentions = NO;
    for (NSDictionary *base in list[@"rows"]) {
        NSMutableDictionary *row = [base mutableCopy];
        row[@"kind"] = @"person";
        mentions = mentions || row[@"mentionable"] != nil;
        if (facts.removed) {
            row[@"drop_label"] = [NSNull null];
            row[@"drop_refusal"] = [self dropRefusalOnRemovedComputer];
        }
        [rows addObject:row];
    }
    SZFriendsPersonFacts *you = facts.you;
    NSString *youTitle = [self.strings text:@"you.title"];
    if (you != nil && [self name:youTitle friendsID:nil matchesQuery:query ?: @""]) {
        // Among the others by latest interaction, as every row is.
        NSUInteger index = 0;
        while (index < rows.count && [latest[rows[index][@"conversation_id"]] compare:you.lastInteractionAt] ==
                                         NSOrderedDescending) {
            index++;
        }
        [rows insertObject:[self youRowWithNow:now mentions:mentions] atIndex:index];
        result[@"empty"] = [NSNull null];
    }
    result[@"rows"] = rows;
    // On the list while the name prompt shows, and while this computer has nobody in Friends: where someone setting
    // up a new computer looks first, even once they chose a name.
    NSDictionary *offer = [self joinOfferActionWithStyle:@"link"];
    BOOL prompt = [result[@"name_prompt"] isKindOfClass:[NSDictionary class]];
    result[@"join"] = offer && (prompt || facts.joinOffered)
                          ? @{@"note" : [self.strings text:@"join.offer.note"], @"action" : offer}
                          : [NSNull null];
    return result;
}

#pragma mark - Conversations

- (BOOL)isYou:(SZFriendsPersonFacts *)person {
    return [person.conversationID isEqualToString:SZFriendsYouID];
}

- (NSDictionary<NSString *, id> *)conversationWithDevices:(NSDictionary<NSString *, id> *)conversation
                                                   person:(SZFriendsPersonFacts *)person {
    SZFriendsDevicesFacts *facts = self.devices;
    if (facts == nil) return conversation;
    SZFriendsStrings *s = self.strings;
    NSMutableDictionary *result = [conversation mutableCopy];
    NSMutableDictionary *composer = [conversation[@"composer"] mutableCopy];
    if ([self isYou:person]) {
        // How the other computers are connected, drawn after the subtitle as on the You row (ADR 0027 § 4).
        NSString *spokenRoute = nil;
        NSDictionary *route = [self youRouteSpoken:&spokenRoute];
        NSString *spoken = [self youOthersText:@"you.header.accessibility" values:@{}];
        if (spokenRoute.length) spoken = [NSString stringWithFormat:@"%@, %@", spoken, spokenRoute];
        result[@"header"] = @{
            @"title" : [s text:@"you.title"],
            @"subtitle" : [self youOthersText:@"you.header.subtitle" values:@{}],
            @"route" : route,
            @"avatar" : [self ownAvatarForYou:person],
            @"details_available" : @NO,
            @"accessibility_label" : spoken
        };
        result[@"request"] = [NSNull null];
        composer[@"placeholder"] = [s text:@"you.composer.placeholder"];
        // The note shows only while something here has not reached every computer yet.
        BOOL waiting = NO;
        for (NSDictionary *item in conversation[@"items"]) {
            if (![item[@"direction"] isEqual:@"out"]) continue;
            id status = item[@"status"];
            BOOL message = [status isKindOfClass:NSDictionary.class] && [status[@"state"] isEqual:@"queued"];
            BOOL file = [item[@"kind"] isEqual:@"transfer"] &&
                        ([item[@"state"] isEqual:@"queued"] || [item[@"state"] isEqual:@"sending"]);
            waiting = waiting || message || file;
        }
        composer[@"note"] = waiting ? [self youOthersText:@"you.composer.note.waiting"
                                                   values:@{@"apps" : [s text:@"apps.with_friends"]}]
                                    : [NSNull null];
    }
    if (facts.removed) {
        // Chats stay readable; nothing is sent from here any more.
        composer[@"visible"] = @NO;
        composer[@"enabled"] = @NO;
        composer[@"accepts_drops"] = @NO;
    }
    result[@"composer"] = composer;
    return result;
}

- (nullable NSDictionary<NSString *, id> *)youStatusForMessage:(SZFriendsItemFacts *)item
                                                        person:(SZFriendsPersonFacts *)person {
    if (self.devices == nil || ![self isYou:person] || !item.outgoing || item.kind != SZFriendsItemFactsKindMessage) {
        return nil;
    }
    BOOL everywhere = [self.devices.youItemsEverywhere containsObject:item.itemID];
    NSString *state = everywhere ? @"delivered" : @"queued";
    NSString *label = [self youOthersText:[@"you.status." stringByAppendingString:state] values:@{}];
    return @{@"state" : state, @"label" : label};
}

#pragma mark - Files

- (NSDictionary<NSString *, id> *)progressWithFraction:(double)fraction {
    long percent = MIN(100L, MAX(0L, (long)floor(fraction * 100.0)));
    return @{
        @"fraction" : @(percent / 100.0),
        @"determinate" : @YES,
        @"accessibility_label" : [self.strings text:@"transfer.progress.copying"
                                             values:@{@"percent" : [NSString stringWithFormat:@"%ld", percent]}]
    };
}

// You's words about the person's other computers: `key` with ".one" and the name of the only other one in `device`,
// else ".phones" once one of them is a phone or tablet, or `key` (the Rust core says ".phone" on a phone).
- (NSString *)youOthersKey:(NSString *)key device:(NSString *_Nullable *_Nullable)device {
    NSArray<SZFriendsDeviceFacts *> *computers = self.devices.computers;
    SZFriendsDeviceFacts *only = nil;
    NSUInteger others = 0;
    BOOL phones = NO;
    for (SZFriendsDeviceFacts *computer in computers) {
        phones = phones || [self.strings isPhoneSystem:computer.system];
        if (computer.thisComputer) continue;
        others++;
        only = computer;
    }
    if (others == 1) {
        if (device) *device = only.name ?: @"";
        return [key stringByAppendingString:@".one"];
    }
    return phones ? [key stringByAppendingString:@".phones"] : key;
}

- (NSString *)youOthersText:(NSString *)key values:(NSDictionary<NSString *, NSString *> *)values {
    NSString *device = nil;
    NSString *picked = [self youOthersKey:key device:&device];
    NSMutableDictionary *all = [values mutableCopy];
    all[@"device"] = device ?: @"";
    return [self.strings text:picked values:all];
}

- (NSDictionary<NSString *, id> *)transferWithDevices:(NSDictionary<NSString *, id> *)transfer
                                                 item:(SZFriendsItemFacts *)item
                                               person:(SZFriendsPersonFacts *)person {
    SZFriendsDevicesFacts *facts = self.devices;
    if (facts == nil) return transfer;
    SZFriendsStrings *s = self.strings;
    NSString *transferID = transfer[@"transfer_id"];
    SZFriendsDeviceFileFacts *file = transferID ? facts.files[transferID] : nil;
    BOOL you = [self isYou:person] && item.outgoing;
    if (file == nil && !you) return transfer;
    NSDictionary *fileInfo = transfer[@"file"];
    NSMutableDictionary<NSString *, NSString *> *values = [@{
        // "{sender} sent" says "You sent" for the person's own file (one of theirs copying from another computer).
        @"sender" : item.outgoing ? [s text:@"you.title"] : [self titleForPerson:person],
        @"file" : fileInfo[@"name"] ?: @"",
        @"kind" : fileInfo[@"kind_label"] ?: @"",
        @"size" : fileInfo[@"size_label"] ?: @"",
        @"device" : file.deviceName ?: @"",
        @"apps" : [s text:@"apps.with_friends"]
    } mutableCopy];
    // For a You file here, the other computer its words name, when there is one.
    if (file == nil) {
        NSString *other = nil;
        [self youOthersKey:@"you.transfer.status.delivered" device:&other];
        values[@"device"] = other ?: @"";
    }
    NSMutableDictionary *result = [transfer mutableCopy];
    NSString *state, *status;
    NSString *spokenKey = item.outgoing ? @"devices.spoken.transfer.out" : @"devices.spoken.transfer.in";
    id progress = [NSNull null];
    NSArray *actions = @[ [self action:@"cancel_transfer" label:[s text:@"static.cancel"] style:@"link"] ];
    NSDictionary *route = nil;
    NSString *note = nil;
    double fraction = file ? file.fraction : [facts.youCopying[transferID] doubleValue];
    long percent = MIN(100L, MAX(0L, (long)floor(fraction * 100.0)));
    values[@"percent"] = [NSString stringWithFormat:@"%ld", percent];
    if (you && item.changedSinceSent && !(file != nil && file.fetching)) {
        // Here, changed since it was sent: it opens here, and the line says what changed rather than where else it is.
        state = @"delivered";
        status = [s text:@"you.transfer.status.changed"];
        actions = transfer[@"actions"] ?: @[];
    } else if (file != nil && !file.fetching) {
        state = @"on_device";
        status = [s text:@"transfer.status.on_device" values:values];
        actions = @[ [self action:@"fetch_from_device" label:[s text:@"transfer.action.fetch"] style:@"primary"] ];
    } else if (file != nil && file.holderConnected) {
        state = @"fetching";
        status = [s text:@"transfer.status.fetching" values:values];
        progress = [self progressWithFraction:fraction];
        spokenKey = @"devices.spoken.transfer.fetching";
        // The route it comes by, as a friend's conversation header shows it, and on a slow route the time it takes
        // when one can be told (as a friend's transfer says it; no rate is measured for these copies).
        route = [self routeForLiveMethod:file.routeMethod];
        if ([s estimateBytesPerSecond:0 route:file.routeMethod] > 0) {
            uint64_t size = [fileInfo[@"size_bytes"] unsignedLongLongValue];
            uint64_t remaining = size - MIN(size, (uint64_t)(MIN(MAX(fraction, 0.0), 1.0) * (double)size));
            note = [s transferEstimateForRemainingBytes:remaining bytesPerSecond:0 route:file.routeMethod];
        }
    } else if (file != nil) {
        state = @"fetching";
        status = [s text:s.reachesOnline ? @"transfer.status.fetch_waiting.online" : @"transfer.status.fetch_waiting"
                  values:values];
    } else if ([transfer[@"state"] isEqual:@"failed"] || [transfer[@"state"] isEqual:@"cancelled"]) {
        return transfer; // a You file that will not go keeps its own words
    } else if (facts.youCopying[transferID] != nil) {
        state = @"sending";
        status = [s text:[self youOthersKey:@"you.transfer.status.sending" device:NULL] values:values];
        progress = [self progressWithFraction:fraction];
        spokenKey = [self youOthersKey:@"you.transfer.spoken.sending" device:NULL];
    } else if ([facts.youItemsEverywhere containsObject:item.itemID] ||
               [facts.youItemsListed containsObject:item.itemID]) {
        BOOL held = [facts.youItemsEverywhere containsObject:item.itemID]; // else listed there, with Download here
        state = @"delivered";
        status = [s text:[self youOthersKey:held ? @"you.transfer.status.delivered" : @"you.transfer.status.listed"
                                     device:NULL]
                  values:values];
        // Nothing left to stop: Open and Show where the copy is here, else nothing.
        actions = item.localPath.length ? transfer[@"actions"] : @[];
    } else {
        state = @"queued";
        status = [s text:[self youOthersKey:@"you.transfer.status.queued" device:NULL] values:values];
        spokenKey = @"you.transfer.spoken.queued";
    }
    // Said inside a sentence, except where the template makes it a sentence of its own; the template ends it.
    NSString *said = [spokenKey isEqualToString:@"you.transfer.spoken.queued"] ? status : [s spokenFragment:status];
    values[@"status"] = [said hasSuffix:@"."] ? [said substringToIndex:said.length - 1] : said;
    result[@"state"] = state;
    result[@"status_label"] = status;
    result[@"progress"] = progress;
    result[@"route_note"] = note ?: [NSNull null];
    if (route != nil) result[@"route"] = route;
    result[@"actions"] = actions;
    result[@"accessibility_label"] = [s text:spokenKey values:values];
    return result;
}

@end
