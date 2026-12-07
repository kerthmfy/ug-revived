// Documents paths, the debug log and the id-to-URL map that tab and artist links use.
#import "UGCommon.h"

// ------------------------------------------------------------------ paths

NSString *UGDocPath(NSString *name) {
    // firstObject is iOS 7+.
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) lastObject];
    return [docs stringByAppendingPathComponent:name];
}

// ------------------------------------------------------------------ logging

void UGLog(NSDictionary *entry) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("ugrevival.log", DISPATCH_QUEUE_SERIAL); });

    NSMutableDictionary *e = [entry mutableCopy];
    e[@"t"] = @([[NSDate date] timeIntervalSince1970]);
    dispatch_async(q, ^{
        NSData *json = [NSJSONSerialization dataWithJSONObject:e options:0 error:NULL];
        if (!json) return;
        NSString *path = UGDocPath(@"ug-probe.jsonl");
        if (![[NSFileManager defaultManager] fileExistsAtPath:path])
            [[NSData data] writeToFile:path atomically:NO];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        [fh seekToEndOfFile];
        [fh writeData:json];
        [fh writeData:[NSData dataWithBytes:"\n" length:1]];
        [fh closeFile];
    });
}

// ------------------------------------------------------------------ id -> tab URL

// UG tab pages are only reachable by their full URL (/tab/<artist>/<slug>-<id>);
// /tab/<id> is a 404. The app only knows the id, so every listing we serve
// records id -> URL here. UGFetchQueue and UGWarmQueue both use the map, so
// every access holds UGURLLock().
NSObject *UGURLLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

// Call with UGURLLock() held.
NSMutableDictionary *UGURLMap(void) {
    static NSMutableDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = [NSMutableDictionary dictionaryWithContentsOfFile:UGDocPath(@"ug-revival-urls.plist")] ?: [NSMutableDictionary dictionary];
    });
    return map;
}

NSString *UGURLForKey(NSString *key) {
    @synchronized (UGURLLock()) { return UGURLMap()[key]; }
}

void UGRememberURLs(NSArray *items) {
    @synchronized (UGURLLock()) {
        NSMutableDictionary *map = UGURLMap();
        NSUInteger before = map.count;
        for (NSDictionary *t in items) {
            if (![t isKindOfClass:[NSDictionary class]]) continue;
            NSString *tid = UGStr(t[@"id"]), *url = UGStr(t[@"tab_url"]);
            if (tid.length && [url hasPrefix:@"https://"]) map[tid] = url;
        }
        if (map.count != before) [map writeToFile:UGDocPath(@"ug-revival-urls.plist") atomically:YES];
    }
}
