// NSInputStream/NSOutputStream pairs (L2CAP channels) as an SZFriendsByteStream.
//
// L2CAP streams are run-loop streams with no dispatch-queue API, and the helper runs on dispatch queues, so every
// such stream is scheduled on one shared thread that only runs a run loop. All stream state below is touched on
// that thread; session callbacks hop to the queue given to -startWithQueue:.

#import <os/log.h>
#import <time.h>

#import "service/discovery/SZFriendsDiscoveryInternal.h"

enum { kReadBufferSize = 16384 }; // an enum, so the stack buffer below is a constant array; a 16 KiB PART per read
// After -close, queued writes (the session's CLOSE frame) get this long to drain before the streams close.
static const NSTimeInterval kDrainTimeout = 2;

static CFRunLoopRef StreamRunLoop(void) {
    static CFRunLoopRef runLoop;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_semaphore_t ready = dispatch_semaphore_create(0);
        NSThread *thread = [[NSThread alloc] initWithBlock:^{
            runLoop = CFRunLoopGetCurrent();
            CFRetain(runLoop);
            // A port keeps the run loop alive while no stream is scheduled.
            [[NSRunLoop currentRunLoop] addPort:[NSMachPort port] forMode:NSDefaultRunLoopMode];
            dispatch_semaphore_signal(ready);
            for (;;) {
                @autoreleasepool {
                    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate distantFuture]];
                }
            }
        }];
        thread.name = @"Shenzhen Friends streams";
        // User-initiated, not utility: the thread reads a Bluetooth channel one SDU (2 KiB from a phone) at a time,
        // and the Mac hands the sender more credit only once the last one was read, so every late wake-up is time
        // the radio stands still.
        thread.qualityOfService = NSQualityOfServiceUserInitiated;
        [thread start];
        dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER);
    });
    return runLoop;
}

// While a stream moves bytes the helper (an agent with no windows, so App Nap applies to it) holds a latency-critical
// activity. Without it, and with this thread at utility QoS, a phone's 2 KiB SDUs were read about every 75 ms (26 KB/s
// on a 15 ms link); with both, a 30 ms link read 1.2 KiB about every 20 ms (60 KB/s). Released after kAwakeIdle
// without a byte, so an idle Bluetooth session leaves App Nap alone.
static const NSTimeInterval kAwakeIdle = 5;

static void OnStreamThread(dispatch_block_t block);

// Every call on the stream thread; the activity's state lives there too.
static id<NSObject> sAwake;
static uint64_t sLastMoved;
static BOOL sAwakeCheckPending;

static void CheckAwake(void) {
    sAwakeCheckPending = NO;
    double idle = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - sLastMoved) / 1e9;
    if (idle >= kAwakeIdle) {
        if (sAwake) [[NSProcessInfo processInfo] endActivity:sAwake];
        sAwake = nil;
        return;
    }
    sAwakeCheckPending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kAwakeIdle - idle + 0.1) * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                       OnStreamThread(^{
                           CheckAwake();
                       });
                   });
}

static void KeepAwake(void) {
    sLastMoved = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (sAwake == nil) {
        sAwake = [[NSProcessInfo processInfo]
            beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                              reason:@"Moving Friends data over Bluetooth"];
    }
    if (!sAwakeCheckPending) CheckAwake();
}

static void OnStreamThread(dispatch_block_t block) {
    CFRunLoopRef runLoop = StreamRunLoop();
    CFRunLoopPerformBlock(runLoop, kCFRunLoopDefaultMode, block);
    CFRunLoopWakeUp(runLoop);
}

@interface SZFriendsRunLoopByteStream () <NSStreamDelegate>
@end

@implementation SZFriendsRunLoopByteStream {
    NSInputStream *_input;
    NSOutputStream *_output;
    id _owner;
    NSUInteger _preferredWriteSize;
    dispatch_queue_t _callbackQueue;
    NSMutableArray<NSData *> *_writes;
    NSMutableArray *_completions; // NSNull or a completion block, one per write
    NSUInteger _writtenOfFirst;
    BOOL _started, _finished, _closeRequested, _spaceSignalled, _outputEnded;
    // What the stream moved since _meterSince: one line in the system log per 2 s while it moves (`log show
    // --predicate 'category == "streams"'`), so a slow link shows whether the radio or the session waits: how long
    // writes waited for the stream to take more, and the most one write took.
    uint64_t _meterSince, _meterRead, _meterWritten, _meterReads, _meterWrites, _meterWaited, _meterLargest;
    uint64_t _waitingSince; // writes are queued and the stream said it is full, since then; 0 otherwise
}

@synthesize onData = _onData;
@synthesize onClose = _onClose;

- (instancetype)initWithInputStream:(NSInputStream *)input
                       outputStream:(NSOutputStream *)output
                              owner:(id)owner
                 preferredWriteSize:(NSUInteger)preferredWriteSize {
    if ((self = [super init])) {
        _input = input;
        _output = output;
        _owner = owner;
        _preferredWriteSize = preferredWriteSize;
        _writes = [NSMutableArray array];
        _completions = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    if (_finished || !_started) return;
    // Released without -close: the run loop still holds the streams (their delegate is weak), so unschedule them
    // there rather than leave a dead link open.
    NSArray<NSStream *> *streams = @[ _input, _output ];
    id owner = _owner;
    OnStreamThread(^{
        for (NSStream *stream in streams) {
            [stream close];
            [stream removeFromRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
        }
        (void)owner; // the channel goes last, after its streams
    });
}

- (NSUInteger)preferredWriteSize {
    return _preferredWriteSize;
}

- (void)startWithQueue:(dispatch_queue_t)queue {
    _callbackQueue = queue;
    OnStreamThread(^{
        if (self->_started || self->_finished) return;
        self->_started = YES;
        for (NSStream *stream in @[ self->_input, self->_output ]) {
            stream.delegate = self;
            [stream scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
            [stream open];
        }
    });
}

- (void)writeData:(NSData *)data completion:(void (^)(NSError *))completion {
    NSData *copy = [data copy];
    id done = completion ? [completion copy] : [NSNull null];
    OnStreamThread(^{
        if (self->_finished || self->_outputEnded) {
            [self complete:done error:SZFriendsDiscoveryMakeError(SZFriendsDiscoveryErrorCancelled, @"stream closed")];
            return;
        }
        [self->_writes addObject:copy];
        [self->_completions addObject:done];
        [self flush];
    });
}

- (void)close {
    OnStreamThread(^{
        if (self->_finished) return;
        self->_closeRequested = YES;
        if (!self->_writes.count || !self->_started) {
            [self finishWithError:nil notify:NO];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kDrainTimeout * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                           OnStreamThread(^{
                               [self finishWithError:nil notify:NO];
                           });
                       });
    });
}

#pragma mark - On the stream thread

- (void)meterRead:(NSUInteger)read written:(NSUInteger)written {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("com.intuition.shenzhen-friends", "streams");
    });
    KeepAwake();
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (_meterSince == 0) _meterSince = now;
    _meterRead += read;
    _meterWritten += written;
    if (read) _meterReads++;
    if (written) _meterWrites++;
    if (written > _meterLargest) _meterLargest = written;
    double seconds = (now - _meterSince) / 1e9;
    if (seconds < 2) return;
    if (_meterRead || _meterWritten) {
        os_log(log,
               "stream %p: read %.1f KB/s in %llu reads, wrote %.1f KB/s in %llu writes (at most %llu B, waited %.0f ms "
               "for room), over %.1f s",
               self, _meterRead / 1e3 / seconds, _meterReads, _meterWritten / 1e3 / seconds, _meterWrites, _meterLargest,
               _meterWaited / 1e6, seconds);
    }
    _meterSince = now;
    _meterRead = _meterWritten = _meterReads = _meterWrites = _meterWaited = _meterLargest = 0;
}

- (void)stream:(NSStream *)stream handleEvent:(NSStreamEvent)event {
    if (_finished) return;
    switch (event) {
    case NSStreamEventHasBytesAvailable:
        [self readAvailableAtEnd:NO];
        break;
    case NSStreamEventHasSpaceAvailable:
        // Signalled once per write; remembered, because it may arrive while nothing is queued.
        _spaceSignalled = YES;
        if (_waitingSince) {
            _meterWaited += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - _waitingSince;
            _waitingSince = 0;
        }
        [self flush];
        break;
    case NSStreamEventEndEncountered:
        if (stream == _input) {
            // The end can be reported before the last bytes were read; deliver them first.
            [self readAvailableAtEnd:YES];
            [self finishWithError:nil notify:YES];
        } else {
            [self outputEnded];
        }
        break;
    case NSStreamEventErrorOccurred:
        [self finishWithError:stream.streamError
                                  ?: SZFriendsDiscoveryMakeError(SZFriendsDiscoveryErrorCancelled, @"stream error")
                       notify:YES];
        break;
    default:
        break;
    }
}

// At the end of the stream hasBytesAvailable can already say NO with bytes still buffered; reading cannot block
// then, so read until the stream itself reports the end.
- (void)readAvailableAtEnd:(BOOL)atEnd {
    uint8_t buffer[kReadBufferSize];
    while (!_finished && (atEnd || _input.hasBytesAvailable)) {
        NSInteger count = [_input read:buffer maxLength:sizeof buffer];
        if (count <= 0) break; // 0 is end of stream, reported as its own event
        [self meterRead:(NSUInteger)count written:0];
        NSData *data = [NSData dataWithBytes:buffer length:(NSUInteger)count];
        dispatch_async(_callbackQueue, ^{
            if (self.onData) self.onData(data);
        });
    }
}

- (void)flush {
    while (_writes.count && (_spaceSignalled || _output.hasSpaceAvailable)) {
        _spaceSignalled = NO;
        NSData *first = _writes.firstObject;
        NSInteger count = [_output write:(const uint8_t *)first.bytes + _writtenOfFirst
                               maxLength:first.length - _writtenOfFirst];
        if (count < 0) {
            [self finishWithError:_output.streamError notify:YES];
            return;
        }
        if (count == 0) break;
        [self meterRead:0 written:(NSUInteger)count];
        _writtenOfFirst += (NSUInteger)count;
        if (_writtenOfFirst < first.length) continue;
        _writtenOfFirst = 0;
        [_writes removeObjectAtIndex:0];
        id done = _completions.firstObject;
        [_completions removeObjectAtIndex:0];
        [self complete:done error:nil];
    }
    if (_writes.count && !_waitingSince) _waitingSince = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (_closeRequested && !_writes.count) [self finishWithError:nil notify:NO];
}

// The peer stopped reading. What it sent before that may still be arriving, so keep reading until the input
// ends too, for at most the drain timeout.
- (void)outputEnded {
    if (_outputEnded) return;
    _outputEnded = YES;
    NSError *failure = SZFriendsDiscoveryMakeError(SZFriendsDiscoveryErrorCancelled, @"peer stopped reading");
    for (id done in _completions) [self complete:done error:failure];
    [_writes removeAllObjects];
    [_completions removeAllObjects];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kDrainTimeout * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                       OnStreamThread(^{
                           [self finishWithError:nil notify:YES];
                       });
                   });
}

- (void)complete:(id)done error:(NSError *)error {
    if (done == [NSNull null] || !_callbackQueue) return;
    void (^completion)(NSError *) = done;
    dispatch_async(_callbackQueue, ^{
        completion(error);
    });
}

// `notify`: the peer or the link ended it, so the session hears about it; a local close does not call back.
- (void)finishWithError:(NSError *)error notify:(BOOL)notify {
    if (_finished) return;
    _finished = YES;
    for (NSStream *stream in @[ _input, _output ]) {
        stream.delegate = nil;
        [stream close];
        [stream removeFromRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    }
    NSError *failure = error ?: SZFriendsDiscoveryMakeError(SZFriendsDiscoveryErrorCancelled, @"stream closed");
    for (id done in _completions) [self complete:done error:failure];
    [_writes removeAllObjects];
    [_completions removeAllObjects];
    _owner = nil; // releasing the L2CAP channel closes it
    if (notify && !_closeRequested && _callbackQueue) {
        dispatch_async(_callbackQueue, ^{
            if (self.onClose) self.onClose(error);
        });
    }
}

@end
