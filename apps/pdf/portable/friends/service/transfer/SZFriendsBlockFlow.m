// The receiver's assembly and the sender's serving of a transfer by blocks (SZFriendsBlockFlow.h).

#import "service/transfer/SZFriendsBlockFlow.h"

#import <sodium.h>

static BOOL SZFriendsLeafMatches(uint32_t block, NSData *data, NSData *leaves) {
    uint8_t leaf[32];
    SZFriendsTreeLeaf(block, data.bytes, data.length, leaf);
    return (NSUInteger)block * 32 + 32 <= leaves.length &&
           sodium_memcmp(leaf, (const uint8_t *)leaves.bytes + (NSUInteger)block * 32, 32) == 0;
}

// One block partly received: its bytes and the intervals of it that arrived.
@interface SZFriendsPartialBlock : NSObject
@property(nonatomic, strong) NSMutableData *data;
@property(nonatomic, strong) NSMutableArray<NSValue *> *covered; // NSRange, sorted and merged
@end

@implementation SZFriendsPartialBlock
// Whether `range` lies inside one received interval.
- (BOOL)has:(NSRange)range {
    for (NSValue *value in _covered) {
        NSRange covered = value.rangeValue;
        if (covered.location <= range.location && NSMaxRange(range) <= NSMaxRange(covered)) return YES;
    }
    return NO;
}
- (NSUInteger)filled {
    NSUInteger total = 0;
    for (NSValue *range in _covered) total += range.rangeValue.length;
    return total;
}
- (void)cover:(NSRange)range {
    [_covered addObject:[NSValue valueWithRange:range]];
    [_covered sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
        return a.rangeValue.location < b.rangeValue.location   ? NSOrderedAscending
               : a.rangeValue.location > b.rangeValue.location ? NSOrderedDescending
                                                               : NSOrderedSame;
    }];
    NSMutableArray<NSValue *> *merged = [NSMutableArray array];
    for (NSValue *value in _covered) {
        NSRange next = value.rangeValue;
        NSRange last = merged.lastObject.rangeValue;
        if (merged.count && next.location <= NSMaxRange(last)) {
            merged[merged.count - 1] = [NSValue valueWithRange:NSUnionRange(last, next)];
        } else {
            [merged addObject:value];
        }
    }
    _covered = merged;
}
@end

@implementation SZFriendsBlockAssembly {
    NSMutableData *_gathered; // leaves received so far, before they check
    BOOL _leavesChecked;
    NSMutableDictionary<NSNumber *, SZFriendsPartialBlock *> *_partial;
    uint64_t _partialBytes;
    NSMutableIndexSet *_arrived; // pieces arrived whole in blocks not yet complete, not yet in a HAVE
}

static const NSUInteger SZFriendsPieceBytes = 1u << 14;

NSData *SZFriendsIndexesAsRanges(NSIndexSet *indexes) {
    NSMutableData *pairs = [NSMutableData data];
    [indexes enumerateRangesUsingBlock:^(NSRange range, BOOL *stop) {
        (void)stop;
        uint32_t pair[2] = {(uint32_t)range.location, (uint32_t)range.length};
        [pairs appendBytes:pair length:sizeof pair];
    }];
    return pairs;
}

- (instancetype)initWithGeometry:(SZFriendsBlockGeometry)geometry root:(NSData *)root {
    if ((self = [super init])) {
        _geometry = geometry;
        _root = [root copy];
        _gathered = [NSMutableData data];
        _complete = [[SZFriendsBlockSet alloc] initWithCount:geometry.blocks];
        _partial = [NSMutableDictionary dictionary];
        _arrived = [NSMutableIndexSet indexSet];
    }
    return self;
}

+ (instancetype)resumedWithGeometry:(SZFriendsBlockGeometry)geometry
                               root:(NSData *)root
                             leaves:(NSData *)leaves
                           complete:(SZFriendsBlockSet *)complete {
    if (![SZFriendsTreeRootOfLeaves(geometry, leaves) isEqualToData:root] || complete.blockCount != geometry.blocks) {
        return nil;
    }
    SZFriendsBlockAssembly *assembly = [[self alloc] initWithGeometry:geometry root:root];
    assembly->_gathered = [leaves mutableCopy];
    assembly->_leavesChecked = YES;
    assembly->_complete = [complete copy];
    return assembly;
}

- (NSData *)leaves {
    return _leavesChecked ? _gathered : nil;
}

- (BOOL)acceptHashes:(NSData *)hashes index:(uint32_t)index done:(BOOL *)done {
    *done = NO;
    if (hashes.length == 0 || hashes.length % 32 != 0) return NO;
    uint64_t end = (uint64_t)index + hashes.length / 32;
    if (end > _geometry.blocks) return NO;
    if (_leavesChecked) {
        // Sent again at the start of a later session: they must be the ones already checked.
        return [[_gathered subdataWithRange:NSMakeRange((NSUInteger)index * 32, hashes.length)] isEqualToData:hashes];
    }
    if (index == 0) _gathered.length = 0;
    if ((NSUInteger)index * 32 != _gathered.length) return NO;
    [_gathered appendData:hashes];
    if (_gathered.length < (NSUInteger)_geometry.blocks * 32) return YES;
    if (![SZFriendsTreeRootOfLeaves(_geometry, _gathered) isEqualToData:_root]) {
        _gathered.length = 0;
        return NO;
    }
    _leavesChecked = YES;
    *done = YES;
    // An empty file is one empty block: complete as soon as its leaf checks.
    if (_geometry.size == 0 && SZFriendsLeafMatches(0, [NSData data], _gathered)) [_complete insert:0];
    return YES;
}

- (SZFriendsPartOutcome)acceptPart:(NSData *)data offset:(uint64_t)offset block:(uint32_t *)blockOut
                              data:(NSData **)blockData {
    if (!_leavesChecked || data.length == 0) return SZFriendsPartRefused;
    uint64_t end = offset + data.length;
    if (end < offset || end > _geometry.size) return SZFriendsPartRefused;
    uint32_t block = (uint32_t)(offset >> _geometry.shift);
    if ((uint32_t)((end - 1) >> _geometry.shift) != block) return SZFriendsPartRefused;
    if ([_complete contains:block]) return SZFriendsPartLate;
    uint64_t blockOffset = 0;
    NSUInteger blockLength = 0;
    SZFriendsGeometrySpan(_geometry, block, &blockOffset, &blockLength);
    SZFriendsPartialBlock *partial = _partial[@(block)];
    if (partial == nil) {
        if (_partial.count >= SZFriendsBlocksInFlightMax || _partialBytes + blockLength > SZFriendsBytesInFlightMax) {
            return SZFriendsPartRefused;
        }
        partial = [[SZFriendsPartialBlock alloc] init];
        partial.data = [NSMutableData dataWithLength:blockLength];
        partial.covered = [NSMutableArray array];
        _partial[@(block)] = partial;
        _partialBytes += blockLength;
    }
    NSRange range = NSMakeRange((NSUInteger)(offset - blockOffset), data.length);
    [partial.data replaceBytesInRange:range withBytes:data.bytes];
    [partial cover:range];
    // Every piece this part touches that is whole now goes in the next HAVE's Pieces (§ 3), new or not: a piece sent
    // again (its first HAVE went with a lane that was cut) is acknowledged again, or the sender, which never resends
    // an acknowledged piece but waits for this one, would wait forever. Parts do not overlap otherwise, so each piece
    // is reported once.
    NSUInteger firstPiece = (NSUInteger)(blockOffset / SZFriendsPieceBytes);
    for (NSUInteger p = range.location / SZFriendsPieceBytes * SZFriendsPieceBytes; p < NSMaxRange(range);
         p += SZFriendsPieceBytes) {
        if ([partial has:NSMakeRange(p, MIN(SZFriendsPieceBytes, blockLength - p))]) {
            [_arrived addIndex:firstPiece + p / SZFriendsPieceBytes];
        }
    }
    if (partial.filled < blockLength) return SZFriendsPartPending;
    [_partial removeObjectForKey:@(block)];
    _partialBytes -= blockLength;
    *blockOut = block;
    if (!SZFriendsLeafMatches(block, partial.data, _gathered)) return SZFriendsPartCorrupt;
    [_complete insert:block];
    *blockData = partial.data;
    return SZFriendsPartComplete;
}

- (void)unwritten:(uint32_t)block {
    [_complete remove:block];
}

- (BOOL)markComplete:(uint32_t)block {
    SZFriendsPartialBlock *partial = _partial[@(block)];
    if (partial != nil) {
        _partialBytes -= partial.data.length;
        [_partial removeObjectForKey:@(block)];
    }
    if ([_complete contains:block]) return NO;
    [_complete insert:block];
    return YES;
}

- (void)dropPartial {
    [_partial removeAllObjects];
    _partialBytes = 0;
    [_arrived removeAllIndexes];
}

- (NSUInteger)partialCount {
    return _partial.count;
}

- (uint64_t)partialArrivedBytes {
    uint64_t bytes = 0;
    for (SZFriendsPartialBlock *partial in _partial.allValues) bytes += partial.filled;
    return bytes;
}

- (NSData *)missingBlocksBesidesPartial {
    SZFriendsBlockSet *wanted = [_complete copy];
    for (NSNumber *block in _partial) [wanted insert:block.unsignedIntValue];
    return wanted.missingRanges;
}

- (NSData *)missingPieces {
    NSMutableIndexSet *pieces = [NSMutableIndexSet indexSet];
    for (NSNumber *key in _partial) {
        uint32_t block = key.unsignedIntValue;
        SZFriendsPartialBlock *partial = _partial[key];
        uint64_t offset = 0;
        NSUInteger length = 0;
        SZFriendsGeometrySpan(_geometry, block, &offset, &length);
        NSUInteger first = (NSUInteger)(offset / SZFriendsPieceBytes);
        for (NSUInteger start = 0; start < length; start += SZFriendsPieceBytes) {
            if (![partial has:NSMakeRange(start, MIN(SZFriendsPieceBytes, length - start))]) {
                [pieces addIndex:first + start / SZFriendsPieceBytes];
            }
        }
    }
    return SZFriendsIndexesAsRanges(pieces);
}

- (NSData *)takeArrivedPieces {
    uint8_t shift = _geometry.shift - 14;
    NSMutableIndexSet *pieces = [NSMutableIndexSet indexSet];
    [_arrived enumerateIndexesUsingBlock:^(NSUInteger p, BOOL *stop) {
        (void)stop;
        if (![self->_complete contains:(uint32_t)(p >> shift)]) [pieces addIndex:p];
    }];
    [_arrived removeAllIndexes];
    return SZFriendsIndexesAsRanges(pieces);
}

@end

@implementation SZFriendsBlockServe {
    NSData *_transferID;
    NSData *_leaves;
    NSMutableIndexSet *_queue;
    NSMutableIndexSet *_inFlight;
    SZFriendsBlockSet *_acknowledged;
    NSData *_currentData;
    uint32_t _currentBlock;
    // Byte ranges of the current block still to send (NSRange): the whole block, or the pieces asked of it; whether it
    // is sent whole (in the window) rather than by pieces.
    NSMutableArray<NSValue *> *_runs;
    BOOL _currentWhole;
    // Pieces asked of blocks not queued whole (a pull asking by slices), by block.
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *_pieces;
    NSUInteger _partBytes;
    uint64_t _windowBytes;
}

- (instancetype)initWithTransferID:(NSData *)transferID
                          geometry:(SZFriendsBlockGeometry)geometry
                            leaves:(NSData *)leaves
                         partBytes:(NSUInteger)partBytes
                       windowBytes:(uint64_t)windowBytes {
    if ((self = [super init])) {
        _transferID = [transferID copy];
        _geometry = geometry;
        _leaves = [leaves copy];
        _queue = [NSMutableIndexSet indexSet];
        _inFlight = [NSMutableIndexSet indexSet];
        _runs = [NSMutableArray array];
        _pieces = [NSMutableDictionary dictionary];
        _acknowledged = [[SZFriendsBlockSet alloc] initWithCount:geometry.blocks];
        _partBytes = MIN(MAX(partBytes, (NSUInteger)1), SZFriendsPartBytesMax);
        _windowBytes = MIN(MAX(windowBytes, 2ull << geometry.shift), SZFriendsBytesInFlightMax);
    }
    return self;
}

- (NSArray<SZFriendsFrame *> *)hashesFrames {
    return SZFriendsHashesFrames(_transferID, _leaves);
}

- (BOOL)want:(NSData *)ranges {
    if (![_acknowledged fitsRanges:ranges]) return NO;
    const uint32_t *pairs = ranges.bytes;
    for (NSUInteger i = 0; i < ranges.length / 8; i++) {
        for (uint64_t block = pairs[2 * i]; block < (uint64_t)pairs[2 * i] + pairs[2 * i + 1]; block++) {
            [_inFlight removeIndex:(NSUInteger)block];
            [_acknowledged remove:(uint32_t)block];
            [_pieces removeObjectForKey:@(block)];
            if (_currentData == nil || _currentBlock != block || !_currentWhole) [_queue addIndex:(NSUInteger)block];
        }
    }
    return YES;
}

- (void)wantAll {
    [self want:SZFriendsRange(0, _geometry.blocks)];
}

- (BOOL)have:(NSData *)ranges {
    if (![_acknowledged fitsRanges:ranges]) return NO;
    const uint32_t *pairs = ranges.bytes;
    for (NSUInteger i = 0; i < ranges.length / 8; i++) {
        for (uint64_t block = pairs[2 * i]; block < (uint64_t)pairs[2 * i] + pairs[2 * i + 1]; block++) {
            [_inFlight removeIndex:(NSUInteger)block];
            [_queue removeIndex:(NSUInteger)block];
            [_pieces removeObjectForKey:@(block)];
            [_acknowledged insert:(uint32_t)block];
            // Its parts not yet sent go no further: on Bluetooth the rest of a block is seconds of the radio, which
            // went on after the other side stopped the copy or took the block from elsewhere (2026-12-04).
            if (_currentData != nil && _currentBlock == block) {
                _currentData = nil;
                [_runs removeAllObjects];
            }
        }
    }
    return YES;
}

- (uint32_t)pieceCount {
    uint64_t pieces = (_geometry.size + (1ull << SZFriendsPieceShift) - 1) >> SZFriendsPieceShift;
    return (uint32_t)MAX(pieces, 1);
}

- (NSRange)piecesOfBlock:(uint32_t)block {
    uint64_t per = 1ull << (_geometry.shift - SZFriendsPieceShift), all = [self pieceCount];
    uint64_t start = MIN(block * per, all), end = MIN((block + 1) * per, all);
    return NSMakeRange((NSUInteger)start, (NSUInteger)(end - start));
}

- (BOOL)fitsPieces:(NSData *)pieces {
    const uint32_t *pairs = pieces.bytes;
    for (NSUInteger i = 0; i < pieces.length / 8; i++) {
        if ((uint64_t)pairs[2 * i] + pairs[2 * i + 1] > [self pieceCount]) return NO;
    }
    return YES;
}

- (BOOL)wantPieces:(NSData *)pieces {
    if (![self fitsPieces:pieces]) return NO;
    uint8_t shift = _geometry.shift - SZFriendsPieceShift;
    const uint32_t *pairs = pieces.bytes;
    for (NSUInteger i = 0; i < pieces.length / 8; i++) {
        for (uint64_t piece = pairs[2 * i]; piece < (uint64_t)pairs[2 * i] + pairs[2 * i + 1]; piece++) {
            uint32_t block = (uint32_t)(piece >> shift);
            [_acknowledged remove:block];
            if ([_queue containsIndex:block]) continue;
            NSMutableIndexSet *set = _pieces[@(block)];
            if (set == nil) _pieces[@(block)] = set = [NSMutableIndexSet indexSet];
            [set addIndex:(NSUInteger)piece];
        }
    }
    return YES;
}

- (BOOL)havePieces:(NSData *)pieces {
    if (![self fitsPieces:pieces]) return NO;
    uint8_t shift = _geometry.shift - SZFriendsPieceShift;
    NSUInteger pieceBytes = 1u << SZFriendsPieceShift;
    const uint32_t *pairs = pieces.bytes;
    for (NSUInteger i = 0; i < pieces.length / 8; i++) {
        for (uint64_t piece = pairs[2 * i]; piece < (uint64_t)pairs[2 * i] + pairs[2 * i + 1]; piece++) {
            uint32_t block = (uint32_t)(piece >> shift);
            // A block queued whole is now asked by its other pieces.
            if ([_queue containsIndex:block]) {
                [_queue removeIndex:block];
                _pieces[@(block)] = [NSMutableIndexSet indexSetWithIndexesInRange:[self piecesOfBlock:block]];
            }
            NSMutableIndexSet *set = _pieces[@(block)];
            [set removeIndex:(NSUInteger)piece];
            if (set != nil && set.count == 0) [_pieces removeObjectForKey:@(block)];
            if (_currentData == nil || _currentBlock != block) continue;
            uint64_t blockOffset = 0;
            NSUInteger blockLength = 0;
            SZFriendsGeometrySpan(_geometry, block, &blockOffset, &blockLength);
            NSUInteger start = (NSUInteger)((piece << SZFriendsPieceShift) - blockOffset);
            NSUInteger end = MIN(start + pieceBytes, _currentData.length);
            NSMutableArray<NSValue *> *runs = [NSMutableArray array];
            for (NSValue *value in _runs) {
                NSRange run = value.rangeValue;
                if (NSMaxRange(run) <= start || run.location >= end) {
                    [runs addObject:value];
                    continue;
                }
                if (run.location < start) [runs addObject:[NSValue valueWithRange:NSMakeRange(run.location, start - run.location)]];
                if (NSMaxRange(run) > end) [runs addObject:[NSValue valueWithRange:NSMakeRange(end, NSMaxRange(run) - end)]];
            }
            _runs = runs;
        }
    }
    if (_currentData != nil && _runs.count == 0) _currentData = nil;
    return YES;
}

- (BOOL)allAcknowledged {
    return _acknowledged.full;
}

- (uint64_t)acknowledgedBytes {
    uint64_t total = 0;
    for (uint32_t block = 0; block < _geometry.blocks; block++) {
        if (![_acknowledged contains:block]) continue;
        uint64_t offset = 0;
        NSUInteger length = 0;
        SZFriendsGeometrySpan(_geometry, block, &offset, &length);
        total += length;
    }
    return total;
}

- (BOOL)idle {
    return _queue.count == 0 && _pieces.count == 0 && _currentData == nil;
}

- (BOOL)awaitingHave {
    return _inFlight.count > 0;
}

- (uint64_t)inFlightBytes {
    __block uint64_t total = 0;
    [_inFlight enumerateIndexesUsingBlock:^(NSUInteger block, BOOL *stop) {
        (void)stop;
        uint64_t offset = 0;
        NSUInteger length = 0;
        SZFriendsGeometrySpan(self->_geometry, (uint32_t)block, &offset, &length);
        total += length;
    }];
    return total;
}

- (BOOL)nextBlock:(uint32_t *)block {
    if (_currentData != nil) return NO;
    // Blocks asked by pieces need no room in the window (the asker bounds what it asks).
    BOOL whole = NO;
    uint32_t first = 0;
    if (_inFlight.count < SZFriendsBlocksInFlightMax && _queue.count > 0) {
        first = (uint32_t)_queue.firstIndex;
        uint64_t offset = 0;
        NSUInteger length = 0;
        SZFriendsGeometrySpan(_geometry, first, &offset, &length);
        whole = _inFlight.count == 0 || [self inFlightBytes] + length <= _windowBytes;
    }
    NSNumber *byPieces = nil;
    for (NSNumber *key in _pieces) {
        if (byPieces == nil || key.unsignedIntValue < byPieces.unsignedIntValue) byPieces = key;
    }
    if (!whole && byPieces == nil) return NO;
    *block = whole && (byPieces == nil || first < byPieces.unsignedIntValue) ? first : byPieces.unsignedIntValue;
    return YES;
}

- (BOOL)checkBlock:(uint32_t)block data:(NSData *)data {
    uint64_t offset = 0;
    NSUInteger length = 0;
    if (block >= _geometry.blocks) return NO;
    SZFriendsGeometrySpan(_geometry, block, &offset, &length);
    return data.length == length && SZFriendsLeafMatches(block, data, _leaves);
}

- (BOOL)loadBlock:(uint32_t)block data:(NSData *)data {
    uint64_t offset = 0;
    NSUInteger length = 0;
    SZFriendsGeometrySpan(_geometry, block, &offset, &length);
    if (data.length != length || !SZFriendsLeafMatches(block, data, _leaves)) return NO;
    NSIndexSet *asked = [_queue containsIndex:block] ? nil : _pieces[@(block)];
    [_queue removeIndex:block];
    [_pieces removeObjectForKey:@(block)];
    _runs = [NSMutableArray array];
    _currentWhole = asked == nil;
    if (asked == nil) {
        [_inFlight addIndex:block];
        [_runs addObject:[NSValue valueWithRange:NSMakeRange(0, data.length)]];
    } else {
        // Only the pieces asked, as runs of adjacent ones.
        [asked enumerateIndexesUsingBlock:^(NSUInteger piece, BOOL *stop) {
            (void)stop;
            NSUInteger start = (NSUInteger)(((uint64_t)piece << SZFriendsPieceShift) - offset);
            NSUInteger end = MIN(start + (1u << SZFriendsPieceShift), data.length);
            NSRange last = self->_runs.lastObject.rangeValue;
            if (self->_runs.count > 0 && NSMaxRange(last) == start) {
                self->_runs[self->_runs.count - 1] = [NSValue valueWithRange:NSMakeRange(last.location, end - last.location)];
            } else {
                [self->_runs addObject:[NSValue valueWithRange:NSMakeRange(start, end - start)]];
            }
        }];
    }
    _currentBlock = block;
    _currentData = _runs.count > 0 ? data : nil;
    return YES;
}

- (void)setPartBytes:(NSUInteger)partBytes {
    _partBytes = MIN(MAX(partBytes, (NSUInteger)1), SZFriendsPartBytesMax);
}

- (NSUInteger)nextPartLength {
    return _currentData && _runs.count ? MIN(_runs[0].rangeValue.length, _partBytes) : 0;
}

- (SZFriendsFrame *)nextPart {
    if (_currentData == nil) return nil;
    uint64_t offset = 0;
    NSUInteger length = 0;
    SZFriendsGeometrySpan(_geometry, _currentBlock, &offset, &length);
    NSRange run = _runs.count ? _runs[0].rangeValue : NSMakeRange(0, 0);
    NSUInteger from = run.location, end = from + MIN(run.length, _partBytes);
    SZFriendsFrame *frame = nil;
    if (end > from) {
        // A view of the block, not a copy: each copy of a 60 KiB part was a fresh allocation whose pages faulted in,
        // as costly as encrypting it. The block stays alive until the last part using it is encoded.
        NSData *block = _currentData;
        NSData *slice = [[NSData alloc] initWithBytesNoCopy:(void *)((const uint8_t *)block.bytes + from)
                                                     length:end - from
                                                deallocator:^(void *bytes, NSUInteger length) {
                                                    (void)bytes, (void)length, (void)block;
                                                }];
        frame = SZFriendsPartFrame(_transferID, offset + from, slice);
    }
    if (end >= NSMaxRange(run)) {
        if (_runs.count) [_runs removeObjectAtIndex:0];
    } else {
        _runs[0] = [NSValue valueWithRange:NSMakeRange(end, NSMaxRange(run) - end)];
    }
    if (_runs.count == 0) _currentData = nil;
    return frame;
}

@end
