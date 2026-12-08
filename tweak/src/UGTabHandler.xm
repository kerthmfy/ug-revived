// The tab route, tab packs and their background warming.
#import "UGCommon.h"

NSString *UGRouteTab(NSDictionary *q, NSInteger *status);

// UG markup -> the app's <pre> body. Order matters: escape first, then add the
// app's chord tags, in the exact form -[TabProxy prepareChordsUrls:] matches.
static NSString *UGTabBody(NSString *content) {
    NSString *s = UGXMLClean(content);
    s = [s stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    s = UGHTMLEscape(s);
    static NSRegularExpression *chord;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        chord = [NSRegularExpression regularExpressionWithPattern:@"\\[ch\\](.*?)\\[/ch\\]" options:0 error:NULL];
    });
    s = [chord stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length)
                                   withTemplate:@"<font color=\"#000000\" class=\"chord\">$1</font>"];
    s = [s stringByReplacingOccurrencesOfString:@"[tab]" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"[/tab]" withString:@""];
    return [NSString stringWithFormat:@"<pre>%@</pre>", s];
}

// A UG tab page by tab id (the URL must have been seen in an earlier listing).
static NSDictionary *UGFetchTabPage(NSString *tid, NSInteger *status) {
    NSString *url = tid.length ? UGURLForKey(tid) : nil;
    if (!url) { if (status) *status = 404; return nil; }
    return UGPageData(UGFetch(url, status));
}

// A tab's page, as the app parses it, from the parts the route reads: the
// page's own fields, its body and chord shapes. Pure, so a test can build a
// page from a fixture and check it.
NSString *UGTabXMLFromPage(NSDictionary *tab, NSString *content, NSString *type,
                           NSString *tuning, NSString *chords) {
    if (![tab isKindOfClass:[NSDictionary class]]) return nil;
    return [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
         "<tab id=\"%1$@\" tab_id=\"%1$@\" name=\"%2$@\" artist=\"%3$@\" type=\"%4$@\" type_2=\"\" version=\"%5$@\" "
         "only_vesion=\"0\" only_version=\"0\" onlyversion=\"0\" rating=\"%6$@\" votes=\"%7$@\" url=\"%8$@\" "
         "username=\"%9$@\" userid=\"%10$@\" gp_url=\"\" midi_url=\"\" tuning=\"%11$@\" date=\"%12$@\">\n"
         "  <content><![CDATA[%13$@]]></content>\n%14$@</tab>\n",
        UGXMLAttr(tab[@"id"]), UGXMLAttr(tab[@"song_name"]), UGXMLAttr(tab[@"artist_name"]), type ?: @"tabs",
        UGXMLAttr(tab[@"version"]), UGRating(tab[@"rating"]), UGXMLAttr(tab[@"votes"]),
        UGXMLAttr([NSString stringWithFormat:kAppTabURL, UGStr(tab[@"id"])]),
        UGXMLAttr(tab[@"username"]), UGXMLAttr(tab[@"user_id"]),
        UGXMLAttr([tuning isKindOfClass:[NSString class]] ? tuning : @"E A D G B E"),
        UGDate(tab[@"date"]), UGCDATASafe(UGTabBody(content ?: @"")), chords ?: @""];
}

NSString *UGRouteTab(NSDictionary *q, NSInteger *status) {
    // The Tab Pro demo and bulk favorite refresh aren't bridged yet.
    if (q[@"get_demo"] || q[@"ids[]"]) { *status = 503; return nil; }

    NSString *tid = UGStr(q[@"id"]);

    // Read before: answered from the device at once, until the page is a week
    // old. After that it is fetched again, so an edited tab shows up.
    BOOL fresh = NO;
    NSDictionary *cached = UGTabCacheRead(tid, &fresh);
    if (cached && fresh) {
        UGRememberTabChords([cached[@"chords"] isKindOfClass:[NSArray class]] ? cached[@"chords"] : @[]);
        UGLog(@{ @"kind": @"route", @"route": @"tab", @"cache": @"fresh" });
        *status = 200;
        return cached[@"xml"];
    }

    NSInteger st = 0;
    NSDictionary *d = UGFetchTabPage(tid, &st);
    NSDictionary *tab = [d isKindOfClass:[NSDictionary class]] ? d[@"tab"] : nil;
    NSString *content = UGJSONPath(d, @"tab_view.wiki_tab.content");
    if (![tab isKindOfClass:[NSDictionary class]] || ![content isKindOfClass:[NSString class]] || !content.length) {
        // No network, or a page that changed: what was read before is better
        // than an empty screen, and a tab in the app's favorites still opens.
        if (cached) {
            UGRememberTabChords([cached[@"chords"] isKindOfClass:[NSArray class]] ? cached[@"chords"] : @[]);
            UGLog(@{ @"kind": @"route", @"route": @"tab", @"cache": @"stale", @"status": @(st) });
            *status = 200;
            return cached[@"xml"];
        }
        if (st == 404 && !d) {
            UGLog(@{ @"kind": @"route", @"route": @"tab", @"error": @"unknown id" });
            *status = 404;
            return nil;
        }
        UGLog(@{ @"kind": @"route", @"route": @"tab", @"error": d ? @"no content" : @"no page data", @"status": @(st) });
        *status = 503;
        return nil;
    }

    NSString *type = UGAppType(UGStr(tab[@"type"])) ?: @"tabs";
    NSString *tuning = UGJSONPath(d, @"tab_view.meta.tuning.value");
    // Tabs without chords (plain tablature) carry applicature: null.
    id applicature = UGJSONPath(d, @"tab_view.applicature");
    if (![applicature isKindOfClass:[NSDictionary class]]) applicature = nil;
    NSString *chords = UGChordsXML(applicature);
    NSArray *vars = UGChordVariations(applicature);
    UGRememberTabChords(vars);
    NSString *xml = UGTabXMLFromPage(tab, content, type, tuning, chords);

    // Kept for the next visit, and for reading with no network.
    UGTabCacheWrite(tid, xml, vars, UGStr(tab[@"type"]));
    UGLog(@{ @"kind": @"route", @"route": @"tab", @"content_chars": @(content.length),
             @"chords": @([applicature count]), @"has_diagrams": @(chords.length > 0),
             @"cache": @"write" });
    *status = 200;
    return xml;
}

// ------------------------------------------------------------------ tab packs

// UG no longer serves tab packs, so they are built from UG's explore charts:
// six packs of ten chord sheets. The app downloads each pack's tabs once and
// keeps them offline. Pack list cached 7 days; tab content cached per id so the
// app's 30s request timeout is met even on an iPad 2.
static const NSTimeInterval kPacksTTL = 7 * 24 * 60 * 60;
static const NSUInteger kPackSize = 10;

static NSArray *UGPackDefinitions(void) {
    return @[ @[ @"Top Chords",     @"" ],
              @[ @"Beginner Songs", @"&difficulty[]=2" ],
              @[ @"Rock",           @"&genres[]=4" ],
              @[ @"Pop",            @"&genres[]=14" ],
              @[ @"Folk",           @"&genres[]=666" ],
              @[ @"Country",        @"&genres[]=49" ] ];
}

static NSString *UGPackCacheDir(void) {
    NSString *dir = UGDocPath(@"ug-revival-packs");
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return dir;
}

// The pack list is rebuilt after a week, so an item nothing points at any more
// goes after two months: the device keeps the packs it shows, and no more.
void UGPackCachePrune(void) {
    NSString *dir = UGPackCacheDir();
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
    const NSTimeInterval keep = 60 * 24 * 60 * 60;
    NSUInteger removed = 0;
    for (NSString *name in names) {
        if (![name.pathExtension isEqualToString:@"xml"]) continue;
        NSString *path = [dir stringByAppendingPathComponent:name];
        NSDate *mtime = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
        if (mtime && -[mtime timeIntervalSinceNow] < keep) continue;
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
        removed++;
    }
    if (removed) UGLog(@{ @"kind": @"cache", @"what": @"packs", @"removed": @(removed) });
}

// Pack entries: @{id, name, artist, group}. A rebuild runs under UGPackLock(),
// so concurrent callers wait for it and then read its result instead of
// fetching the explore charts twice.
static NSArray *UGBuildPackEntries(NSString *path);
static NSObject *UGPackLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}
static BOOL gWarmRunning;    // guarded by UGPackLock()
static BOOL gWarmRequested;  // guarded by UGPackLock()

// The pack list from disk, or nil when missing, empty or older than the TTL.
static NSArray *UGPackCachedEntries(NSString *path) {
    NSDate *mtime = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
    NSArray *cached = [NSArray arrayWithContentsOfFile:path];
    return (cached.count && mtime && -[mtime timeIntervalSinceNow] < kPacksTTL) ? cached : nil;
}

static NSArray *UGPackEntries(BOOL allowBuild) {
    NSString *path = UGDocPath(@"ug-revival-packs.plist");
    NSArray *fresh = UGPackCachedEntries(path);
    if (fresh) return fresh;
    if (!allowBuild) return [NSArray arrayWithContentsOfFile:path];

    @synchronized (UGPackLock()) {
        // Another caller may have rebuilt the list while this one waited.
        fresh = UGPackCachedEntries(path);
        if (fresh) return fresh;
        NSArray *built = UGBuildPackEntries(path);
        return built.count ? built : [NSArray arrayWithContentsOfFile:path];
    }
}

// Call only under UGPackLock().
static NSArray *UGBuildPackEntries(NSString *path) {
    NSMutableArray *entries = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSArray *def in UGPackDefinitions()) {
        NSString *url = [NSString stringWithFormat:
            @"https://www.ultimate-guitar.com/explore?order=hitstotal_desc&type[]=Chords%@", def[1]];
        NSArray *tabs = UGJSONPath(UGPageData(UGFetch(url, NULL)), @"data.tabs");
        if (![tabs isKindOfClass:[NSArray class]]) continue;
        UGRememberURLs(tabs);
        NSUInteger n = 0;
        for (NSDictionary *t in tabs) {
            NSString *tid = UGStr(t[@"id"]);
            if (!tid.length || [seen containsObject:tid] || ![UGStr(t[@"type"]) isEqualToString:@"Chords"]) continue;
            [seen addObject:tid];
            [entries addObject:@{ @"id": tid, @"name": UGStr(t[@"song_name"]),
                                  @"artist": UGStr(t[@"artist_name"]), @"group": def[0] }];
            if (++n == kPackSize) break;
        }
    }
    if (entries.count) [entries writeToFile:path atomically:YES];
    UGLog(@{ @"kind": @"route", @"route": @"packs-build", @"tabs": @(entries.count) });
    return entries;
}

static NSString *UGPackListXML(NSArray *entries) {
    NSMutableSet *groups = [NSMutableSet set];
    for (NSDictionary *e in entries) [groups addObject:e[@"group"]];
    NSMutableString *xml = [NSMutableString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tabpacks number_of_packs=\"%lu\" number_of_tabs=\"%lu\">\n",
        (unsigned long)groups.count, (unsigned long)entries.count];
    for (NSDictionary *e in entries)
        [xml appendFormat:@"  <item hash=\"%@\" version=\"1\" group=\"%@\" name=\"%@\" artist=\"%@\" new=\"1\"/>\n",
            UGXMLAttr(e[@"id"]), UGXMLAttr(e[@"group"]), UGXMLAttr(e[@"name"]), UGXMLAttr(e[@"artist"])];
    [xml appendString:@"</tabpacks>\n"];
    return xml;
}

// One pack item with its content, in the packs.php content layout: tab body as
// CDATA in <data>, one <chords> element per chord variation. The app re-wraps
// the body in its own CDATA, so "]]>" is broken up rather than split.
static NSString *UGPackItemXML(NSDictionary *entry) {
    NSString *cache = [UGPackCacheDir() stringByAppendingPathComponent:[entry[@"id"] stringByAppendingString:@".xml"]];
    NSString *cached = [NSString stringWithContentsOfFile:cache encoding:NSUTF8StringEncoding error:NULL];
    if (cached.length && [cached rangeOfString:@"<item "].location != NSNotFound) return cached;

    NSDictionary *d = UGFetchTabPage(entry[@"id"], NULL);
    NSString *content = UGJSONPath(d, @"tab_view.wiki_tab.content");
    if (![content isKindOfClass:[NSString class]] || !content.length) return nil;
    id applicature = UGJSONPath(d, @"tab_view.applicature");
    if (![applicature isKindOfClass:[NSDictionary class]]) applicature = nil;

    NSMutableString *xml = [NSMutableString stringWithFormat:
        @"  <item hash=\"%@\" version=\"1\" group=\"%@\" name=\"%@\" artist=\"%@\" new=\"1\"><data><![CDATA[%@]]></data>",
        UGXMLAttr(entry[@"id"]), UGXMLAttr(entry[@"group"]), UGXMLAttr(entry[@"name"]), UGXMLAttr(entry[@"artist"]),
        [UGTabBody(content) stringByReplacingOccurrencesOfString:@"]]>" withString:@"]] >"]];
    for (NSArray *v in UGChordVariations(applicature))
        [xml appendFormat:@"<chords><name>%@</name><txt>%@</txt><app>%@</app><fret>%@</fret></chords>",
            UGXMLAttr(v[0]), v[1], v[2], v[3]];
    [xml appendString:@"</item>\n"];
    [xml writeToFile:cache atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    return xml;
}

// Background warming: own serial queue. Requests coalesce: while a pass runs,
// further requests only mark it to run once more, so passes never pile up.
dispatch_queue_t UGWarmQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("ugrevival.warm", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static void UGWarmPacksPass(void) {
    NSUInteger ready = 0;
    for (NSDictionary *e in UGPackEntries(YES)) {
        @autoreleasepool { if (UGPackItemXML(e)) ready++; }
    }
    UGLog(@{ @"kind": @"route", @"route": @"packs-warm", @"ready": @(ready) });
}

static void UGWarmPacks(void) {
    @synchronized (UGPackLock()) {
        gWarmRequested = YES;
        if (gWarmRunning) return;
        gWarmRunning = YES;
    }
    dispatch_async(UGWarmQueue(), ^{
        @autoreleasepool {
            BOOL again = YES;
            while (again) {
                @synchronized (UGPackLock()) { gWarmRequested = NO; }
                @try {
                    UGWarmPacksPass();
                } @catch (NSException *e) {
                    UGLog(@{ @"kind": @"exception", @"route": @"packs-warm", @"name": e.name ?: @"", @"reason": e.reason ?: @"" });
                }
                @synchronized (UGPackLock()) {
                    again = gWarmRequested;
                    if (!again) gWarmRunning = NO;
                }
            }
        }
    });
}

// packs.php: "list" and POST "update" return the pack list; "items" with
// tabs[<id>]=1 returns those tabs' content.
NSString *UGRoutePacks(NSDictionary *q, NSInteger *status) {
    NSMutableArray *wanted = [NSMutableArray array];
    for (NSString *k in q)
        if ([k hasPrefix:@"tabs["] && [k hasSuffix:@"]"])
            [wanted addObject:[k substringWithRange:NSMakeRange(5, k.length - 6)]];

    NSArray *entries = UGPackEntries(YES);
    if (!wanted.count) {
        UGWarmPacks();
        *status = 200;
        return UGPackListXML(entries ?: @[]);
    }

    // Content: whatever is ready within ~20s of the app's 30s timeout. Missing
    // items stay "not downloaded" in the app, and warming continues meanwhile.
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (NSDictionary *e in entries) byID[e[@"id"]] = e;
    NSDate *start = [NSDate date];
    NSMutableString *xml = [NSMutableString stringWithString:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tabpacks>\n"];
    NSUInteger served = 0;
    for (NSString *tid in wanted) {
        NSDictionary *e = byID[tid];
        if (!e) continue;
        if (-[start timeIntervalSinceNow] > 20) break;
        @autoreleasepool {
            NSString *item = UGPackItemXML(e);
            if (item) { [xml appendString:item]; served++; }
        }
    }
    [xml appendString:@"</tabpacks>\n"];
    UGLog(@{ @"kind": @"route", @"route": @"packs-content", @"wanted": @(wanted.count), @"served": @(served) });
    UGWarmPacks();
    *status = 200;
    return xml;
}
