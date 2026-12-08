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

// ---------------------------------------------------------------- tab cache
//
// A tab's page and its chord shapes are kept once it has been read: the next
// visit is answered from the device, and a tab read before opens with no
// network. A page is fresh for a week (after that it is fetched again, so an
// edited tab shows up), and kept for two months for reading offline.

static const NSTimeInterval kUGTabFresh = 7 * 24 * 60 * 60;
static const NSTimeInterval kUGTabKeep = 60 * 24 * 60 * 60;
static const NSUInteger kUGTabCount = 300;    // pages kept: the oldest go first

static NSString *UGTabCacheDir(void) {
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dir = UGDocPath(@"ug-revival-tabs");
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                                                    attributes:nil error:NULL];
    });
    return dir;
}

// The app parses this page with NSXMLParser: a page it cannot read is no
// cache, so a half-written or damaged file is dropped rather than served.
BOOL UGTabCacheValid(NSString *xml) {
    if (![xml isKindOfClass:[NSString class]] || !xml.length) return NO;
    if ([xml rangeOfString:@"<tab "].location == NSNotFound) return NO;
    NSUInteger end = [xml rangeOfString:@"</tab>" options:NSBackwardsSearch].location;
    if (end == NSNotFound || end + 6 > xml.length) return NO;
    NSData *data = [xml dataUsingEncoding:NSUTF8StringEncoding];
    NSXMLParser *parser = data ? [[NSXMLParser alloc] initWithData:data] : nil;
    return parser ? [parser parse] : NO;
}

BOOL UGTabCacheEntryFresh(NSDictionary *entry, NSTimeInterval now) {
    id at = [entry isKindOfClass:[NSDictionary class]] ? entry[@"at"] : nil;
    if (![at isKindOfClass:[NSNumber class]]) return NO;
    return now - [at doubleValue] < kUGTabFresh;
}

BOOL UGTabCacheEntryKept(NSDictionary *entry, NSTimeInterval now) {
    id at = [entry isKindOfClass:[NSDictionary class]] ? entry[@"at"] : nil;
    if (![at isKindOfClass:[NSNumber class]]) return NO;
    return now - [at doubleValue] < kUGTabKeep;
}

// Tab ids are numbers, so anything else is dropped: a cache file always sits
// directly in the cache folder, whatever the id says.
NSString *UGTabCachePath(NSString *dir, NSString *tid) {
    if (!dir.length || ![tid isKindOfClass:[NSString class]]) return nil;
    NSMutableString *safe = [NSMutableString string];
    for (NSUInteger i = 0; i < tid.length && safe.length < 40; i++) {
        unichar c = [tid characterAtIndex:i];
        if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))
            [safe appendFormat:@"%C", c];
    }
    return safe.length ? [dir stringByAppendingPathComponent:[safe stringByAppendingPathExtension:@"plist"]] : nil;
}

// The kept page, when it is still worth reading; fresh says whether the page
// is young enough to answer from at once.
NSDictionary *UGTabCacheRead(NSString *tid, BOOL *fresh) {
    NSString *path = UGTabCachePath(UGTabCacheDir(), tid);
    NSDictionary *entry = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (![entry isKindOfClass:[NSDictionary class]] || ![entry[@"xml"] isKindOfClass:[NSString class]] ||
        !UGTabCacheEntryKept(entry, now)) {
        if (path) [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
        if (fresh) *fresh = NO;
        return nil;
    }
    if (fresh) *fresh = UGTabCacheEntryFresh(entry, now);
    return entry;
}

BOOL UGTabCacheWrite(NSString *tid, NSString *xml, NSArray *chords, NSString *type) {
    NSString *path = UGTabCachePath(UGTabCacheDir(), tid);
    if (!path || !UGTabCacheValid(xml)) return NO;
    return [@{ @"xml": xml,
               @"chords": [chords isKindOfClass:[NSArray class]] ? chords : @[],
               @"type": [type isKindOfClass:[NSString class]] ? type : @"",
               @"at": @([[NSDate date] timeIntervalSince1970]) } writeToFile:path atomically:YES];
}

// The tabs on the device that match a query, for a search with no network.
// Each row is what the search route turns into a <result>.
NSArray *UGTabCacheMatches(NSString *query, NSUInteger limit) {
    NSString *q = [query isKindOfClass:[NSString class]]
        ? [[query lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    if (!q.length || !limit) return @[];
    NSString *dir = UGTabCacheDir();
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
    NSRegularExpression *attr = [NSRegularExpression regularExpressionWithPattern:
        @"(?:^|[ \t])(id|name|artist|type|version|rating|votes|date)=\"([^\"]*)\"" options:0 error:NULL];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSMutableArray *rows = [NSMutableArray array];
    NSUInteger seen = 0;
    for (NSString *name in names) {
        if (![name.pathExtension isEqualToString:@"plist"]) continue;
        if (++seen > 400) break;    // a search with no network stays quick
        NSDictionary *entry = [NSDictionary dictionaryWithContentsOfFile:[dir stringByAppendingPathComponent:name]];
        NSString *xml = [entry isKindOfClass:[NSDictionary class]] ? entry[@"xml"] : nil;
        if (![xml isKindOfClass:[NSString class]] || !UGTabCacheEntryKept(entry, now)) continue;
        NSRange tag = [xml rangeOfString:@"<tab "];
        if (tag.location == NSNotFound) continue;
        NSRange close = [xml rangeOfString:@">" options:0
                                     range:NSMakeRange(tag.location, MIN((NSUInteger)4000, xml.length - tag.location))];
        if (close.location == NSNotFound) continue;
        NSString *head = [xml substringWithRange:NSMakeRange(tag.location, close.location - tag.location)];
        NSMutableDictionary *f = [NSMutableDictionary dictionary];
        for (NSTextCheckingResult *m in [attr matchesInString:head options:0 range:NSMakeRange(0, head.length)])
            f[[head substringWithRange:[m rangeAtIndex:1]]] =
                UGDecodeEntities([head substringWithRange:[m rangeAtIndex:2]]);
        NSString *song = [f[@"name"] isKindOfClass:[NSString class]] ? f[@"name"] : nil;
        NSString *artist = [f[@"artist"] isKindOfClass:[NSString class]] ? f[@"artist"] : nil;
        if (![f[@"id"] length] || ![song length] || ![artist length]) continue;
        if ([[song lowercaseString] rangeOfString:q].location == NSNotFound &&
            [[artist lowercaseString] rangeOfString:q].location == NSNotFound) continue;
        [rows addObject:@{ @"id": f[@"id"], @"song_name": song, @"artist_name": artist,
                           @"type": [entry[@"type"] length] ? entry[@"type"] : @"Chords",
                           @"version": [f[@"version"] length] ? f[@"version"] : @"1",
                           @"rating": [f[@"rating"] length] ? f[@"rating"] : @"0",
                           @"votes": [f[@"votes"] length] ? f[@"votes"] : @"0",
                           @"date": [f[@"date"] length] ? f[@"date"] : @"" }];
        if (rows.count >= limit) break;
    }
    return rows;
}

// At launch: the expired pages go, and all but the newest 300.
void UGTabCachePrune(void) {
    NSString *dir = UGTabCacheDir();
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSMutableArray *kept = [NSMutableArray array];   // @[at, path]
    NSUInteger removed = 0;
    for (NSString *name in names) {
        if (![name.pathExtension isEqualToString:@"plist"]) continue;
        NSString *path = [dir stringByAppendingPathComponent:name];
        NSDictionary *entry = [NSDictionary dictionaryWithContentsOfFile:path];
        if (!UGTabCacheEntryKept(entry, now)) {
            [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
            removed++;
            continue;
        }
        [kept addObject:@[ entry[@"at"] ?: @0, path ]];
    }
    if (kept.count > kUGTabCount) {
        [kept sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) { return [a[0] compare:b[0]]; }];
        for (NSUInteger i = 0; i + kUGTabCount < kept.count; i++) {
            [[NSFileManager defaultManager] removeItemAtPath:kept[i][1] error:NULL];
            removed++;
        }
    }
    if (removed) UGLog(@{ @"kind": @"cache", @"what": @"tabs", @"removed": @(removed), @"kept": @(kept.count) });
}
