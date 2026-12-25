// Loaded into /usr/bin/perl (com.apple.perl): since macOS 15.4 MediaRemote only answers
// processes whose bundle id starts with com.apple. Streams now-playing JSON lines on stdout,
// reads commands on stdin (toggle|play|pause|next|prev|seek <seconds>), exits on stdin EOF.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef void (*GetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetPlayingFn)(dispatch_queue_t, void (^)(BOOL));
typedef void (*GetPIDFn)(dispatch_queue_t, void (^)(int));
typedef void (*GetClientFn)(dispatch_queue_t, void (^)(id));
typedef void (*RegisterFn)(dispatch_queue_t);
typedef Boolean (*SendFn)(int, NSDictionary *);
typedef void (*SetElapsedFn)(double);

static GetInfoFn getInfo; static GetPlayingFn getPlaying; static GetPIDFn getPID;
static GetClientFn getClient; static SendFn sendCommand; static SetElapsedFn setElapsed;
static BOOL pending;

static id str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static id num(id v) { return [v isKindOfClass:NSNumber.class] ? v : @0; }

static void emit(void) {
    dispatch_queue_t q = dispatch_get_main_queue();
    getInfo(q, ^(NSDictionary *info) {
        getPlaying(q, ^(BOOL playing) {
            getPID(q, ^(int pid) {
                void (^finish)(id) = ^(id client) {
                    NSMutableDictionary *o = [NSMutableDictionary dictionary];
                    o[@"title"] = str(info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
                    o[@"artist"] = str(info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
                    o[@"album"] = str(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
                    o[@"duration"] = num(info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
                    o[@"elapsed"] = num(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
                    o[@"rate"] = num(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
                    id ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                    o[@"timestamp"] = @([ts isKindOfClass:NSDate.class] ? [ts timeIntervalSince1970] : NSDate.date.timeIntervalSince1970);
                    o[@"playing"] = @(playing);
                    o[@"pid"] = @(pid);
                    NSString *bundle = @"";
                    for (NSString *sel in @[@"parentApplicationBundleIdentifier", @"bundleIdentifier"]) {
                        if (bundle.length == 0 && [client respondsToSelector:NSSelectorFromString(sel)])
                            bundle = str([client valueForKey:sel]);
                    }
                    o[@"bundle"] = bundle;
                    id art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                    o[@"artwork"] = [art isKindOfClass:NSData.class] ? [art base64EncodedStringWithOptions:0] : @"";
                    NSData *json = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
                    if (json) { fwrite(json.bytes, 1, json.length, stdout); fputc('\n', stdout); fflush(stdout); }
                };
                if (getClient) getClient(q, finish); else finish(nil);
            });
        });
    });
}

static void schedule(void) {
    if (pending) return;
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ pending = NO; emit(); });
}

static void handle(NSString *line) {
    NSArray *p = [line componentsSeparatedByString:@" "];
    NSString *c = p.firstObject;
    NSDictionary *codes = @{@"play": @0, @"pause": @1, @"toggle": @2, @"next": @4, @"prev": @5};
    if (codes[c]) sendCommand([codes[c] intValue], nil);
    else if ([c isEqualToString:@"seek"] && p.count > 1) { setElapsed([p[1] doubleValue]); schedule(); }
    else if ([c isEqualToString:@"refresh"]) schedule();
}

__attribute__((visibility("default")))
void nc_main(void *perl, void *cv) {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) { fprintf(stderr, "MediaRemote unavailable\n"); exit(2); }
    getInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getPID = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
    getClient = dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
    sendCommand = dlsym(mr, "MRMediaRemoteSendCommand");
    setElapsed = dlsym(mr, "MRMediaRemoteSetElapsedTime");
    RegisterFn reg = dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPlaying || !getPID || !sendCommand || !setElapsed || !reg) { fprintf(stderr, "MediaRemote symbols missing\n"); exit(3); }

    reg(dispatch_get_main_queue());
    for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) { schedule(); }];
    }

    static NSMutableData *buffer;
    buffer = [NSMutableData data];
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(src, ^{
        char chunk[512];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof chunk);
        if (n <= 0) exit(0); // parent gone
        [buffer appendBytes:chunk length:n];
        const char *bytes = buffer.bytes;
        NSUInteger start = 0;
        for (NSUInteger i = 0; i < buffer.length; i++) {
            if (bytes[i] != '\n') continue;
            NSString *line = [[NSString alloc] initWithBytes:bytes + start length:i - start encoding:NSUTF8StringEncoding];
            if (line.length) handle(line);
            start = i + 1;
        }
        [buffer replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
    });
    dispatch_resume(src);
    (void)src;
    static dispatch_source_t keep; keep = src;

    emit();
    CFRunLoopRun();
    exit(0);
}
