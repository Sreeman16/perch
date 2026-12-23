// What any app on this Mac is playing, printed as one JSON line per change.
// macOS only answers this question for Apple's own programs, so perl loads this library and asks.
// Commands arrive on standard input: "cmd <number>" or "seek <seconds>".
#import <Foundation/Foundation.h>
#import <dlfcn.h>

static void (*getInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*getPID)(dispatch_queue_t, void (^)(int));
static void (*getPlaying)(dispatch_queue_t, void (^)(Boolean));
static Boolean (*sendCommand)(unsigned, CFDictionaryRef);
static void (*setElapsed)(double);
static NSString *lastArt;

static void emit(NSDictionary *d) {
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (!j) return;
    fwrite(j.bytes, 1, j.length, stdout); fputc('\n', stdout); fflush(stdout);
}
static void report(void) {
    dispatch_queue_t q = dispatch_get_main_queue();
    getPID(q, ^(int pid) { getPlaying(q, ^(Boolean playing) { getInfo(q, ^(CFDictionaryRef raw) {
        NSDictionary *i = (__bridge NSDictionary *)raw;
        id (^v)(NSString *) = ^id(NSString *k) { return i[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; };
        NSMutableDictionary *o = [NSMutableDictionary dictionary];
        o[@"pid"] = @(pid); o[@"playing"] = @(playing != 0);
        for (NSString *k in @[@"Title", @"Artist", @"Album"]) if ([v(k) isKindOfClass:NSString.class]) o[k.lowercaseString] = v(k);
        for (NSString *k in @[@"Duration", @"ElapsedTime"]) if ([v(k) isKindOfClass:NSNumber.class] && isfinite([v(k) doubleValue])) o[k.lowercaseString] = v(k);
        if ([v(@"Timestamp") isKindOfClass:NSDate.class]) o[@"timestamp"] = @([v(@"Timestamp") timeIntervalSince1970]);
        NSData *art = v(@"ArtworkData");
        if ([art isKindOfClass:NSData.class] && art.length && art.length < 8000000) {
            NSString *key = [NSString stringWithFormat:@"%lu-%lu-%@", art.length, art.hash, o[@"title"]];
            if (![key isEqual:lastArt]) { lastArt = key; o[@"art"] = [art base64EncodedStringWithOptions:0]; }
        }
        emit(o);
    }); }); });
}
static void soon(void) {
    static int turn; int mine = ++turn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (mine == turn) report(); });
}

void perch_stream(void) { @autoreleasepool {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    getInfo = dlsym(h, "MRMediaRemoteGetNowPlayingInfo"); getPID = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
    getPlaying = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying"); sendCommand = dlsym(h, "MRMediaRemoteSendCommand");
    setElapsed = dlsym(h, "MRMediaRemoteSetElapsedTime");
    void (*reg)(dispatch_queue_t) = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPID || !getPlaying || !reg) { emit(@{@"error": @"unavailable"}); exit(1); }
    reg(dispatch_get_main_queue());
    for (NSString *n in @[@"InfoDidChange", @"ApplicationIsPlayingDidChange", @"ApplicationDidChange"]) {
        // macOS knows the exact name. Without it, changes would never be heard.
        NSString *symbol = [NSString stringWithFormat:@"kMRMediaRemoteNowPlaying%@Notification", n];
        CFStringRef *known = dlsym(h, symbol.UTF8String);
        [NSNotificationCenter.defaultCenter addObserverForName:known ? (__bridge NSString *)*known : symbol object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *x) { soon(); }];
    }
    dispatch_source_t in = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(in, ^{
        char b[256]; ssize_t n = read(0, b, sizeof b - 1);
        if (n <= 0) exit(0); // Perch has quit
        b[n] = 0;
        for (char *l = strtok(b, "\n"); l; l = strtok(NULL, "\n")) {
            unsigned c; double s;
            if (sscanf(l, "cmd %u", &c) == 1 && sendCommand) sendCommand(c, NULL);
            else if (sscanf(l, "seek %lf", &s) == 1 && setElapsed) setElapsed(s);
        }
        soon();
    });
    dispatch_resume(in);
    report();
    CFRunLoopRun();
} }
