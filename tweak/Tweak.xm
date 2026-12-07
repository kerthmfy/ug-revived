// UG Revival -- data bridge.
//
// The Ultimate Guitar Tabs 2.1.0 app talks to app.ultimate-guitar.com, which no
// longer answers. This tweak answers the app's requests itself:
//
//   search.php       live: UG's public search page, converted to <results> XML
//   iphone/tab.php   live: UG's public tab page, converted to <tab> XML
//   iphone/top.php   live: UG's public explore charts, converted to <top_tabs> XML
//   anything else    a fixture from /Library/UGRevival/fixtures/<route>.xml, else 503
//
// UG's pages carry their data as HTML-escaped JSON in <div class="js-store"
// data-content="...">. Formats on the app side are in docs/PROTOCOL.md.
//
// Tab content is fetched on the device at runtime and never stored by the tweak
// outside the app's own favorites. The log records routes, statuses, byte counts
// and item counts only -- never titles or tab text.
//
// Log: <app container>/Documents/ug-probe.jsonl

#include <sys/sysctl.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static NSString *const kFixtureDir = @"/Library/UGRevival/fixtures";
static NSString *const kHandledKey = @"UGRevivalHandled";
static NSString *const kUserAgent =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15";
static NSString *const kAppTabURL = @"http://app.ultimate-guitar.com/iphone/tab.php?id=%@&app_version=2.1.0";
static const NSTimeInterval kTopTTL = 24 * 60 * 60;

// ------------------------------------------------------------------ paths

static NSString *UGDocPath(NSString *name) {
    // firstObject is iOS 7+.
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) lastObject];
    return [docs stringByAppendingPathComponent:name];
}

// iPad only: on an iPhone the app's own layouts are already right.
static BOOL UGIsPad(void) {
    return [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

// The app is iPhone-only (UIDeviceFamily 1). On iPad hardware it runs in iPad
// mode anyway: UGRevivalSB keeps SpringBoard from launching it "classic", and
// here UIKit is told the same, so the idiom is iPad and UG Revived's iPad
// layout applies. No Info.plist edit or reinstall is needed. Read from the
// hardware, since userInterfaceIdiom itself is hooked below.
static BOOL UGIsPadHardware(void) {
    static BOOL pad;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char machine[64] = {0};
        size_t len = sizeof(machine) - 1;
        if (sysctlbyname("hw.machine", machine, &len, NULL, 0) == 0)
            pad = strncmp(machine, "iPad", 4) == 0;
    });
    return pad;
}

%hook UIApplication
- (BOOL)_isClassic {
    if (UGIsPadHardware()) return NO;
    return %orig;
}
%end

%hook UIDevice
- (UIUserInterfaceIdiom)userInterfaceIdiom {
    if (UGIsPadHardware()) return UIUserInterfaceIdiomPad;
    return %orig;
}
%end

// ------------------------------------------------------------------ logging

static void UGLog(NSDictionary *entry) {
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

// ------------------------------------------------------------------ text helpers

static NSString *UGStr(id v) {
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    return @"";
}

// NSXMLParser rejects the whole document on one invalid character, so control
// characters (other than tab, LF, CR) and U+FFFE/U+FFFF are dropped.
static NSString *UGXMLClean(NSString *s) {
    NSUInteger n = s.length;
    if (!n) return @"";
    unichar *buf = (unichar *)malloc(n * sizeof(unichar));
    [s getCharacters:buf range:NSMakeRange(0, n)];
    NSUInteger w = 0;
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = buf[i];
        if ((c < 0x20 && c != '\t' && c != '\n' && c != '\r') || c == 0xFFFE || c == 0xFFFF) continue;
        buf[w++] = c;
    }
    NSString *out = [[NSString alloc] initWithCharacters:buf length:w];
    free(buf);
    return out;
}

static NSString *UGXMLAttr(id v) {
    NSString *s = UGXMLClean(UGStr(v));
    s = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    s = [s stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    s = [s stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    s = [s stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    return s;
}

static NSString *UGHTMLEscape(NSString *s) {
    s = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    s = [s stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    return [s stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
}

// HTML entity decoding for js-store data-content. Covers numeric references,
// the XML five, Latin-1 (U+00A0..U+00FF, in order), and a few common symbols.
static NSDictionary *UGEntityTable(void) {
    static NSDictionary *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *t = [NSMutableDictionary dictionary];
        NSArray *latin1 = [@"nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr "
            "deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest "
            "Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml "
            "ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig "
            "agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml "
            "eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml"
            componentsSeparatedByString:@" "];
        for (NSUInteger i = 0; i < latin1.count; i++) t[latin1[i]] = @(0xA0 + i);
        NSDictionary *extra = @{ @"quot": @34, @"amp": @38, @"apos": @39, @"lt": @60, @"gt": @62,
                                 @"ndash": @8211, @"mdash": @8212, @"lsquo": @8216, @"rsquo": @8217,
                                 @"ldquo": @8220, @"rdquo": @8221, @"bull": @8226, @"hellip": @8230,
                                 @"euro": @8364, @"trade": @8482 };
        [t addEntriesFromDictionary:extra];
        table = t;
    });
    return table;
}

static NSString *UGDecodeEntities(NSString *s) {
    NSRange amp = [s rangeOfString:@"&"];
    if (amp.location == NSNotFound) return s;
    NSDictionary *table = UGEntityTable();
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length];
    NSUInteger i = 0, n = s.length;
    while (i < n) {
        NSRange r = [s rangeOfString:@"&" options:0 range:NSMakeRange(i, n - i)];
        if (r.location == NSNotFound) { [out appendString:[s substringFromIndex:i]]; break; }
        [out appendString:[s substringWithRange:NSMakeRange(i, r.location - i)]];
        NSUInteger limit = MIN(n, r.location + 12);
        NSRange semi = [s rangeOfString:@";" options:0 range:NSMakeRange(r.location, limit - r.location)];
        if (semi.location == NSNotFound) { [out appendString:@"&"]; i = r.location + 1; continue; }
        NSString *name = [s substringWithRange:NSMakeRange(r.location + 1, semi.location - r.location - 1)];
        uint32_t cp = 0;
        if ([name hasPrefix:@"#x"] || [name hasPrefix:@"#X"]) {
            unsigned v = 0;
            if ([[NSScanner scannerWithString:[name substringFromIndex:2]] scanHexInt:&v]) cp = v;
        } else if ([name hasPrefix:@"#"]) {
            cp = (uint32_t)[[name substringFromIndex:1] longLongValue];
        } else {
            cp = [table[name] unsignedIntValue];
        }
        if (cp == 0) {
            [out appendString:[s substringWithRange:NSMakeRange(r.location, semi.location - r.location + 1)]];
        } else if (cp > 0xFFFF) {
            cp -= 0x10000;
            unichar pair[2] = { (unichar)(0xD800 + (cp >> 10)), (unichar)(0xDC00 + (cp & 0x3FF)) };
            [out appendString:[NSString stringWithCharacters:pair length:2]];
        } else {
            unichar c = (unichar)cp;
            [out appendString:[NSString stringWithCharacters:&c length:1]];
        }
        i = semi.location + 1;
    }
    return out;
}

static NSString *UGURLEncode(NSString *s) {
    return (__bridge_transfer NSString *)CFURLCreateStringByAddingPercentEscapes(
        NULL, (__bridge CFStringRef)s, NULL, CFSTR("!*'();:@&=+$,/?%#[] "), kCFStringEncodingUTF8);
}

static NSDictionary *UGQuery(NSURL *url) {
    // Repeated keys (type[]=200&type[]=300) are kept as arrays.
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    for (NSString *pair in [url.query ?: @"" componentsSeparatedByString:@"&"]) {
        if (!pair.length) continue;
        NSRange eq = [pair rangeOfString:@"="];
        NSString *k = eq.location == NSNotFound ? pair : [pair substringToIndex:eq.location];
        NSString *v = eq.location == NSNotFound ? @"" : [pair substringFromIndex:eq.location + 1];
        k = [[k stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: k;
        v = [[v stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: v;
        if ([k hasSuffix:@"[]"]) {
            NSMutableArray *a = q[k] ?: [NSMutableArray array];
            [a addObject:v];
            q[k] = a;
        } else {
            q[k] = v;
        }
    }
    return q;
}

// ------------------------------------------------------------------ fetching

// One serial queue for every live fetch. iOS 6 CFNetwork crashed in
// imdb-revival with several synchronous requests alive at once.
static dispatch_queue_t UGFetchQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("ugrevival.fetch", DISPATCH_QUEUE_SERIAL); });
    return q;
}

// Every outgoing request holds this lock, whichever queue it runs on: iOS 6
// CFNetwork crashed in imdb-revival with several synchronous requests alive at
// once. Background warming takes it per request, so user requests wait at most
// one fetch.
static NSRecursiveLock *UGHTTPLock(void) {
    static NSRecursiveLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSRecursiveLock new]; });
    return lock;
}

static NSData *UGFetch(NSString *urlString, NSInteger *statusOut) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]];
    req.timeoutInterval = 25;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [req setValue:kUserAgent forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"text/html" forHTTPHeaderField:@"Accept"];
    // Our own request to UG must not be intercepted by our own protocol.
    [NSURLProtocol setProperty:@YES forKey:kHandledKey inRequest:req];

    NSHTTPURLResponse *resp = nil;
    NSError *err = nil;
    NSDate *start = [NSDate date];
    NSData *body = nil;
    [UGHTTPLock() lock];
    @try {
        body = [NSURLConnection sendSynchronousRequest:req returningResponse:(NSURLResponse **)&resp error:&err];
    } @finally {
        [UGHTTPLock() unlock];
    }
    NSInteger status = [resp isKindOfClass:[NSHTTPURLResponse class]] ? resp.statusCode : 0;
    if (statusOut) *statusOut = status;

    UGLog(@{ @"kind": @"fetch", @"host": req.URL.host ?: @"", @"status": @(status),
             @"bytes": @(body.length), @"ms": @((int)(-[start timeIntervalSinceNow] * 1000)),
             @"error": err ? [NSString stringWithFormat:@"%@ %ld", err.domain, (long)err.code] : [NSNull null] });
    return status == 200 ? body : nil;
}

// Walks dotted keys through decoded JSON. A step that is not a dictionary ends
// the walk with nil: unlike valueForKeyPath:, an unexpected shape cannot throw
// (the background warming queues have nothing to catch it).
static id UGJSONPath(id root, NSString *path) {
    id v = root;
    for (NSString *key in [path componentsSeparatedByString:@"."]) {
        if (![v isKindOfClass:[NSDictionary class]]) return nil;
        v = ((NSDictionary *)v)[key];
    }
    return v;
}

// Returns store.page.data from a UG page, or nil.
static NSDictionary *UGPageData(NSData *html) {
    if (!html.length) return nil;
    NSString *page = [[NSString alloc] initWithData:html encoding:NSUTF8StringEncoding];
    if (!page) return nil;
    NSRange marker = [page rangeOfString:@"class=\"js-store\""];
    if (marker.location == NSNotFound) return nil;
    NSRange open = [page rangeOfString:@"data-content=\"" options:0
                                 range:NSMakeRange(marker.location, page.length - marker.location)];
    if (open.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(open);
    NSRange close = [page rangeOfString:@"\"" options:0 range:NSMakeRange(start, page.length - start)];
    if (close.location == NSNotFound) return nil;

    NSString *json = UGDecodeEntities([page substringWithRange:NSMakeRange(start, close.location - start)]);
    NSData *jsonData = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (!jsonData) return nil;
    id root = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
    id data = UGJSONPath(root, @"store.page.data");
    return [data isKindOfClass:[NSDictionary class]] ? data : nil;
}

// ------------------------------------------------------------------ id -> tab URL

// UG tab pages are only reachable by their full URL (/tab/<artist>/<slug>-<id>);
// /tab/<id> is a 404. The app only knows the id, so every listing we serve
// records id -> URL here. UGFetchQueue and UGWarmQueue both use the map, so
// every access holds UGURLLock().
static NSObject *UGURLLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

// Call with UGURLLock() held.
static NSMutableDictionary *UGURLMap(void) {
    static NSMutableDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = [NSMutableDictionary dictionaryWithContentsOfFile:UGDocPath(@"ug-revival-urls.plist")] ?: [NSMutableDictionary dictionary];
    });
    return map;
}

static NSString *UGURLForKey(NSString *key) {
    @synchronized (UGURLLock()) { return UGURLMap()[key]; }
}

static void UGRememberURLs(NSArray *items) {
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

// ------------------------------------------------------------------ type mapping

// UG web type -> the app's type string. nil = not renderable by this app
// (Guitar Pro, Power, Video, Official, MuseScore need players it doesn't have).
static NSString *UGAppType(NSString *ugType) {
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        m = @{ @"Chords": @"chords", @"Ukulele Chords": @"chords", @"Tabs": @"tabs",
               @"Bass Tabs": @"bass", @"Drum Tabs": @"drums" };
    });
    return m[ugType];
}

static NSString *UGDate(id unix) {
    double ts = [UGStr(unix) doubleValue];
    if (ts <= 0) return @"2012-01-01 00:00:00";
    static NSDateFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [[NSDateFormatter alloc] init];
        f.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        f.timeZone = [NSTimeZone timeZoneWithName:@"UTC"];
        f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    });
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:ts]];
}

static NSString *UGRating(id r) {
    return [NSString stringWithFormat:@"%.2f", [UGStr(r) doubleValue]];
}

// ------------------------------------------------------------------ routes

typedef struct { NSInteger status; __unsafe_unretained NSString *note; } UGStatus;

static NSString *UGEmptyResults(void) {
    return @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<results page=\"1\" total=\"0\" bands_found=\"0\"></results>\n";
}

// Lowercase letters and digits only, so "The Weeknd" == "the weeknd!".
static NSString *UGNormalizeName(NSString *s) {
    NSMutableString *out = [NSMutableString string];
    NSString *l = [s lowercaseString];
    for (NSUInteger i = 0; i < l.length; i++) {
        unichar c = [l characterAtIndex:i];
        if ([[NSCharacterSet alphanumericCharacterSet] characterIsMember:c]) [out appendFormat:@"%C", c];
    }
    return out;
}

// Search rows for any list of UG tab dicts. Returns the number kept.
static NSUInteger UGAppendResultRows(NSMutableString *xml, NSArray *tabs) {
    NSUInteger kept = 0;
    for (NSDictionary *r in tabs) {
        if (![r isKindOfClass:[NSDictionary class]]) continue;
        NSString *type = UGAppType(UGStr(r[@"type"]));
        if (!type || !UGStr(r[@"id"]).length) continue;
        kept++;
        [xml appendFormat:@"  <result id=\"%@\" name=\"%@\" artist=\"%@\" type=\"%@\" type_2=\"\" version=\"%@\" "
                           "url=\"%@\" rating=\"%@\" votes=\"%@\" tuning=\"E A D G B E\" date=\"%@\"/>\n",
            UGXMLAttr(r[@"id"]), UGXMLAttr(r[@"song_name"]), UGXMLAttr(r[@"artist_name"]), type,
            UGXMLAttr(r[@"version"]), UGXMLAttr([NSString stringWithFormat:kAppTabURL, UGStr(r[@"id"])]),
            UGRating(r[@"rating"]), UGXMLAttr(r[@"votes"]), UGDate(r[@"date"])];
    }
    return kept;
}

// Artists have no numeric id in UG's search filters, so the app gets a stable
// id derived from the artist URL, and the URL is remembered under "band:<id>".
static NSString *UGBandID(NSString *artistPath) {
    uint32_t h = 2166136261u;  // FNV-1a
    for (NSUInteger i = 0; i < artistPath.length; i++) { h ^= [artistPath characterAtIndex:i]; h *= 16777619u; }
    return [NSString stringWithFormat:@"%u", (h & 0x7FFFFFFF) | 1];
}

// An artist's tabs, from their UG artist page. The app pages from 1.
static NSString *UGRouteBand(NSString *bandID, NSInteger page, NSInteger *status) {
    NSString *path = UGURLForKey([@"band:" stringByAppendingString:bandID]);
    if (!path) { *status = 200; return UGEmptyResults(); }
    NSString *url = [NSString stringWithFormat:@"https://www.ultimate-guitar.com%@%@", path,
                     page > 1 ? [NSString stringWithFormat:@"?page=%ld", (long)page] : @""];
    NSInteger st = 0;
    NSDictionary *d = UGPageData(UGFetch(url, &st));
    if (!d) { *status = 503; return nil; }

    NSMutableArray *tabs = [NSMutableArray array];
    for (NSString *k in @[ @"top_tabs", @"album_tabs", @"other_tabs", @"feat_tabs" ]) {
        if ([d[k] isKindOfClass:[NSArray class]]) [tabs addObjectsFromArray:d[k]];
    }
    UGRememberURLs(tabs);
    id pages = UGJSONPath(d, @"pagination.pages");
    NSInteger total = [pages isKindOfClass:[NSArray class]] ? (NSInteger)[pages count] : 1;

    NSMutableString *xml = [NSMutableString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<results page=\"%ld\" total=\"%ld\" bands_found=\"0\">\n",
        (long)page, (long)MAX(total, 1)];
    NSUInteger kept = UGAppendResultRows(xml, tabs);
    [xml appendString:@"</results>\n"];
    UGLog(@{ @"kind": @"route", @"route": @"band", @"tabs": @(tabs.count), @"kept": @(kept), @"pages": @(total) });
    *status = 200;
    return xml;
}

static NSString *UGRouteTab(NSDictionary *q, NSInteger *status);

// "Random tab": a random entry from the cached Top 100, served as a full tab.
static NSString *UGRouteRandom(NSInteger *status) {
    NSString *top = [NSString stringWithContentsOfFile:UGDocPath(@"ug-revival-top.xml") encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *ids = [NSMutableArray array];
    if (top) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"tab\\.php\\?id=(\\d+)" options:0 error:NULL];
        for (NSTextCheckingResult *m in [re matchesInString:top options:0 range:NSMakeRange(0, top.length)])
            [ids addObject:[top substringWithRange:[m rangeAtIndex:1]]];
    }
    if (!ids.count) { *status = 503; return nil; }
    return UGRouteTab(@{ @"id": ids[arc4random_uniform((uint32_t)ids.count)] }, status);
}

static NSString *UGRouteSearch(NSDictionary *q, NSInteger *status) {
    if ([q[@"band_id"] length]) return UGRouteBand(q[@"band_id"], MAX(1, [q[@"page"] integerValue]), status);
    if ([q[@"random"] isEqual:@"1"]) return UGRouteRandom(status);

    NSString *value = q[@"value"] ?: @"";
    NSInteger page = MAX(1, [q[@"page"] integerValue]);
    NSMutableString *url = [NSMutableString stringWithFormat:
        @"https://www.ultimate-guitar.com/search.php?search_type=title&value=%@&page=%ld",
        UGURLEncode(value), (long)page];
    // The app's numeric type codes are UG's own and the web search accepts them.
    for (NSString *t in q[@"type[]"]) [url appendFormat:@"&type[]=%@", UGURLEncode(t)];

    NSInteger st = 0;
    NSDictionary *d = UGPageData(UGFetch(url, &st));
    if (!d) { *status = st == 404 ? 200 : 503; return st == 404 ? UGEmptyResults() : nil; }

    NSArray *results = [d[@"results"] isKindOfClass:[NSArray class]] ? d[@"results"] : @[];
    UGRememberURLs(results);

    NSInteger pages = [UGJSONPath(d, @"pagination.total") integerValue];
    NSMutableString *xml = [NSMutableString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<results page=\"%ld\" total=\"%ld\" bands_found=\"0\">\n",
        (long)page, (long)MAX(pages, 0)];

    // Artists come from the results themselves: UG's "bands" filter on the
    // search page is a global top-artists list, not matched to the query.
    // Distinct artists in result order, first page only.
    NSMutableArray *artists = [NSMutableArray array];   // @[name, path]
    NSMutableSet *artistPaths = [NSMutableSet set];
    for (NSDictionary *r in results) {
        if (![r isKindOfClass:[NSDictionary class]]) continue;
        NSString *path = UGStr(r[@"artist_url"]);
        if ([path hasPrefix:@"https://www.ultimate-guitar.com/"]) path = [path substringFromIndex:31];
        if (![path hasPrefix:@"/artist/"] || [artistPaths containsObject:path]) continue;
        [artistPaths addObject:path];
        [artists addObject:@[ UGStr(r[@"artist_name"]), path ]];
    }
    NSUInteger bands = 0;
    if (page == 1) {
        @synchronized (UGURLLock()) {
            NSMutableDictionary *map = UGURLMap();
            for (NSArray *a in artists) {
                NSString *bid = UGBandID(a[1]);
                map[[@"band:" stringByAppendingString:bid]] = a[1];
                [xml appendFormat:@"  <band name=\"%@\" url=\"%@\" tabs_count=\"0\" id=\"%@\"/>\n",
                    UGXMLAttr(a[0]), UGXMLAttr([@"https://www.ultimate-guitar.com" stringByAppendingString:a[1]]), bid];
                if (++bands == 5) break;
            }
            if (bands) [map writeToFile:UGDocPath(@"ug-revival-urls.plist") atomically:YES];
        }
    }

    NSUInteger kept = UGAppendResultRows(xml, results);

    // The app's artist search is a title search filtered on the device, so an
    // artist only shows the few songs on this page. When the query names one of
    // the matched artists, that artist's own tabs are appended (first page).
    NSUInteger artistRows = 0;
    if (page == 1) {
        NSString *want = UGNormalizeName(value);
        for (NSArray *a in artists) {
            NSString *path = a[1];
            if (![UGNormalizeName(a[0]) isEqualToString:want]) continue;
            NSDictionary *ad = UGPageData(UGFetch([@"https://www.ultimate-guitar.com" stringByAppendingString:path], NULL));
            NSMutableSet *seen = [NSMutableSet set];
            for (NSDictionary *r in results) if ([r isKindOfClass:[NSDictionary class]]) [seen addObject:UGStr(r[@"id"])];
            NSMutableArray *extra = [NSMutableArray array];
            for (NSString *k in @[ @"top_tabs", @"album_tabs", @"other_tabs", @"feat_tabs" ]) {
                if (![ad[k] isKindOfClass:[NSArray class]]) continue;
                for (NSDictionary *t in ad[k]) {
                    if (![t isKindOfClass:[NSDictionary class]] || [seen containsObject:UGStr(t[@"id"])]) continue;
                    [seen addObject:UGStr(t[@"id"])];
                    [extra addObject:t];
                }
            }
            UGRememberURLs(extra);
            artistRows = UGAppendResultRows(xml, extra);
            break;
        }
    }
    [xml appendString:@"</results>\n"];
    UGLog(@{ @"kind": @"route", @"route": @"search", @"results": @(results.count), @"kept": @(kept),
             @"bands": @(bands), @"artist_rows": @(artistRows), @"pages": @(pages) });
    *status = 200;
    return xml;
}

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

// A literal "]]>" would end a CDATA section early.
static NSString *UGCDATASafe(NSString *s) {
    return [s stringByReplacingOccurrencesOfString:@"]]>" withString:@"]]]]><![CDATA[>"];
}

// UG applicature -> chord variations as @[name, txt, app, fret]. UG lists
// strings high e first; the app's diagrams read low E first. Frets are
// absolute; -1 is a muted string. Only 6-string shapes are kept (ukulele
// shapes have 4 and the app draws 6). At most 4 variations per chord.
static NSArray *UGChordVariations(NSDictionary *applicature) {
    NSMutableArray *out = [NSMutableArray array];
    if (![applicature isKindOfClass:[NSDictionary class]]) return out;
    for (NSString *name in applicature) {
        NSArray *vars = applicature[name];
        if (![vars isKindOfClass:[NSArray class]]) continue;
        NSUInteger n = 0;
        for (NSDictionary *v in vars) {
            if (![v isKindOfClass:[NSDictionary class]]) continue;
            NSArray *frets = v[@"frets"], *fingers = v[@"fingers"];
            if (![frets isKindOfClass:[NSArray class]] || frets.count != 6 || [frets containsObject:[NSNull null]]) continue;
            NSMutableArray *txt = [NSMutableArray array], *app = [NSMutableArray array];
            for (NSInteger i = 5; i >= 0; i--) {
                NSInteger f = [frets[i] integerValue];
                [txt addObject:f < 0 ? @"x" : [@(f) stringValue]];
                NSInteger g = [fingers isKindOfClass:[NSArray class]] && i < (NSInteger)fingers.count ? [UGStr(fingers[i]) integerValue] : 0;
                [app addObject:[@(MAX(g, 0)) stringValue]];
            }
            [out addObject:@[ name, [txt componentsJoinedByString:@" "], [app componentsJoinedByString:@" "],
                              [@(MAX(1, [UGStr(v[@"fret"]) integerValue])) stringValue] ]];
            if (++n == 4) break;
        }
    }
    return out;
}

// Chord diagrams in the tab.php layout: one <chord> per name, its variations
// inside. vars: @[name, txt, app, fret] as built by UGChordVariations.
static NSString *UGChordsXMLFromVariations(NSArray *vars) {
    if (!vars.count) return @"";
    NSMutableString *xml = [NSMutableString stringWithString:@"  <chords>\n"];
    NSString *current = nil;
    for (NSArray *v in vars) {
        if (![v[0] isEqualToString:current]) {
            if (current) [xml appendString:@"</variations></chord>\n"];
            current = v[0];
            [xml appendFormat:@"    <chord><name>%@</name><variations>", UGXMLAttr(current)];
        }
        [xml appendFormat:@"<variation><txt>%@</txt><app>%@</app><fret>%@</fret></variation>", v[1], v[2], v[3]];
    }
    [xml appendString:@"</variations></chord>\n  </chords>\n"];
    return xml;
}

static NSString *UGChordsXML(NSDictionary *applicature) {
    return UGChordsXMLFromVariations(UGChordVariations(applicature));
}

// ------------------------------------------------------------------ transpose
//
// Transposing asks ajax.get_applicatures.php for diagrams of the new chord
// names, with sendSynchronousRequest: on the main thread (the UI freezes until
// it answers). It is answered locally and at once: each requested chord is
// matched to one of the open tab's own chords transposed by k semitones, and
// that shape is moved up k frets (open strings become fretted).
static NSObject *UGChordLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

static NSArray *gTabChords;   // last tab's @[name, txt, app, fret] variations, guarded by UGChordLock()

static void UGRememberTabChords(NSArray *vars) {
    @synchronized (UGChordLock()) { gTabChords = vars; }
}

static NSInteger UGPitch(NSString *note) {
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        m = @{ @"C": @0, @"B#": @0, @"C#": @1, @"Db": @1, @"D": @2, @"D#": @3, @"Eb": @3, @"E": @4, @"Fb": @4,
               @"F": @5, @"E#": @5, @"F#": @6, @"Gb": @6, @"G": @7, @"G#": @8, @"Ab": @8, @"A": @9,
               @"A#": @10, @"Bb": @10, @"B": @11, @"Cb": @11 };
    });
    NSNumber *p = m[note];
    return p ? p.integerValue : -1;
}

// "F#m7/C#" -> root pitch, suffix "m7", bass pitch (or -1).
static BOOL UGSplitChord(NSString *name, NSInteger *root, NSString **suffix, NSInteger *bass) {
    if (name.length < 1) return NO;
    NSUInteger rl = (name.length > 1 && ([name characterAtIndex:1] == '#' || [name characterAtIndex:1] == 'b')) ? 2 : 1;
    *root = UGPitch([name substringToIndex:rl]);
    if (*root < 0) return NO;
    NSString *rest = [name substringFromIndex:rl];
    *bass = -1;
    NSRange slash = [rest rangeOfString:@"/" options:NSBackwardsSearch];
    if (slash.location != NSNotFound) {
        NSInteger b = UGPitch([rest substringFromIndex:slash.location + 1]);
        if (b >= 0) { *bass = b; rest = [rest substringToIndex:slash.location]; }
    }
    *suffix = rest;
    return YES;
}

static NSArray *UGShiftShape(NSArray *v, NSInteger k) {
    NSArray *frets = [v[1] componentsSeparatedByString:@" "];
    NSInteger hi = 0, lo = 99;
    for (NSString *f in frets) if (![f isEqualToString:@"x"]) { hi = MAX(hi, f.integerValue); lo = MIN(lo, f.integerValue); }
    if (hi + k > 14 && lo - (12 - k) >= 1) k -= 12;   // move down an octave if it would run off the neck
    NSMutableArray *out = [NSMutableArray array];
    NSInteger base = 99;
    for (NSString *f in frets) {
        if ([f isEqualToString:@"x"]) { [out addObject:@"x"]; continue; }
        NSInteger n = f.integerValue + k;
        [out addObject:[@(n) stringValue]];
        if (n > 0) base = MIN(base, n);
    }
    return @[ v[0], [out componentsJoinedByString:@" "], @"0 0 0 0 0 0", [@(base == 99 ? 1 : MAX(1, base)) stringValue] ];
}

static NSString *UGRouteApplicatures(NSDictionary *q) {
    NSArray *tabChords;
    @synchronized (UGChordLock()) { tabChords = gTabChords; }
    NSSet *skip = [NSSet setWithObjects:@"tuning", @"iphone", @"app_version", @"app_platform", @"app_name", @"device_id", nil];
    NSMutableArray *out = [NSMutableArray array];
    NSUInteger matched = 0, wanted = 0;
    for (NSString *want in q) {
        if ([skip containsObject:want] || [want hasSuffix:@"[]"]) continue;
        wanted++;
        NSInteger wr, wb; NSString *ws;
        if (!UGSplitChord(want, &wr, &ws, &wb)) continue;
        NSUInteger added = 0;
        for (NSArray *v in tabChords) {
            NSInteger r, b; NSString *sfx;
            if (!UGSplitChord(v[0], &r, &sfx, &b) || ![sfx isEqualToString:ws] || (b < 0) != (wb < 0)) continue;
            NSInteger k = ((wr - r) % 12 + 12) % 12;
            if (b >= 0 && (b + k) % 12 != wb) continue;
            NSArray *shifted = UGShiftShape(v, k);
            [out addObject:@[ want, shifted[1], shifted[2], shifted[3] ]];
            if (++added == 2) break;
        }
        if (added) matched++;
    }
    UGLog(@{ @"kind": @"route", @"route": @"applicatures", @"wanted": @(wanted), @"matched": @(matched) });
    return [NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tab>\n%@</tab>\n",
            out.count ? UGChordsXMLFromVariations(out) : @"  <chords></chords>\n"];
}

// A UG tab page by tab id (the URL must have been seen in an earlier listing).
static NSDictionary *UGFetchTabPage(NSString *tid, NSInteger *status) {
    NSString *url = tid.length ? UGURLForKey(tid) : nil;
    if (!url) { if (status) *status = 404; return nil; }
    return UGPageData(UGFetch(url, status));
}

static NSString *UGRouteTab(NSDictionary *q, NSInteger *status) {
    // The Tab Pro demo and bulk favorite refresh aren't bridged yet.
    if (q[@"get_demo"] || q[@"ids[]"]) { *status = 503; return nil; }

    NSInteger st = 0;
    NSDictionary *d = UGFetchTabPage(q[@"id"], &st);
    if (st == 404 && !d) {
        UGLog(@{ @"kind": @"route", @"route": @"tab", @"error": @"unknown id" });
        *status = 404;
        return nil;
    }
    NSDictionary *tab = d[@"tab"];
    NSString *content = UGJSONPath(d, @"tab_view.wiki_tab.content");
    if (![tab isKindOfClass:[NSDictionary class]] || ![content isKindOfClass:[NSString class]] || !content.length) {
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
    UGRememberTabChords(UGChordVariations(applicature));
    NSString *xml = [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
         "<tab id=\"%1$@\" tab_id=\"%1$@\" name=\"%2$@\" artist=\"%3$@\" type=\"%4$@\" type_2=\"\" version=\"%5$@\" "
         "only_vesion=\"0\" only_version=\"0\" onlyversion=\"0\" rating=\"%6$@\" votes=\"%7$@\" url=\"%8$@\" "
         "username=\"%9$@\" userid=\"%10$@\" gp_url=\"\" midi_url=\"\" tuning=\"%11$@\" date=\"%12$@\">\n"
         "  <content><![CDATA[%13$@]]></content>\n%14$@</tab>\n",
        UGXMLAttr(tab[@"id"]), UGXMLAttr(tab[@"song_name"]), UGXMLAttr(tab[@"artist_name"]), type,
        UGXMLAttr(tab[@"version"]), UGRating(tab[@"rating"]), UGXMLAttr(tab[@"votes"]),
        UGXMLAttr([NSString stringWithFormat:kAppTabURL, UGStr(tab[@"id"])]),
        UGXMLAttr(tab[@"username"]), UGXMLAttr(tab[@"user_id"]),
        UGXMLAttr([tuning isKindOfClass:[NSString class]] ? tuning : @"E A D G B E"),
        UGDate(tab[@"date"]), UGCDATASafe(UGTabBody(content)), chords];

    UGLog(@{ @"kind": @"route", @"route": @"tab", @"content_chars": @(content.length),
             @"chords": @([applicature count]), @"has_diagrams": @(chords.length > 0) });
    *status = 200;
    return xml;
}

// Top 100. The app rejects the whole reply when any category holds 1..99
// entries, so each category is either >= 100 renderable entries or empty.
static NSString *UGBuildTop(void) {
    // app category -> explore type filter ("" = all types). NSNull = always empty.
    // all_with_tab_pro reuses the "all" rows: the app opens Top 100 on that list
    // (isTabProNeeded), and Tab Pro entries are not renderable here anyway.
    NSArray *cats = @[ @[@"all", @""], @[@"all_with_tab_pro", @"=all"], @[@"chords", @"Chords"],
                       @[@"tabs", @"Tabs"], @[@"tab_pro", [NSNull null]], @[@"bass_tabs", @"Bass Tabs"],
                       @[@"drum_tabs", @"Drum Tabs"] ];
    NSMutableString *xml = [NSMutableString stringWithString:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<top_tabs>\n"];
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    NSMutableDictionary *built = [NSMutableDictionary dictionary];
    NSUInteger filled = 0;

    for (NSArray *c in cats) {
        NSString *cat = c[0];
        NSMutableArray *rows = [NSMutableArray array];
        if ([c[1] isKindOfClass:[NSString class]] && [c[1] hasPrefix:@"="]) {
            [rows addObjectsFromArray:built[[c[1] substringFromIndex:1]] ?: @[]];
        } else if (![c[1] isKindOfClass:[NSNull class]]) {
            for (NSInteger page = 1; page <= 3 && rows.count < 100; page++) {
                NSMutableString *url = [NSMutableString stringWithFormat:
                    @"https://www.ultimate-guitar.com/explore?order=hitstotal_desc&page=%ld", (long)page];
                if ([c[1] length]) [url appendFormat:@"&type[]=%@", UGURLEncode(c[1])];
                NSDictionary *d = UGPageData(UGFetch(url, NULL));
                NSArray *tabs = UGJSONPath(d, @"data.tabs");
                if (![tabs isKindOfClass:[NSArray class]] || !tabs.count) break;
                UGRememberURLs(tabs);
                for (NSDictionary *t in tabs) {
                    if (![t isKindOfClass:[NSDictionary class]]) continue;
                    if (UGAppType(UGStr(t[@"type"])) && UGStr(t[@"id"]).length) [rows addObject:t];
                    if (rows.count == 100) break;
                }
            }
        }
        if (rows.count < 100) [rows removeAllObjects];
        built[cat] = rows;
        counts[cat] = @(rows.count);
        if (rows.count) filled++;

        [xml appendFormat:@"  <%@>\n", cat];
        NSInteger hits = 100000;
        for (NSDictionary *t in rows) {
            [xml appendFormat:@"    <result name=\"%@\" name_art=\"%@\" url=\"%@\" hits=\"%ld\" type=\"%@\" rating=\"%@\" "
                               "version=\"%@\" type2=\"\" only_version=\"0\"/>\n",
                UGXMLAttr(t[@"song_name"]), UGXMLAttr(t[@"artist_name"]),
                UGXMLAttr([NSString stringWithFormat:kAppTabURL, UGStr(t[@"id"])]), (long)hits--,
                UGAppType(UGStr(t[@"type"])), UGRating(t[@"rating"]), UGXMLAttr(t[@"version"])];
        }
        [xml appendFormat:@"  </%@>\n", cat];
    }
    [xml appendString:@"</top_tabs>\n"];
    UGLog(@{ @"kind": @"route", @"route": @"top-build", @"counts": counts });
    return filled ? xml : nil;
}

// Call on UGFetchQueue only.
static NSString *UGRouteTop(NSInteger *status) {
    NSString *path = UGDocPath(@"ug-revival-top.xml");
    NSDate *mtime = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
    NSString *cached = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!cached.length) cached = nil;   // an empty file is not a cache: rebuild
    if (cached && mtime && -[mtime timeIntervalSinceNow] < kTopTTL) { *status = 200; return cached; }

    NSString *fresh = UGBuildTop();
    if (fresh) {
        [fresh writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        *status = 200;
        return fresh;
    }
    // Stale beats nothing.
    *status = cached ? 200 : 503;
    return cached;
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
    if (cached.length) return cached;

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
static dispatch_queue_t UGWarmQueue(void) {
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
static NSString *UGRoutePacks(NSDictionary *q, NSInteger *status) {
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

// ------------------------------------------------------------------ small routes

// News images. UG's article images are full-size photos (up to ~3 MB). The feed
// points the app at a tweak URL instead:
//   http://app.ultimate-guitar.com/iphone/newsimg/<hex of source URL>/<file name>
// The file name stays last so CORENewsProxy -getImages saves it under the same
// name as before. The tweak fetches the original and serves a 640 px JPEG.
static NSString *UGHex(NSString *s) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *b = (const unsigned char *)d.bytes;
    NSMutableString *out = [NSMutableString stringWithCapacity:d.length * 2];
    for (NSUInteger i = 0; i < d.length; i++) [out appendFormat:@"%02x", b[i]];
    return out;
}

static NSString *UGUnhex(NSString *hex) {
    if (hex.length % 2) return nil;
    NSMutableData *d = [NSMutableData dataWithCapacity:hex.length / 2];
    for (NSUInteger i = 0; i < hex.length; i += 2) {
        unsigned v = 0;
        if (![[NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&v]) return nil;
        unsigned char c = (unsigned char)v;
        [d appendBytes:&c length:1];
    }
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

static NSString *UGNewsImageURL(NSString *source) {
    if (![source hasPrefix:@"https://"] && ![source hasPrefix:@"http://"]) return source;
    return [NSString stringWithFormat:@"http://app.ultimate-guitar.com/iphone/newsimg/%@/%@",
            UGHex(source), source.lastPathComponent];
}

// Downscale with ImageIO: decodes straight to the thumbnail size, so a 3 MB
// photo is never held at full resolution on a 512 MB iPad 2.
static NSData *UGThumbnailJPEG(NSData *image, CGFloat maxPixels) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)image, NULL);
    if (!src) return nil;
    NSDictionary *opts = @{ (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                            (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                            (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(maxPixels) };
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (!thumb) return nil;
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.jpeg"), 1, NULL);
    if (dst) {
        CGImageDestinationAddImage(dst, thumb, (__bridge CFDictionaryRef)@{ (__bridge id)kCGImageDestinationLossyCompressionQuality: @0.75 });
        if (!CGImageDestinationFinalize(dst)) out = nil;
        CFRelease(dst);
    }
    CGImageRelease(thumb);
    return out.length ? out : nil;
}

static NSData *UGRouteNewsImage(NSURL *url, NSInteger *status) {
    NSArray *parts = url.path.pathComponents;   // "/", "iphone", "newsimg", hex, name
    NSString *source = parts.count >= 5 ? UGUnhex(parts[3]) : nil;
    if (![source hasPrefix:@"http"]) { *status = 404; return nil; }
    NSData *full = UGFetch(source, NULL);
    NSData *small = full ? UGThumbnailJPEG(full, 640) : nil;
    UGLog(@{ @"kind": @"route", @"route": @"newsimg", @"in": @(full.length), @"out": @(small.length) });
    *status = small ? 200 : 503;
    return small;
}

// News title/description: CORENewsProxy reads these two only through
// parser:foundCDATA: (foundCharacters: ignores them), and drops them into its
// HTML article template, so the text is HTML-escaped inside a CDATA section.
static NSString *UGNewsCDATA(NSString *raw) {
    NSString *s = UGHTMLEscape(UGXMLClean(UGDecodeEntities(raw)));
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return [NSString stringWithFormat:@"<![CDATA[%@]]>", UGCDATASafe(s)];
}

// News ("What's new"): UG's public news RSS, reshaped to what CORENewsProxy
// reads (item/title/description/guid/pubDate, plus <image> from the enclosure).
static NSString *UGRouteNews(NSInteger *status) {
    NSData *rss = UGFetch(@"https://www.ultimate-guitar.com/article/rss-article/category?category_id=2", NULL);
    NSString *text = rss ? [[NSString alloc] initWithData:rss encoding:NSUTF8StringEncoding] : nil;
    if (!text) { *status = 503; return nil; }

    NSRegularExpression *itemRE = [NSRegularExpression regularExpressionWithPattern:@"<item>(.*?)</item>"
                                                                            options:NSRegularExpressionDotMatchesLineSeparators error:NULL];
    NSRegularExpression *encRE = [NSRegularExpression regularExpressionWithPattern:@"<enclosure[^>]*url=\"([^\"]+)\"" options:0 error:NULL];
    NSString *(^field)(NSString *, NSString *) = ^NSString *(NSString *item, NSString *tag) {
        NSString *pat = [NSString stringWithFormat:@"<%@>(?:<!\\[CDATA\\[)?(.*?)(?:\\]\\]>)?</%@>", tag, tag];
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pat options:NSRegularExpressionDotMatchesLineSeparators error:NULL];
        NSTextCheckingResult *m = [re firstMatchInString:item options:0 range:NSMakeRange(0, item.length)];
        return m ? [item substringWithRange:[m rangeAtIndex:1]] : @"";
    };

    NSMutableString *xml = [NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<rss version=\"2.0\"><channel><title>Ultimate Guitar News</title>\n"];
    NSUInteger n = 0;
    for (NSTextCheckingResult *m in [itemRE matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSString *item = [text substringWithRange:[m rangeAtIndex:1]];
        NSTextCheckingResult *enc = [encRE firstMatchInString:item options:0 range:NSMakeRange(0, item.length)];
        NSString *image = enc ? [item substringWithRange:[enc rangeAtIndex:1]] : @"";
        // CORENewsProxy commits an item when it reads <guid>, from the title,
        // description, pubDate and deleted values seen so far, then attaches
        // <image> to that last item. A nil title ends initWithObjectsAndKeys:
        // early (the item keeps only imageUrl), and its filter keeps only
        // deleted == "0". So: CDATA title/description, this order, <deleted>0.
        [xml appendFormat:@"<item><title>%@</title><description>%@</description><pubDate>%@</pubDate>"
                           "<deleted>0</deleted><guid>%@</guid><image>%@</image></item>\n",
            UGNewsCDATA(field(item, @"title")), UGNewsCDATA(field(item, @"description")),
            UGXMLAttr(field(item, @"pubDate")), UGXMLAttr(field(item, @"guid")), UGXMLAttr(UGNewsImageURL(UGDecodeEntities(image)))];
        if (++n == 30) break;
    }
    [xml appendString:@"</channel></rss>\n"];
    UGLog(@{ @"kind": @"route", @"route": @"news", @"items": @(n) });
    *status = 200;
    return xml;
}

// Accounts are local: UG's old account API is gone, and the request (with the
// md5 password) never leaves the device. Any login succeeds.
static NSString *UGRouteUser(NSInteger *status) {
    *status = 200;
    return @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<response session_id=\"ugrevival-local\" user_id=\"1\"/>\n";
}

// Favorites live on the device. Backup/restore (GET, JSON) and sync/union
// (POST, XML) all report "nothing to synchronize".
static NSString *UGRouteFavorites(NSString *method, NSInteger *status) {
    *status = 200;
    if ([method isEqualToString:@"POST"])
        return @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<response></response>\n";
    return @"{\"error_code\":0,\"tab_items\":[]}";
}

// Ratings are kept by the app; the reply echoes the user's own vote.
static NSString *UGRouteVote(NSDictionary *q, NSInteger *status) {
    *status = 200;
    return [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<response error_code=\"0\"><tab_item id=\"%@\" votes=\"1\" rating=\"%@\"/></response>\n",
        UGXMLAttr(q[@"tab_id"]), UGXMLAttr(q[@"rating"])];
}

// ------------------------------------------------------------------ protocol

static BOOL UGIsUGHost(NSURL *url) {
    NSString *host = url.host.lowercaseString;
    return [host isEqualToString:@"ultimate-guitar.com"] || [host hasSuffix:@".ultimate-guitar.com"];
}

static NSString *UGRouteName(NSURL *url) {
    NSString *last = url.path.lastPathComponent;
    if (!last.length || [last isEqualToString:@"/"]) return @"index";
    return [last stringByDeletingPathExtension];
}

@interface UGServeProtocol : NSURLProtocol {
    NSThread *_clientThread;  // the thread startLoading ran on
    BOOL _stopped;            // read and written on _clientThread only
}
@end

@implementation UGServeProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    if ([NSURLProtocol propertyForKey:kHandledKey inRequest:request]) return NO;
    NSString *scheme = request.URL.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return NO;
    return UGIsUGHost(request.URL);
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

// The client is only ever called on the thread that called startLoading.
- (void)deliver:(NSArray *)result {
    BOOL stopped;
    @synchronized (self) { stopped = _stopped; }
    if (stopped) return;
    NSInteger status = [result[0] integerValue];
    NSData *data = result[1];
    NSString *ctype = result.count > 2 ? result[2] : @"text/xml; charset=utf-8";
    NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
                                                          statusCode:status
                                                         HTTPVersion:@"HTTP/1.1"
                                                        headerFields:@{ @"Content-Type": ctype,
                                                                        @"Content-Length": [@(data.length) stringValue] }];
    id<NSURLProtocolClient> client = self.client;
    [client URLProtocol:self didReceiveResponse:resp cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    if (data.length) [client URLProtocol:self didLoadData:data];
    [client URLProtocolDidFinishLoading:self];
}

- (void)startLoading {
    _clientThread = [NSThread currentThread];
    NSURL *url = self.request.URL;
    NSString *route = UGRouteName(url);
    NSDictionary *q = UGQuery(url);
    NSString *method = self.request.HTTPMethod ?: @"GET";

    // Transpose waits on this synchronously on the main thread and needs no
    // network: answer it on its own queue, never behind background fetches.
    if ([route isEqualToString:@"ajax.get_applicatures"]) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            @autoreleasepool {
                NSData *data = [UGRouteApplicatures(q) dataUsingEncoding:NSUTF8StringEncoding];
                [self performSelector:@selector(deliver:) onThread:self->_clientThread withObject:@[ @200, data ]
                        waitUntilDone:NO modes:@[ NSDefaultRunLoopMode, NSRunLoopCommonModes ]];
            }
        });
        return;
    }

    dispatch_async(UGFetchQueue(), ^{
        @autoreleasepool {
            // Stopped while queued (the app cancelled or moved on): skip the work.
            BOOL stopped;
            @synchronized (self) { stopped = self->_stopped; }
            if (stopped) return;
            NSDate *start = [NSDate date];
            NSInteger status = 503;
            NSString *xml = nil;
            NSData *data = nil;
            NSString *ctype = @"text/xml; charset=utf-8";
            @try {
                if ([url.path hasPrefix:@"/iphone/newsimg/"]) {
                    data = UGRouteNewsImage(url, &status);
                    ctype = @"image/jpeg";
                } else
                if ([route isEqualToString:@"search"])   xml = UGRouteSearch(q, &status);
                else if ([route isEqualToString:@"tab"]) xml = UGRouteTab(q, &status);
                else if ([route isEqualToString:@"top"]) xml = UGRouteTop(&status);
                else if ([route isEqualToString:@"packs"]) xml = UGRoutePacks(q, &status);
                else if ([route isEqualToString:@"app_rss"]) xml = UGRouteNews(&status);
                else if ([route isEqualToString:@"user"] || [route isEqualToString:@"app_register"])
                    xml = UGRouteUser(&status);
                else if ([route isEqualToString:@"favorites"]) xml = UGRouteFavorites(method, &status);
                else if ([route isEqualToString:@"vote"]) xml = UGRouteVote(q, &status);
                else if ([route isEqualToString:@"add_device_token"]) {
                    // COREPushNotificationProxy stores <result device_token> with no nil
                    // check: a reply without the attribute throws on launch. Echo it.
                    xml = [NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<result device_token=\"%@\"/>\n",
                           UGXMLAttr(q[@"device_token"])];
                    status = 200;
                }
                else if ([route isEqualToString:@"save_statistic"]) {
                    xml = @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<result/>\n";
                    status = 200;
                }
                else {
                    data = [NSData dataWithContentsOfFile:[kFixtureDir stringByAppendingPathComponent:
                                                           [route stringByAppendingPathExtension:@"xml"]]];
                    status = data ? 200 : 503;
                }
            } @catch (NSException *e) {
                UGLog(@{ @"kind": @"exception", @"route": route, @"name": e.name ?: @"", @"reason": e.reason ?: @"" });
                status = 503;
                xml = nil;
            }
            if (xml) data = [xml dataUsingEncoding:NSUTF8StringEncoding];
            if (!data) data = [NSData data];

            UGLog(@{ @"kind": @"serve", @"route": route, @"method": method, @"status": @(status),
                     @"bytes": @(data.length), @"ms": @((int)(-[start timeIntervalSinceNow] * 1000)),
                     @"url": url.absoluteString ?: @"" });
            [self performSelector:@selector(deliver:) onThread:self->_clientThread withObject:@[ @(status), data, ctype ]
                    waitUntilDone:NO modes:@[ NSDefaultRunLoopMode, NSRunLoopCommonModes ]];
        }
    });
}

- (void)stopLoading {
    @synchronized (self) { _stopped = YES; }
}

@end

// ------------------------------------------------------------------ app hooks

// Search suggestions went over a raw TCP socket to msuggest.ultimate-guitar.com:6666,
// which is gone. The socket is never opened; instead each keystroke fetches UG's
// static suggestion file and hands the app the same `["a","b"]` payload the
// socket used to deliver, through its own -onSocket:didReadData:withTag:.
//
// UG keys the files by the query lowercased, spaces as "_", at most 5 chars,
// under a directory named after the first char. Longer queries are filtered here.
static NSString *gLatestSuggestQuery;  // guarded by UGSuggestLock()
static NSObject *UGSuggestLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}
static BOOL UGIsLatestSuggest(NSString *q) {
    @synchronized (UGSuggestLock()) { return [gLatestSuggestQuery isEqualToString:q]; }
}

@interface CORESearchProxy : NSObject
- (void)onSocket:(id)sock didReadData:(NSData *)data withTag:(long)tag;
@end

static NSArray *UGFetchSuggestions(NSString *query) {
    NSString *key = [[query lowercaseString] stringByReplacingOccurrencesOfString:@" " withString:@"_"];
    if (key.length > 5) key = [key substringToIndex:5];
    NSString *url = [NSString stringWithFormat:@"https://www.ultimate-guitar.com/static/article/suggestions/%@/%@.js",
                     UGURLEncode([key substringToIndex:1]), UGURLEncode(key)];
    NSData *body = UGFetch(url, NULL);
    id json = body ? [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL] : nil;
    NSArray *all = [json isKindOfClass:[NSDictionary class]] ? json[@"suggestions"] : nil;
    if (![all isKindOfClass:[NSArray class]]) return @[];

    NSString *lower = [query lowercaseString];
    NSMutableArray *out = [NSMutableArray array];
    for (id s in all) {
        if (![s isKindOfClass:[NSString class]]) continue;
        if (query.length > 5 && ![[s lowercaseString] hasPrefix:lower]) continue;
        // The app splits its payload on [ ] , and " -- strip them from entries.
        NSString *clean = [[[[s stringByReplacingOccurrencesOfString:@"," withString:@" "]
            stringByReplacingOccurrencesOfString:@"\"" withString:@""]
            stringByReplacingOccurrencesOfString:@"[" withString:@""]
            stringByReplacingOccurrencesOfString:@"]" withString:@""];
        [out addObject:clean];
    }
    return out;
}

%hook CORESearchProxy
- (void)createSocket { }

- (void)sendSocketRequest:(id)text {
    NSString *query = [text isKindOfClass:[NSString class]]
        ? [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
    @synchronized (UGSuggestLock()) { gLatestSuggestQuery = query; }
    if (!query.length) return;

    __weak id proxy = self;
    dispatch_async(UGFetchQueue(), ^{
        @autoreleasepool {
            // Typing faster than the network: skip queries already superseded.
            // (No dispatch_sync to main here: the main thread can be blocked in a
            // synchronous tab request that waits on this same queue.)
            if (!UGIsLatestSuggest(query)) return;

            NSArray *items = UGFetchSuggestions(query);
            NSMutableString *payload = [NSMutableString stringWithString:@"["];
            [items enumerateObjectsUsingBlock:^(NSString *s, NSUInteger i, BOOL *stop) {
                [payload appendFormat:@"%@\"%@\"", i ? @"," : @"", s];
            }];
            [payload appendString:@"]"];
            NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];

            dispatch_async(dispatch_get_main_queue(), ^{
                id p = proxy;
                if (!p || !UGIsLatestSuggest(query)) return;
                [p onSocket:nil didReadData:data withTag:0];
            });
            UGLog(@{ @"kind": @"route", @"route": @"suggest", @"count": @(items.count) });
        }
    });
}
%end

// -[TabPacksList getTimeOut:] invalidates myTimer and then progressTimer through
// their ivars. Once a load completes, progressTimer has already been released,
// so the second message hits a freed object. Only the firing timer is
// invalidated here; the progress timer stops on its own.
%hook TabPacksList
- (void)getTimeOut:(NSTimer *)timer {
    id delegate = MSHookIvar<id>(self, "delegate");
    // getHasTabPacksResult returns BOOL: call it typed, not via performSelector:
    // (ARC would try to retain the BOOL as an object).
    SEL sel = @selector(getHasTabPacksResult);
    if ([delegate respondsToSelector:sel] && ((BOOL (*)(id, SEL))objc_msgSend)(delegate, sel))
        [timer invalidate];
}
%end

// Rating a tab no longer reaches anyone (UG's old vote API is gone), so the
// rating bar at the end of a tab is hidden (not removed, so the tab view's own
// layout code keeps working).

%hook RatingComponent
- (id)initWithFrame:(CGRect)frame {
    id me = %orig;
    ((UIView *)me).hidden = YES;
    return me;
}
- (void)didMoveToSuperview {
    %orig;
    ((UIView *)self).hidden = YES;
}
- (void)setFrame:(CGRect)frame {
    frame.size.height = 0;
    %orig(frame);
    ((UIView *)self).hidden = YES;
}
- (void)setHidden:(BOOL)hidden {
    %orig(YES);
}
%end

// iPad: the Tab Pro player (tabPlayer: stave, fretboard, timeline, control bar)
// is parked just off the right edge of a 320 pt iPhone screen and slid in on
// demand. On a 768/1024 pt iPad screen that "off-screen" spot is visible, so
// the player is hidden whenever it isn't showing.
// The status bar is shown (the app hid it at launch, once). The app's root
// view takes the screen minus the status bar, in window coordinates: the
// status bar's side moves with the orientation, applicationFrame follows it.
static CGRect UGAppFrame(UIView *root) {
    UIView *sup = root.superview;
    CGRect app = [UIScreen mainScreen].applicationFrame;
    return sup ? [sup convertRect:app fromView:nil] : app;
}

%hook UIApplication
- (void)setStatusBarHidden:(BOOL)hidden {
    %orig(NO);
}
- (void)setStatusBarHidden:(BOOL)hidden withAnimation:(UIStatusBarAnimation)animation {
    %orig(NO, animation);
}
%end

// UIKit places the tab bar controller's view below the status bar in window
// coordinates, but that view lives inside the app's root view, which is
// already below it: the offset doubled after a rotation and pushed the tab bar
// half off-screen. Inside the root view it always fills the root's bounds.
@interface UILayoutContainerView : UIView
@end

%hook UILayoutContainerView
- (void)setFrame:(CGRect)frame {
    UIView *sup = ((UIView *)self).superview;
    if ([sup isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) frame = sup.bounds;
    %orig(frame);
}
// During a rotation UIKit moves it with center + bounds instead of frame.
- (void)setCenter:(CGPoint)center {
    UIView *sup = ((UIView *)self).superview;
    if ([sup isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")])
        center = CGPointMake(CGRectGetMidX(sup.bounds), CGRectGetMidY(sup.bounds));
    %orig(center);
}
%end

static void UGFitRootToStatusBar(void) {
    for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews)
        if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) v.frame = UGAppFrame(v);
}

@interface UGTABSProApplicationView : UIView
@end

// Loading / processing popups are placed for a 320x480 screen. On iPad each
// one is found from its spinner: the largest ancestor still popup-sized
// (<= 500x500) is centered in its parent. Its own transform (landscape turn)
// is kept: center is independent of it.
static void UGCenterLoadingPopups(UIView *root) {
    if (!UGIsPad() || !root) return;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root], *spinners = [NSMutableArray array];
    while (queue.count) {
        UIView *v = queue[0];
        [queue removeObjectAtIndex:0];
        if ([v isKindOfClass:[UIActivityIndicatorView class]] && !v.hidden) [spinners addObject:v];
        else [queue addObjectsFromArray:v.subviews];
    }
    for (UIView *sp in spinners) {
        UIView *box = sp;
        while (box.superview && box.superview != root && box.superview.bounds.size.width <= 500 &&
               box.superview.bounds.size.height <= 500) box = box.superview;
        UIView *parent = box.superview;
        if (!parent || box == sp) continue;          // a bare spinner (e.g. in a cell): leave it
        if ([parent isKindOfClass:[UITableViewCell class]] || [parent isKindOfClass:[UIScrollView class]]) continue;
        box.center = CGPointMake(CGRectGetMidX(parent.bounds), CGRectGetMidY(parent.bounds));
    }
}

static void UGCenterLoadingSoon(UIView *root) {
    UGCenterLoadingPopups(root);
    __weak UIView *weakRoot = root;
    dispatch_async(dispatch_get_main_queue(), ^{ UGCenterLoadingPopups(weakRoot); });
}

// "One tool" screens (the metronome opened from a tab, ...) are iPhone-sized:
// a 320 pt nav bar and a 320x485 tool view that the app adds straight to its
// root view, in a 320x480 coordinate space, slides in, and turns with its own
// rotation transform in landscape. On iPad those two views are moved into a
// 320x480 container (the same coordinate space), which is scaled up and
// centered over a dark backdrop. The app's animations, transforms and
// -removeFromSuperview keep working inside it.
static const NSInteger kUGBackdropTag = 0x5547;   // 'UG'
static const NSInteger kUGToolBoxTag = 0x5549;

static UIView *UGToolBox(UIView *appView, BOOL create) {
    UIView *box = [appView viewWithTag:kUGToolBoxTag];
    if (box || !create) return box;
    UIView *backdrop = [[UIView alloc] initWithFrame:appView.bounds];
    backdrop.tag = kUGBackdropTag;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.hidden = YES;
    box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    box.tag = kUGToolBoxTag;
    box.clipsToBounds = NO;
    box.hidden = YES;
    [appView addSubview:backdrop];
    [appView addSubview:box];
    return box;
}

// The Tab Pro "How to use" screen (AboutBuyingTabPro) is added the same way.
static BOOL UGIsAboutTabPro(UIView *v) {
    return [v.nextResponder isKindOfClass:NSClassFromString(@"AboutBuyingTabPro")];
}

static void UGLayoutOneTool(UIView *appView) {
    UIView *box = UGToolBox(appView, NO);
    if (!box) return;
    UIView *backdrop = [appView viewWithTag:kUGBackdropTag];
    // Showing only while the tool view itself is in the box: the Tools tab
    // reuses the same controller and moves its view into its own screen.
    UIViewController *tool = MSHookIvar<UIViewController *>(appView, "oneToolController");
    BOOL showing = tool.isViewLoaded && tool.view.superview == box;
    // The app turns the Tab Pro screen itself only for iPhone orientations
    // and leaves it sideways on iPad. Keep it upright in the box and turn the
    // whole box to the status bar orientation instead.
    CGFloat angle = 0;
    for (UIView *v in box.subviews) {
        if (!UGIsAboutTabPro(v)) continue;
        showing = YES;
        v.transform = CGAffineTransformIdentity;
        v.frame = CGRectMake(0, 0, 320, 480);
        switch ([UIApplication sharedApplication].statusBarOrientation) {
            case UIInterfaceOrientationLandscapeLeft:  angle = -M_PI_2; break;
            case UIInterfaceOrientationLandscapeRight: angle = M_PI_2; break;
            case UIInterfaceOrientationPortraitUpsideDown: angle = M_PI; break;
            default: break;
        }
    }
    box.hidden = backdrop.hidden = !showing;
    if (!showing) return;
    CGSize W = appView.bounds.size;
    if (fabs(fabs(angle) - M_PI_2) < 0.01) W = CGSizeMake(W.height, W.width);
    CGFloat scale = MAX(1, MIN(1.6, 0.92 * MIN(W.width / 320, W.height / 480)));
    box.transform = CGAffineTransformRotate(CGAffineTransformMakeScale(scale, scale), angle);
    W = appView.bounds.size;
    box.center = CGPointMake(W.width / 2, W.height / 2);
    [appView bringSubviewToFront:backdrop];
    [appView bringSubviewToFront:box];
}

static UIView *UGTabPlayer(id appView) {
    return MSHookIvar<UIView *>(appView, "tabPlayer");
}

// Favorites lists scroll their search bar out of view, leaving only the
// section index's tiny magnifier to bring it back. Keep the full-size search
// bar visible instead, on both devices.
// The favorites search bar lays itself out for a 320 or 480 pt wide iPhone
// screen. On iPad, stretch that layout to the bar's real width: the
// background and text field grow, buttons right of the field move along.
%hook SizedUISearchBar
- (void)layoutSubviews {
    %orig;
    if (!UGIsPad()) return;
    UIView *me = (UIView *)self;
    CGFloat W = me.bounds.size.width, ref = 0;
    for (UIView *v in me.subviews) ref = MAX(ref, CGRectGetMaxX(v.frame));
    // The dimming view shown while typing sits in the table right under the
    // bar, also at iPhone size: cover the rest of the table.
    UIView *table = me.superview;
    if ([table isKindOfClass:[UITableView class]]) {
        CGFloat top = CGRectGetMaxY(me.frame);
        for (UIView *v in table.subviews)
            if ([v class] == [UIView class] && fabs(v.frame.origin.y - top) < 1)
                v.frame = CGRectMake(0, top, table.bounds.size.width, MAX(v.frame.size.height, table.bounds.size.height - top));
    }
    CGFloat delta = W - ref;
    if (ref <= 0 || delta < 1) return;
    for (UIView *v in me.subviews) {
        CGRect f = v.frame;
        if (f.origin.x <= 0.5 && f.size.width >= ref - 0.5) f.size.width = W;    // background
        else if ([v isKindOfClass:[UITextField class]]) f.size.width += delta;
        else f.origin.x += delta;                                               // cancel button
        v.frame = f;
    }
}
%end

static void UGRevealFavSearch(UITableViewController *list) {
    if (!list.isViewLoaded) return;
    UITableView *t = list.tableView;
    CGFloat h = t.tableHeaderView.bounds.size.height;
    if (t.isEditing || h <= 0) return;   // edit mode hides it on purpose
    if (t.contentOffset.y > 0 && t.contentOffset.y <= h + 0.5)
        t.contentOffset = CGPointMake(t.contentOffset.x, 0);
}

%hook COREFavoritesBands
- (void)hideSearchField {}
- (void)offsetTable {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)setSearchText:(id)text andScrollPos:(int)pos {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
%end

%hook COREFavoritesSongs
- (void)hideSearchField {}
- (void)offsetTable {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)setSearchText:(id)text andScrollPos:(int)pos {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
%end

%hook COREFavoritesPlayLists
- (void)hideSearchField {}
- (void)offsetTable {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)setSearchText:(id)text andScrollPos:(int)pos {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
%end

// On iPad every screen turns. The tool screens (metronome, tuners, chords
// library) inherit UIKit's portrait-only default, and Tools and Extras allow
// only portrait themselves, so once turned to portrait they could not turn
// back to landscape.
%hook UIViewController
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {
    if (UGIsPad()) return YES;
    return %orig;
}
%end

// The first-launch tour (TabsAppTour) is laid out for a 480 pt tall view, but
// its view is 460 pt (under the status bar): its bottom bar with Skip, the
// page dots and Next is cut off by 20 pt on iPhone. Pin that bar to the real
// bottom and move the pages up with it (their text runs to the bottom edge,
// the title has room above). On iPad the tour sits in the scaled
// 320x480 container (UGScaleSmallScreen) and only needs to rotate.
static void UGFitTour(UIViewController *tour) {
    if (UGIsPad() || !tour.isViewLoaded) return;
    UIView *root = tour.view;
    UIScrollView *pages = MSHookIvar<UIScrollView *>(tour, "scrollView");
    UIView *bar = MSHookIvar<UIButton *>(tour, "leftButton").superview;
    if (!pages || !bar || bar == root || bar.superview != root) return;
    CGFloat H = root.bounds.size.height;
    CGRect b = bar.frame;
    if (CGRectGetMaxY(b) <= H) return;
    b.origin.y = H - b.size.height;
    bar.frame = b;
    CGRect p = pages.frame;
    p.origin.y = b.origin.y - p.size.height;
    pages.frame = p;
}

%hook TabsAppTour
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UGFitTour((UIViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGFitTour((UIViewController *)self);
}
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {
    if (UGIsPad()) return YES;
    return %orig;
}
%end

%hook ExtrasView
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {
    if (UGIsPad()) return YES;
    return %orig;
}
%end

// The Tools screen's background is an iPhone-sized
// pattern image (bg_new / bg_new_90) that tiles with a visible seam on the
// bigger screen: stretch the matching image to the view instead.
@interface Tools : UIViewController
- (void)fixBgOrientation;
@end

%hook Tools
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {
    if (UGIsPad()) return YES;
    return %orig;
}
- (void)fixBgOrientation {
    UIViewController *me = (UIViewController *)self;
    CGSize size = me.isViewLoaded ? me.view.bounds.size : CGSizeZero;
    UIImage *img = [UIImage imageNamed:size.width > size.height ? @"bg_new_90.png" : @"bg_new.png"];
    if (!UGIsPad() || !img || size.width < 1 || size.height < 1) {
        %orig;
        return;
    }
    UIGraphicsBeginImageContextWithOptions(size, YES, 0);
    [img drawInRect:CGRectMake(0, 0, size.width, size.height)];
    UIImage *bg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    me.view.backgroundColor = [UIColor colorWithPatternImage:bg];
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [self fixBgOrientation];
}
%end

// Closing the screen removes its view from the box: hide the box again.
%hook AboutBuyingTabPro
- (void)transformFrame:(int)orientation {
    UIViewController *me = (UIViewController *)self;
    UIView *appView = me.isViewLoaded ? me.view.superview.superview : nil;
    if (UGIsPad() && appView) UGLayoutOneTool(appView);
    else %orig;
}
- (void)finishAnimation {
    UIViewController *me = (UIViewController *)self;
    UIView *appView = me.isViewLoaded ? me.view.superview.superview : nil;
    %orig;
    if (UGIsPad() && appView) UGLayoutOneTool(appView);
}
%end

%hook UGTABSProApplicationView
// Tools reach the screen by several paths (Tools tab, a tab's metronome
// button...); all of them add the tool's views here, so lay out after that,
// once the slide-in has finished.
- (void)didAddSubview:(UIView *)subview {
    %orig;
    if (!UGIsPad()) return;
    UIViewController *tool = MSHookIvar<UIViewController *>(self, "oneToolController");
    UIView *bar = MSHookIvar<UIView *>(self, "navBar");
    BOOL isTool = (tool.isViewLoaded && subview == tool.view) || UGIsAboutTabPro(subview);
    if (!isTool && subview != bar) return;
    UIView *box = UGToolBox((UIView *)self, YES);
    [box addSubview:subview];   // same 320x480 coordinates inside the box
    UGLayoutOneTool((UIView *)self);
}
- (void)displayAlertAboutBuingTabPro {
    %orig;
    UGLayoutOneTool((UIView *)self);
}
// Switching between Songs, Bands and Lists restores a saved scroll position
// that hides the search bar.
- (void)addTabTableInFavorites:(int)mode {
    %orig;
    for (NSString *name in @[ @"favoritesBands", @"favoritesSongs", @"favoritesPlayLists" ]) {
        SEL sel = NSSelectorFromString(name);
        id list = [self respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(self, sel) : nil;
        if ([list isKindOfClass:[UITableViewController class]]) UGRevealFavSearch(list);
    }
}
- (void)removeOneTool {
    %orig;
    UGLayoutOneTool((UIView *)self);
}
- (void)showLoadingIndicator:(id)text {
    %orig;
    UGCenterLoadingSoon((UIView *)self);
}
- (void)showLoadingIndicator:(id)text WithSecondString:(id)second {
    %orig;
    UGCenterLoadingSoon((UIView *)self);
}
- (void)showBlackLoadingIndicator:(id)text {
    %orig;
    UGCenterLoadingSoon((UIView *)self);
}
- (void)showProcessingView:(id)text {
    %orig;
    UGCenterLoadingSoon((UIView *)self);
}
- (void)rotationLoadingView {
    %orig;
    UGCenterLoadingSoon((UIView *)self);
}
- (void)rotationIndicator {
    %orig;
    UGCenterLoadingSoon((UIView *)self);
}
// The app's root view is created at 320x480 (iPhone) with no autoresizing.
// Its children already fill the iPad screen, but touches outside a parent's
// bounds are never delivered -- the tab bar and anything right of x=320 or
// below y=480 ignored taps, and landscape was unusable. Keep it at the size of
// its window. The app also resets its bounds to 320x480 when it shows a tool.
- (void)didMoveToSuperview {
    %orig;
    UIView *me = (UIView *)self;
    if (!me.superview) return;
    me.frame = UGAppFrame(me);   // goes through the setFrame: hook below
    me.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
}
- (void)setFrame:(CGRect)frame {
    UIView *me = (UIView *)self;
    CGRect target = me.superview ? UGAppFrame(me) : frame;
    // The tab bar controller's view inside is already full-screen while this
    // view is still 320x480; letting it autoresize would grow it by the same
    // delta (to 1216x1568 in portrait) and push the tab bar off-screen at
    // launch. Resize without autoresizing, then set full-size children directly.
    BOOL autoresize = me.autoresizesSubviews;
    me.autoresizesSubviews = NO;
    %orig(target);
    me.autoresizesSubviews = autoresize;
    UIViewAutoresizing fill = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    for (UIView *sub in me.subviews)
        if ((sub.autoresizingMask & fill) == fill) sub.frame = me.bounds;
}
- (void)setBounds:(CGRect)bounds {
    UIView *sup = ((UIView *)self).superview;
    if (sup) bounds.size = UGAppFrame((UIView *)self).size;
    %orig(bounds);
}
- (id)init {
    id me = %orig;
    if (me && !MSHookIvar<BOOL>(me, "isPlayerShowing")) UGTabPlayer(me).hidden = YES;
    return me;
}
- (void)showTabPlayer {
    UGTabPlayer(self).hidden = NO;
    %orig;
}
- (void)hideTabPlayer {
    %orig;
    // Hide after the slide-out animation finishes, unless it was reopened.
    __weak UIView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *me = weakSelf;
        if (me && !MSHookIvar<BOOL>(me, "isPlayerShowing")) UGTabPlayer(me).hidden = YES;
    });
}
%end

// iPad layout diagnostics: the view tree's structure (classes, frames,
// autoresizing, touch flags) -- never any text. Logged after launch, after each
// rotation, and when a tab view appears.
static void UGDumpView(UIView *v, NSUInteger depth, NSUInteger maxDepth, NSMutableArray *out) {
    if (out.count > 400) return;
    CGRect f = v.frame;
    [out addObject:[NSString stringWithFormat:@"%@%@ (%.0f,%.0f %.0fx%.0f) ar=%lu %@%@%@",
        [@"" stringByPaddingToLength:depth * 2 withString:@" " startingAtIndex:0], NSStringFromClass([v class]),
        f.origin.x, f.origin.y, f.size.width, f.size.height, (unsigned long)v.autoresizingMask,
        v.hidden ? @"H" : @"", v.userInteractionEnabled ? @"" : @"noUI",
        CGAffineTransformIsIdentity(v.transform) ? @"" : @" T"]];
    if (depth >= maxDepth) return;
    for (UIView *sub in v.subviews) UGDumpView(sub, depth + 1, maxDepth, out);
}

__attribute__((unused)) static void UGDumpWindow(NSString *why) {
    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    if (!w) return;
    NSMutableArray *lines = [NSMutableArray array];
    UGDumpView(w, 0, 4, lines);
    UGLog(@{ @"kind": @"diag", @"what": @"views", @"why": why,
             @"orientation": @([UIApplication sharedApplication].statusBarOrientation), @"tree": lines });
}

// iPad: fit each app screen to its container.
//
// The app lays its screens out for 320x480 / 480x320 and its own rotation code
// leaves the root views oversized in portrait (e.g. 1216x1519). Here, after a
// screen appears and after each rotation:
//   - the root view is set to its container's bounds, with child autoresizing
//     off for that step (the children's masks were set against the wrong base),
//   - tables are stretched to the full width and remaining height.
// The tab screen gets two more fixes, below.
static BOOL UGIsAppController(UIViewController *vc) {
    NSString *cls = NSStringFromClass([vc class]);
    return !([cls hasPrefix:@"UI"] || [cls hasPrefix:@"_"]);
}

static void UGFitScreen(UIViewController *vc) {
    if (!vc.isViewLoaded || !UGIsAppController(vc)) return;
    UIView *root = vc.view, *container = root.superview;
    if (!container) return;
    CGRect b = container.bounds;
    if (!CGRectEqualToRect(root.frame, b)) {
        BOOL autoresize = root.autoresizesSubviews;
        root.autoresizesSubviews = NO;
        root.frame = b;
        root.autoresizesSubviews = autoresize;
    }
    for (UIView *v in root.subviews) {
        if (![v isKindOfClass:[UITableView class]]) continue;
        CGRect f = v.frame;
        f.size.width = b.size.width - f.origin.x;
        f.size.height = b.size.height - f.origin.y;
        v.frame = f;
        // The table keeps the app's own autoresizing mask: a flexible one made
        // it shrink (to 736x0) when the app resized the screen with its iPhone
        // frames during rotation.
    }
}

// List rows laid out for a 320 pt row (e.g. What's new): on a wide row, the
// chevron moves to the right edge and the text labels that end near it grow by
// the same amount. Rows that already use the full width are left alone.
@interface CustomTableCell : UITableViewCell
@end

%hook CustomTableCell
- (void)layoutSubviews {
    %orig;
    UIView *cell = (UIView *)self;
    CGFloat W = cell.bounds.size.width;
    if (W < 400) return;
    UIView *chevron = nil;
    for (UIView *v in cell.subviews)
        if ([v isKindOfClass:[UIImageView class]] && v.frame.size.width == 9 && v.frame.size.height == 13 &&
            v.frame.origin.x > 280 && v.frame.origin.x < 320) chevron = v;
    if (!chevron) return;
    CGFloat delta = W - 320;
    CGRect cf = chevron.frame; cf.origin.x += delta; chevron.frame = cf;
    for (UIView *v in cell.subviews) {
        if (![v isKindOfClass:[UILabel class]]) continue;
        CGRect f = v.frame;
        if (CGRectGetMaxX(f) > 200 && CGRectGetMaxX(f) <= 300 && f.origin.x < 200) { f.size.width += delta; v.frame = f; }
    }
}
%end

// The search suggestions dropdown (Hints) is placed by the app for a 320/480
// pt search box. Align it with the visible search text field instead.
static UITextField *UGFirstTextField(UIView *v) {
    if ([v isKindOfClass:[UITextField class]] && !v.hidden) return (UITextField *)v;
    for (UIView *sub in v.subviews) {
        UITextField *tf = UGFirstTextField(sub);
        if (tf) return tf;
    }
    return nil;
}

@interface Hints : UITableView
@end

%hook Hints
- (void)setFrame:(CGRect)frame {
    UIView *root = ((UIView *)self).superview;
    UITextField *tf = (UGIsPad() && root) ? UGFirstTextField(root) : nil;
    if (tf) {
        CGRect r = [tf convertRect:tf.bounds toView:root];
        frame.origin.x = r.origin.x;
        frame.size.width = r.size.width;
    }
    %orig(frame);
}
%end

// iPad search: suggestions go directly under the text field, over the big
// SEARCH button (hidden while typing), never above it; the scroll arrows and
// shadow strip follow. The height stops at the keyboard (iPad keyboards are
// 264 pt tall in portrait, 352 in landscape; the 49 pt tab bar under the
// screen is covered by it too).
static UIViewController *UGVisibleScreen(void);

static void UGPlaceHints(UIViewController *vc) {
    if (!UGIsPad() || !vc.isViewLoaded) return;
    UIView *root = vc.view;
    UIView *hints = MSHookIvar<UIView *>(vc, "hintsTable");
    UIView *form = MSHookIvar<UIView *>(vc, "search");
    UITextField *tf = form ? MSHookIvar<UITextField *>(form, "searchTextField") : nil;
    if (!hints || !tf || hints.superview != root) return;

    CGRect tfr = [tf convertRect:tf.bounds toView:root];
    BOOL portrait = UIInterfaceOrientationIsPortrait([UIApplication sharedApplication].statusBarOrientation);
    CGFloat keyboard = portrait ? 264 : 352;
    CGFloat y = CGRectGetMaxY(tfr) + 4;
    CGFloat limit = root.bounds.size.height + 49 - keyboard - 4;
    // As many suggestions as fit above the keyboard (the app sized the list for
    // the little room above the field in landscape), starting from the first.
    UITableView *list = [hints isKindOfClass:[UITableView class]] ? (UITableView *)hints : nil;
    CGFloat wanted = hints.frame.size.height > 0 ? MAX(hints.frame.size.height, list.contentSize.height) : 0;
    CGFloat h = MAX(0, MIN(wanted, limit - y));
    hints.frame = CGRectMake(tfr.origin.x, y, tfr.size.width, h);
    list.contentOffset = CGPointZero;
    // The app scrolls the list to its end after a rotation, after this runs.
    __weak UITableView *weakList = list;
    dispatch_async(dispatch_get_main_queue(), ^{ weakList.contentOffset = CGPointZero; });

    NSMutableArray *arrows = [NSMutableArray array];
    for (UIView *v in root.subviews) {
        if (![v isKindOfClass:[UIImageView class]]) continue;
        CGSize sz = v.frame.size;
        if (sz.width == 12 && sz.height == 8) { [arrows addObject:v]; continue; }
        if ((sz.width == 320 || sz.width == 480) || (v.frame.origin.x == tfr.origin.x && sz.width == tfr.size.width))
            v.frame = CGRectMake(tfr.origin.x, y + h, tfr.size.width, sz.height);   // shadow strip
    }
    [arrows sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return a.frame.origin.y <= b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
    }];
    CGFloat ax = floor(CGRectGetMidX(tfr) - 6);
    if (arrows.count > 0) [arrows[0] setFrame:CGRectMake(ax, y + 2, 12, 8)];
    if (arrows.count > 1) [arrows[1] setFrame:CGRectMake(ax, y + h - 10, 12, 8)];
}

@interface COREAdvancedView : UIViewController
@end

%hook COREAdvancedView
// The search box sits in the list's first row, sized for the big SEARCH button.
- (CGFloat)tableView:(UITableView *)table heightForRowAtIndexPath:(NSIndexPath *)ip {
    CGFloat h = %orig;
    if (ip.section == 0 && ip.row == 0 && h >= 80) h -= 39;   // 91 pt box -> 52 pt
    return h;
}
- (void)setAutocorrectFrame {
    %orig;
    UGPlaceHints(self);
}
- (void)animateAutoCorrect:(BOOL)show {   // v12@0:4c8
    %orig;
    UGPlaceHints(self);
}
%end

// The big SEARCH button is gone for good (the small button next to the text
// field searches), and the search box shrinks to just the text field. On
// iPhone too: the removals are the same on both.
static const CGFloat kUGTrimmedSearchHeight = 52;

static void UGTrimSearchForm(UIView *form) {
    if (!form) return;
    UIView *small = MSHookIvar<UIView *>(form, "cancelButton");
    UIView *bg = MSHookIvar<UIView *>(form, "imgSearchBGView");
    for (UIView *v in bg.subviews)
        if ([v isKindOfClass:[UIButton class]] && v != small) v.hidden = YES;
    if (bg && bg.frame.size.height > kUGTrimmedSearchHeight) {
        CGRect f = bg.frame; f.size.height = kUGTrimmedSearchHeight; bg.frame = f;
    }
    if (form.frame.size.height > kUGTrimmedSearchHeight) {
        CGRect f = form.frame; f.size.height = kUGTrimmedSearchHeight; form.frame = f;
        // As a list's header, the list only notices a new height on re-assignment.
        UITableView *table = [form.superview isKindOfClass:[UITableView class]] ? (UITableView *)form.superview : nil;
        if (table.tableHeaderView == form) table.tableHeaderView = form;
    }
}

// While typing, the search form's small "Cancel" (next to the text field's own
// clear button) becomes "Search", and the big SEARCH button below hides so the
// suggestions can use its place.
@interface CORESearchForm : UIView
- (void)searchButtonClick:(id)sender;
@end

%hook CORESearchForm
- (void)animateCancelButtonWithHide:(BOOL)hide {   // v12@0:4c8
    %orig;
    UIButton *small = MSHookIvar<UIButton *>(self, "cancelButton");
    if (small && ![[small titleForState:UIControlStateNormal] isEqualToString:@"Search"]) {
        for (NSNumber *st in @[ @(UIControlStateNormal), @(UIControlStateHighlighted), @(UIControlStateSelected) ])
            [small setTitle:@"Search" forState:(UIControlState)st.unsignedIntegerValue];
        // The original artwork has the word "Cancel" drawn into it: replace it
        // with a plain dark rounded button.
        for (NSNumber *st in @[ @(UIControlStateNormal), @(UIControlStateHighlighted), @(UIControlStateSelected) ]) {
            [small setBackgroundImage:nil forState:(UIControlState)st.unsignedIntegerValue];
            [small setImage:nil forState:(UIControlState)st.unsignedIntegerValue];
        }
        small.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
        small.layer.cornerRadius = 5;
        small.layer.borderWidth = 1;
        small.layer.borderColor = [UIColor colorWithWhite:0.05 alpha:1].CGColor;
        small.titleLabel.font = [UIFont boldSystemFontOfSize:12];
        [small setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [small setTitleColor:[UIColor colorWithWhite:0.7 alpha:1] forState:UIControlStateHighlighted];
        [small removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
        [small addTarget:self action:@selector(searchButtonClick:) forControlEvents:UIControlEventTouchUpInside];
    }
    UGTrimSearchForm((UIView *)self);
}
- (void)layoutSubviews {
    %orig;
    UGTrimSearchForm((UIView *)self);
}
// New suggestions: the app resizes and scrolls the list again; re-place it.
- (void)setAllTipsArray:(id)tips {
    %orig;
    UIViewController *vc = UGVisibleScreen();
    if (vc && class_getInstanceVariable([vc class], "hintsTable")) UGPlaceHints(vc);
}
%end

// A screen's main list: whenever the app sets its frame (it does so with
// iPhone sizes at odd times around rotation), stretch it to the root view of
// the screen that owns it.
%hook UITableView
- (void)setFrame:(CGRect)frame {
    UIView *root = ((UIView *)self).superview;
    id owner = root.nextResponder;
    if (root && [owner isKindOfClass:[UIViewController class]] && UGIsAppController(owner) &&
        ![owner isKindOfClass:NSClassFromString(@"Tab")] &&
        ![self isKindOfClass:NSClassFromString(@"Hints")]) {   // the suggestions dropdown: see below
        // The screen's container is the real visible area; the root view itself
        // may still have its pre-rotation size at this point.
        CGSize b = (root.superview ?: root).bounds.size;
        if (b.width > 0 && b.height > frame.origin.y) {
            frame.size.width = b.width - frame.origin.x;
            frame.size.height = b.height - frame.origin.y;
        }
    }
    %orig(frame);
}
%end

// Menu buttons (Tools, Account, Extras...): 40 pt rounded buttons whose
// background image is the button's own size (artwork drawn per width, so they
// are never stretched). On iPad each column of them is centered.
static BOOL UGIsMenuButton(UIView *v) {
    if (![v isKindOfClass:[UIButton class]] || v.hidden || v.frame.size.height != 40) return NO;
    for (UIView *sub in v.subviews)
        if ([sub isKindOfClass:[UIImageView class]] && CGPointEqualToPoint(sub.frame.origin, CGPointZero) &&
            CGSizeEqualToSize(sub.frame.size, v.frame.size)) return YES;
    return NO;
}

static void UGCenterMenuButtons(UIView *root) {
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *v = queue[0];
        [queue removeObjectAtIndex:0];
        if (UGIsMenuButton(v)) {
            NSValue *key = [NSValue valueWithNonretainedObject:v.superview];
            NSMutableArray *g = groups[key] ?: [NSMutableArray array];
            [g addObject:v];
            groups[key] = g;
            continue;
        }
        [queue addObjectsFromArray:v.subviews];
    }
    for (NSValue *key in groups) {
        NSArray *g = groups[key];
        CGFloat minX = CGFLOAT_MAX, maxX = 0;
        for (UIView *b in g) { minX = MIN(minX, CGRectGetMinX(b.frame)); maxX = MAX(maxX, CGRectGetMaxX(b.frame)); }
        CGFloat shift = floor(([[g[0] superview] bounds].size.width - (maxX - minX)) / 2) - minX;
        if (fabs(shift) < 1) continue;
        for (UIView *b in g) { CGRect f = b.frame; f.origin.x += shift; b.frame = f; }
    }
}

// Home. The app's landscape home design (logo, 576 pt search box, a 2-column
// grid of 225 pt buttons) suits the iPad in both orientations, so the app is
// always asked for it; the hidden "Now playing" button's slot moves to the end
// so the grid has no hole; the whole block is centered.
@interface COREHomeView : UIViewController
- (void)fixUIAfrerRotation:(int)orientation;
@end

static void UGArrangeHome(UIViewController *home) {
    if (!home.isViewLoaded) return;
    UIScrollView *scroll = MSHookIvar<UIScrollView *>(home, "scrollView");
    UIView *search = MSHookIvar<UIView *>(home, "search");
    UIView *logo = MSHookIvar<UIView *>(home, "logoImage");
    if (!scroll || !search) return;
    scroll.frame = home.view.bounds;
    CGFloat W = scroll.bounds.size.width;

    // Placed from scratch every time (the app's own passes move some views and
    // not others): logo and search box centered, then a centered 2-column grid.
    if (logo) { CGRect f = logo.frame; f.origin.x = floor((W - f.size.width) / 2); logo.frame = f; }
    UGTrimSearchForm(search);
    CGRect sf = search.frame; sf.origin.x = floor((W - sf.size.width) / 2); search.frame = sf;

    NSMutableArray *grid = [NSMutableArray array];
    for (NSString *n in @[ @"top100Button", @"randomButton", @"accountButton", @"newsButton", @"extrasButton" ]) {
        UIView *b = MSHookIvar<UIView *>(home, n.UTF8String);
        if (b && !b.hidden) [grid addObject:b];
    }
    if (!grid.count) return;
    CGFloat bw = [grid[0] frame].size.width, gap = 10, rowH = 46;
    CGFloat gx = floor((W - (2 * bw + gap)) / 2), gy = CGRectGetMaxY(sf) + 8;
    [grid enumerateObjectsUsingBlock:^(UIView *b, NSUInteger i, BOOL *stop) {
        CGRect f = b.frame;
        f.origin = CGPointMake(gx + (i % 2) * (bw + gap), gy + (i / 2) * rowH);
        b.frame = f;
    }];
}

// iPhone-only screens (metronome, tuner, chords library, their settings...):
// when all of a screen's content sits inside a 320 pt wide area on a much
// wider screen, the content is moved into one container view, which is scaled
// up and centered on a dark background. Scaling the container (rather than
// each view) keeps working for views the app animates through their own
// transform, like the tuner's needle. The app holds its subviews in ivars, so
// giving them a new parent doesn't affect it.
static const NSInteger kUGScaleContainerTag = 0x5548;

static void UGScaleSmallScreen(UIViewController *vc) {
    if (!vc.isViewLoaded) return;
    UIView *root = vc.view;
    // The content's host: the root view, or the single scroll view filling it
    // (Extras), in which case the content is top-aligned and scrolls.
    UIView *host = root;
    UIScrollView *scroll = nil;
    if (root.subviews.count == 1 && [root.subviews[0] isKindOfClass:[UIScrollView class]] &&
        ![root.subviews[0] isKindOfClass:[UITableView class]]) {
        scroll = root.subviews[0];
        host = scroll;
    }
    CGSize W = host.bounds.size;
    if (W.width < 700) return;

    UIView *box = [host viewWithTag:kUGScaleContainerTag];
    if (!box) {
        CGRect content = CGRectNull;
        NSMutableArray *moving = [NSMutableArray array];
        for (UIView *v in host.subviews) {
            if (scroll && [v isKindOfClass:[UIImageView class]] && (v.frame.size.width <= 10 || v.frame.size.height <= 10))
                continue;   // scroll indicators stay with the scroll view
            if ([v isKindOfClass:[UITableView class]] || [v isKindOfClass:[UIWebView class]] ||
                ([v isKindOfClass:[UIScrollView class]] && v.frame.size.width > 330)) return;
            [moving addObject:v];
            if (!v.hidden) content = CGRectUnion(content, v.frame);
        }
        if (CGRectIsNull(content) || CGRectGetMaxX(content) > 330 || CGRectGetMinX(content) < -40 ||
            content.size.height < 100) return;
        // The chords library parks its chord picker below a 387 pt iPhone
        // screen and slides it up on demand: clip there so it stays hidden.
        BOOL clipToDesign = [vc isKindOfClass:NSClassFromString(@"ChordsLibrary")];
        box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, clipToDesign ? 387 : CGRectGetMaxY(content))];
        box.tag = kUGScaleContainerTag;
        box.clipsToBounds = clipToDesign;
        for (UIView *v in moving) [box addSubview:v];   // same frames: box sits at the origin
        [host addSubview:box];
        root.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1];
        if (scroll) scroll.backgroundColor = root.backgroundColor;
    }
    CGSize native = box.bounds.size;
    CGFloat scale = scroll ? MIN(1.8, 0.95 * W.width / native.width)
                           : MIN(1.8, 0.95 * MIN(W.width / native.width, W.height / native.height));
    scale = MAX(scale, 1);
    box.transform = CGAffineTransformMakeScale(scale, scale);
    if (scroll) {
        box.center = CGPointMake(W.width / 2, native.height * scale / 2);
        scroll.contentSize = CGSizeMake(W.width, native.height * scale);
    } else {
        box.center = CGPointMake(W.width / 2, W.height / 2);
    }
}

// Chords library on iPhone: laid out for a 387 pt screen (480 minus nav and
// tab bars). With the status bar shown it is 367 pt, so its bottom strip
// (chord name), down arrow and chord picker sat under the tab bar. They move
// up by the difference; the mini-chords column shortens by it.
@interface ChordsLibrary : UIViewController
@end

static CGFloat UGChordsLibraryDelta(UIView *root) {
    CGFloat h = root.bounds.size.height;
    return (h > 0 && h < 387) ? h - 387 : 0;
}

static const void *kUGChordsShiftedKey = &kUGChordsShiftedKey;

%hook ChordsLibrary
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UIView *root = ((UIViewController *)self).view;
    CGFloat delta = UGChordsLibraryDelta(root);
    NSNumber *done = objc_getAssociatedObject(self, kUGChordsShiftedKey);
    CGFloat change = delta - done.floatValue;
    if (change == 0) return;
    objc_setAssociatedObject(self, kUGChordsShiftedKey, @(delta), OBJC_ASSOCIATION_RETAIN);
    for (NSString *n in @[ @"chordView", @"arrowDownView" ]) {
        UIView *v = MSHookIvar<UIView *>(self, n.UTF8String);
        CGRect f = v.frame; f.origin.y += change; v.frame = f;
    }
    UIView *mini = MSHookIvar<UIView *>(self, "scrollViewMiniChords");
    CGRect f = mini.frame; f.size.height += change; mini.frame = f;
    for (NSString *n in @[ @"chordsPickerView", @"pickerForChords" ]) {
        UIView *pk = MSHookIvar<UIView *>(self, n.UTF8String);
        if (pk) pk.frame = pk.frame;   // re-applies the offset through the picker hook
    }
}
%end

// The picker's show/hide positions are constants for 387 pt: offset them.
%hook UIPickerView
- (void)setFrame:(CGRect)frame {
    UIView *sup = ((UIView *)self).superview;
    if (sup && [sup.nextResponder isKindOfClass:NSClassFromString(@"ChordsLibrary")] && frame.size.height == 216) {
        CGFloat delta = UGChordsLibraryDelta(sup);
        // App positions are 171 (shown) or >= 387 (hidden); only those move.
        if (delta != 0 && (frame.origin.y == 171 || frame.origin.y >= 387)) frame.origin.y += delta;
    }
    %orig(frame);
}
%end

// "Now playing" (searching tabs for the song in the Music app) is hidden, and
// the home screen always uses the app's landscape design (see UGArrangeHome).
// Home extras on both devices: the "What's new" count badge is hidden (the
// app icon badge is kept at 0, below), and a small credit link sits under the
// buttons.
static const NSInteger kUGCreditTag = 0x554B;

// The credit opens the author's GitHub profile in Safari.
@interface UGCreditLink : NSObject
+ (void)open;
@end
@implementation UGCreditLink
+ (void)open {
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"https://github.com/kerthmfy"]];
}
@end

static void UGHomeExtras(UIViewController *home) {
    for (NSString *n in @[ @"badgeNumberLabel", @"bageBG" ])
        MSHookIvar<UIView *>(home, n.UTF8String).hidden = YES;

    UIScrollView *scroll = MSHookIvar<UIScrollView *>(home, "scrollView");
    if (!scroll) return;
    CGFloat bottom = 0;
    for (NSString *n in @[ @"top100Button", @"randomButton", @"accountButton", @"newsButton", @"extrasButton" ]) {
        UIView *b = MSHookIvar<UIView *>(home, n.UTF8String);
        if (b && !b.hidden) bottom = MAX(bottom, CGRectGetMaxY(b.frame));
    }
    UIButton *credit = (UIButton *)[scroll viewWithTag:kUGCreditTag];
    if (!credit) {
        credit = [UIButton buttonWithType:UIButtonTypeCustom];
        credit.tag = kUGCreditTag;
        credit.titleLabel.font = [UIFont systemFontOfSize:12];
        [credit setTitle:@"revived with \u2665 by kerthmfy" forState:UIControlStateNormal];
        [credit setTitleColor:[UIColor colorWithWhite:1 alpha:0.45] forState:UIControlStateNormal];
        [credit setTitleColor:[UIColor colorWithWhite:1 alpha:0.8] forState:UIControlStateHighlighted];
        [credit addTarget:[UGCreditLink class] action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
        [scroll addSubview:credit];
    }
    // Only as wide as its text, so taps beside it don't open the link.
    CGSize sz = [[credit titleForState:UIControlStateNormal] sizeWithFont:credit.titleLabel.font];
    credit.frame = CGRectMake(floor((scroll.bounds.size.width - sz.width - 20) / 2), bottom + 8, sz.width + 20, 28);
    CGFloat need = CGRectGetMaxY(credit.frame) + 12;
    if (scroll.contentSize.height < need) scroll.contentSize = CGSizeMake(scroll.bounds.size.width, need);
}

%hook UIApplication
- (void)setApplicationIconBadgeNumber:(NSInteger)n {
    %orig(0);
}
%end

static BOOL gArrangingHome;


// iPhone home keeps the app's layout, minus the big SEARCH button: the
// buttons move up to sit 8 pt under the trimmed search box (idempotent).
static void UGTightenPhoneHome(UIViewController *home) {
    UIView *search = MSHookIvar<UIView *>(home, "search");
    if (!search) return;
    UGTrimSearchForm(search);
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSString *n in @[ @"top100Button", @"randomButton", @"nowPlayingButton", @"accountButton", @"newsButton", @"extrasButton" ]) {
        UIView *b = MSHookIvar<UIView *>(home, n.UTF8String);
        if (b) [buttons addObject:b];
    }
    CGFloat top = CGFLOAT_MAX;
    for (UIView *b in buttons) if (!b.hidden) top = MIN(top, b.frame.origin.y);
    if (top == CGFLOAT_MAX) return;

    // Fixed row order, packed under the search box with 5 pt between rows.
    // The app moves single buttons on its own later (a news badge update puts
    // "What's new" in another slot), so rows aren't derived from positions.
    NSArray *rows = @[ @[ @"top100Button", @"randomButton" ], @[ @"accountButton" ], @[ @"newsButton" ], @[ @"extrasButton" ] ];
    CGFloat y = CGRectGetMaxY(search.frame) + 8;
    for (NSArray *row in rows) {
        CGFloat rowH = 0;
        for (NSString *n in row) {
            UIView *b = MSHookIvar<UIView *>(home, n.UTF8String);
            if (!b || b.hidden) continue;
            CGRect f = b.frame; f.origin.y = y; b.frame = f;
            rowH = MAX(rowH, f.size.height);
        }
        if (rowH > 0) y += rowH + 5;
    }
}

%hook COREHomeView
- (void)fixUIAfrerRotation:(int)orientation {   // v12@0:4i8 -- an int
    if (!UGIsPad()) {
        %orig;
        MSHookIvar<UIView *>(self, "nowPlayingButton").hidden = YES;
        UGTightenPhoneHome(self);
        UGHomeExtras(self);
        return;
    }
    if (gArrangingHome) {
        %orig(UIInterfaceOrientationLandscapeLeft);
        return;
    }
    gArrangingHome = YES;
    %orig(UIInterfaceOrientationLandscapeLeft);
    MSHookIvar<UIView *>(self, "nowPlayingButton").hidden = YES;
    UGArrangeHome(self);
    UGHomeExtras(self);
    UGPlaceHints(self);
    gArrangingHome = NO;
}
- (void)setAutocorrectFrame {
    %orig;
    UGPlaceHints(self);
}
- (void)animateAutoCorrect:(BOOL)show {   // v12@0:4c8
    %orig;
    UGPlaceHints(self);
}
// The badge update re-places "What's new" with the current orientation's
// artwork and slot, after the rotation pass: lay home out again after it.
- (void)updateNewsButton {
    %orig;
    if (UGIsPad() && !gArrangingHome) [self fixUIAfrerRotation:UIInterfaceOrientationLandscapeLeft];
    else if (!UGIsPad()) { UGTightenPhoneHome(self); UGHomeExtras(self); }
}
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (UGIsPad()) [self fixUIAfrerRotation:UIInterfaceOrientationLandscapeLeft];
    else { MSHookIvar<UIView *>(self, "nowPlayingButton").hidden = YES; UGTightenPhoneHome(self); UGHomeExtras(self); }
}
%end

// Tab screen: the web view fills the space under the 39 pt toolbar, and the
// chord drawer (chordsPanel) is hidden.
@interface Tab : UIViewController
@end

static void UGFitTab(UIViewController *tab) {
    if (!tab.isViewLoaded || !tab.view.superview) return;
    UIView *panel = MSHookIvar<UIView *>(tab, "chordsPanel");
    CGRect p0 = panel.frame;
    UGFitScreen(tab);

    CGRect b = tab.view.bounds;
    UIView *viewer = MSHookIvar<UIView *>(tab, "tabViewer");
    if (viewer) {
        CGRect f = viewer.frame;
        f.size.width = b.size.width;
        f.size.height = b.size.height - f.origin.y;
        viewer.frame = f;
    }
    // The chord drawer is hidden: tapping a chord in the tab already shows its
    // diagram, and the drawer's handle got in the way of reading.
    (void)p0;
    panel.hidden = YES;
}

static UITabBarController *UGTabBarController(void) {
    for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews)
        if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")])
            return MSHookIvar<UITabBarController *>(v, "tabBarController");
    return nil;
}

// The visible app screen: selected tab, then the top of its navigation stack.
static UIViewController *UGVisibleScreen(void) {
    UIViewController *vc = UGTabBarController().selectedViewController;
    if ([vc isKindOfClass:[UINavigationController class]]) vc = [(UINavigationController *)vc topViewController];
    return vc;
}

// Rotation callbacks don't reach the screens inside the tab bar's navigation
// stacks (the app adds its views to the window by hand), so the orientation
// notification drives the refit instead.
static void UGFitAfterRotation(void) {
    for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews)
        if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) UGLayoutOneTool(v);
    UIViewController *vc = UGVisibleScreen();
    if (!vc || !UGIsAppController(vc) || !vc.isViewLoaded) return;
    if (class_getInstanceVariable([vc class], "hintsTable")) UGPlaceHints(vc);
    if ([vc isKindOfClass:NSClassFromString(@"Tab")]) { UGFitTab(vc); return; }
    UGFitScreen(vc);
    if ([vc isKindOfClass:NSClassFromString(@"COREHomeView")]) { if (UGIsPad()) [(COREHomeView *)vc fixUIAfrerRotation:UIInterfaceOrientationLandscapeLeft]; }
    else { UGCenterMenuButtons(vc.view); UGScaleSmallScreen(vc); }
    // Cells keep the layout of the width they were built at: rebuild them.
    for (UIView *v in vc.view.subviews)
        if ([v isKindOfClass:[UITableView class]]) [(UITableView *)v reloadData];
}

%hook UIViewController
// Fit before the first frame is drawn too, so a pushed iPhone-only screen
// never shows for a moment at its 320 pt size (it slid in unscaled before).
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (!UGIsPad() || !UGIsAppController(self) || [self isKindOfClass:NSClassFromString(@"Tab")] ||
        [self isKindOfClass:NSClassFromString(@"COREHomeView")]) return;
    UGFitScreen(self);
    UGCenterMenuButtons(self.view);
    UGScaleSmallScreen(self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!UGIsAppController(self)) return;
    for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews)
        if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) UGLayoutOneTool(v);
    if ([self isKindOfClass:NSClassFromString(@"Tab")]) UGFitTab(self); else UGFitScreen(self);
    if ([self isKindOfClass:NSClassFromString(@"COREHomeView")]) { if (UGIsPad()) UGArrangeHome(self); }
    else {
        UGCenterMenuButtons(self.view);
        UGScaleSmallScreen(self);
        // Some screens build their views just after appearing.
        __weak UIViewController *weakSelf = self;
        for (NSNumber *d in @[ @0.3, @1.0 ])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (weakSelf) UGScaleSmallScreen(weakSelf);
            });
    }
}
- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)from {
    %orig;
    if (!UGIsAppController(self)) return;
    if ([self isKindOfClass:NSClassFromString(@"Tab")]) UGFitTab(self); else UGFitScreen(self);
}
%end

// Some screens (the tuner) override -viewDidAppear: without calling super, so
// the hook above never sees them: fit every pushed screen from the push too.
%hook UINavigationController
- (void)pushViewController:(UIViewController *)vc animated:(BOOL)animated {
    %orig;
    if (!UGIsAppController(vc)) return;
    __weak UIViewController *weakVC = vc;
    for (NSNumber *d in @[ @0.5, @1.2 ])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *v = weakVC;
            if (!v || !v.isViewLoaded || !v.view.window) return;
            if ([v isKindOfClass:NSClassFromString(@"Tab")]) return;
            UGFitScreen(v);
            UGCenterMenuButtons(v.view);
            UGScaleSmallScreen(v);
        });
}
%end

%hook Tab
// Toolbar button widths: the app splits exactly 320 / 480 pt between its
// buttons; split the real width the same way (later buttons take the spare pt).
- (int)widthForButtonWithNumber:(int)n andOrientation:(BOOL)portrait {
    int w = %orig;
    CGFloat design = portrait ? 320 : 480, W = ((UIViewController *)self).view.bounds.size.width;
    int count = (int)lround(design / (w ? w : 1));
    if (count < 1 || W <= design) return w;
    int base = (int)floor(W / count), extra = (int)W - base * count;
    return base + (n >= count - extra ? 1 : 0);
}
- (void)realignUpperPanel:(BOOL)portrait {
    %orig;
    UIView *panel = MSHookIvar<UIView *>(self, "upperPanel");
    CGRect f = panel.frame;
    f.size.width = ((UIViewController *)self).view.bounds.size.width;
    panel.frame = f;
}
- (void)repaintChordsPanelFrame:(int)orientation {   // v12@0:4i8 -- an int
    %orig;
    UGFitTab(self);
}
- (void)showChordsPanel:(id)arg {
    %orig;
    UGFitTab(self);
}
%end

// The tab viewer has a second rating bar: on iPad (and wherever CoreText isn't
// used) -[TabViewer loadWebView:] appends a fixed HTML block -- stars,
// "Tap a star to rate" and a Rate button -- and loads the page through
// -loadData:MIMEType:textEncodingName:baseURL:. That block is cut out here.
static NSData *UGStripRatingHTML(NSData *data) {
    NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSRange start = html ? [html rangeOfString:@"<div id=\"rateMe\">"] : NSMakeRange(NSNotFound, 0);
    if (start.location == NSNotFound) return data;
    NSRange tail = [html rangeOfString:@"<div class=\"ratingDiv\">" options:0
                                 range:NSMakeRange(start.location, html.length - start.location)];
    if (tail.location == NSNotFound) return data;
    NSRange end = [html rangeOfString:@"</button></div>" options:0
                                range:NSMakeRange(tail.location, html.length - tail.location)];
    if (end.location == NSNotFound) return data;
    NSString *out = [html stringByReplacingCharactersInRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)
                                                  withString:@""];
    return [out dataUsingEncoding:NSUTF8StringEncoding];
}

%hook UIWebView
- (void)loadData:(NSData *)data MIMEType:(NSString *)mime textEncodingName:(NSString *)enc baseURL:(NSURL *)base {
    if ([mime isEqualToString:@"text/html"]) data = UGStripRatingHTML(data);
    %orig(data, mime, enc, base);
}
%end

@interface COREApplicationProxy : NSObject
@end

%hook COREApplicationProxy
- (BOOL)isPurchasedTabPro { return YES; }   // c8@0:4
%end

// The app refuses to re-fetch Top 100 for 24h after any attempt, including a
// failed one. The tweak keeps its own 24h cache, so the app may always ask.
%hook CORETop100Proxy
- (BOOL)is24HoursHavePassed { return YES; }
%end

// Guitar Tools, the Tools pack and GTools (tuner, metronome, chord library,
// transpose/format/print in the tab view) were one-time purchases that this
// 2012 build can no longer buy: the products are retired and the old receipt
// check (check_transaction.php) is gone. All are offline features of the app
// itself, so they are unlocked. So is the old one-time Tab Pro purchase
// (com.ultimateguitar.ugt.tabpro), also retired: that unlocks the player and
// the demo song bundled in the app. The bridge fetches no Tab Pro songs: UG's
// Pro tabs today are part of its paid Pro subscription.
%hook COREPurchaseProxy
- (BOOL)purchaseFlag { return YES; }       // "PurchaseFlag": the Tools tab itself
- (BOOL)getTabProPurchaseFlag { return YES; }
- (BOOL)getToolsPackFlag { return YES; }
- (BOOL)getGToolsFlag { return YES; }
%end

#if UG_DEBUG
// ------------------------------------------------------------------ test harness
//
// Debug builds only (make UGDEBUG=1). tweak/ugtest.sh writes commands into
// <Documents>/ug-cmd.txt; they run on the main thread, one per line:
//   shot NAME          screen capture to <Documents>/ug-shot-NAME.png
//   tab N              select bottom tab N (0 Home, 1 Advanced, 2 Favorites, 3 Tab packs, 4 Tools)
//   rotate p|u|l|r     portrait / upside down / landscape left / right
//   type TEXT          put TEXT in the first visible text field
//   button TITLE       fire the first visible button titled TITLE
//   row N [SECTION]    select row N of the first visible table
//   back               pop the current navigation stack
//   dump               log the window's view tree (layout only)
// Results go to the probe log as {"kind":"cmd"}.

static NSArray *UGVisibleViews(Class cls) {
    NSMutableArray *found = [NSMutableArray array];
    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:w ?: [UIView new]];
    while (queue.count) {
        UIView *v = queue[0];
        [queue removeObjectAtIndex:0];
        if (v.hidden || v.alpha < 0.01) continue;
        if ([v isKindOfClass:cls]) {
            CGRect r = [v convertRect:v.bounds toView:nil];
            if (CGRectIntersectsRect(r, w.bounds)) [found addObject:v];
        }
        [queue addObjectsFromArray:v.subviews];
    }
    return found;
}

static NSString *UGRunCommand(NSString *line) {
    NSRange sp = [line rangeOfString:@" "];
    NSString *cmd = sp.location == NSNotFound ? line : [line substringToIndex:sp.location];
    NSString *arg = sp.location == NSNotFound ? @"" : [line substringFromIndex:sp.location + 1];

    if ([cmd isEqualToString:@"shot"]) {
        CGImageRef (*grab)(void) = (CGImageRef (*)(void))dlsym(RTLD_DEFAULT, "UIGetScreenImage");
        CGImageRef img = grab ? grab() : NULL;
        if (!img) return @"no UIGetScreenImage";
        NSData *png = UIImagePNGRepresentation([UIImage imageWithCGImage:img]);
        CGImageRelease(img);
        NSString *path = UGDocPath([NSString stringWithFormat:@"ug-shot-%@.png", arg.length ? arg : @"x"]);
        return [png writeToFile:path atomically:YES] ? path.lastPathComponent : @"write failed";
    }
    if ([cmd isEqualToString:@"tab"]) {
        UITabBarController *tbc = UGTabBarController();
        NSUInteger i = (NSUInteger)[arg integerValue];
        if (!tbc || i >= tbc.viewControllers.count) return @"no such tab";
        UIViewController *vc = tbc.viewControllers[i];
        if ([tbc.delegate respondsToSelector:@selector(tabBarController:shouldSelectViewController:)] &&
            ![tbc.delegate tabBarController:tbc shouldSelectViewController:vc]) return @"refused by delegate";
        tbc.selectedIndex = i;
        if ([tbc.delegate respondsToSelector:@selector(tabBarController:didSelectViewController:)])
            [tbc.delegate tabBarController:tbc didSelectViewController:vc];
        return @"ok";
    }
    if ([cmd isEqualToString:@"rotate"]) {
        NSDictionary *m = @{ @"p": @(UIDeviceOrientationPortrait), @"u": @(UIDeviceOrientationPortraitUpsideDown),
                             @"l": @(UIDeviceOrientationLandscapeLeft), @"r": @(UIDeviceOrientationLandscapeRight) };
        NSNumber *o = m[arg];
        if (!o) return @"rotate p|u|l|r";
        ((void (*)(id, SEL, int))objc_msgSend)([UIDevice currentDevice], @selector(setOrientation:), o.intValue);
        return @"ok";
    }
    if ([cmd isEqualToString:@"focus"]) {
        NSArray *fields = UGVisibleViews([UITextField class]);
        if (!fields.count) return @"no text field";
        [(UITextField *)fields[0] becomeFirstResponder];
        return @"ok";
    }
    if ([cmd isEqualToString:@"type"]) {
        NSArray *fields = UGVisibleViews([UITextField class]);
        UITextField *f = fields.count ? fields[0] : nil;   // firstObject is iOS 7+
        if (!f) return @"no text field";
        f.text = arg;
        [f sendActionsForControlEvents:UIControlEventEditingChanged];
        return @"ok";
    }
    if ([cmd isEqualToString:@"button"]) {
        // Exact title first, then a prefix ("What" for "What's new": steps
        // can't carry single quotes).
        NSArray *buttons = UGVisibleViews([UIButton class]);
        for (int pass = 0; pass < 2; pass++) {
            for (UIButton *b in buttons) {
                NSString *t = [[b titleForState:UIControlStateNormal] ?: b.titleLabel.text
                               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                BOOL hit = pass == 0 ? [t caseInsensitiveCompare:arg] == NSOrderedSame
                                     : [[t lowercaseString] hasPrefix:[arg lowercaseString]];
                if (t.length && hit) {
                    [b sendActionsForControlEvents:UIControlEventTouchUpInside];
                    return @"ok";
                }
            }
        }
        return @"no such button";
    }
    if ([cmd isEqualToString:@"tables"]) {
        NSMutableArray *out = [NSMutableArray array];
        for (UITableView *t in UGVisibleViews([UITableView class]))
            [out addObject:[NSString stringWithFormat:@"%@ off=%.0f inset=%.0f size=%.0f hdr=%@ hdrHidden=%d alpha=%.1f superHidden=%d",
                NSStringFromClass([t.delegate class]), t.contentOffset.y, t.contentInset.top, t.contentSize.height,
                NSStringFromClass([t.tableHeaderView class]), t.tableHeaderView.hidden, t.tableHeaderView.alpha, t.superview.hidden]];
        return [out componentsJoinedByString:@" | "];
    }
    if ([cmd isEqualToString:@"ivar"]) {
        // Fire a button held in an ivar of the visible screen (toolbar icons have no titles).
        UIViewController *vc = UGVisibleScreen();
        Ivar iv = vc ? class_getInstanceVariable([vc class], arg.UTF8String) : NULL;
        id b = iv ? object_getIvar(vc, iv) : nil;
        if (![b isKindOfClass:[UIControl class]]) return @"no such control";
        [(UIControl *)b sendActionsForControlEvents:UIControlEventTouchUpInside];
        return @"ok";
    }
    if ([cmd isEqualToString:@"onetool"]) {
        for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews) {
            if (![v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) continue;
            UIViewController *tool = MSHookIvar<UIViewController *>(v, "oneToolController");
            UIView *bar = MSHookIvar<UIView *>(v, "navBar");
            NSMutableArray *kids = [NSMutableArray array];
            for (UIView *k in v.subviews)
                [kids addObject:[NSString stringWithFormat:@"%@(%.0f,%.0f %.0fx%.0f)%@", NSStringFromClass([k class]), k.frame.origin.x,
                                 k.frame.origin.y, k.frame.size.width, k.frame.size.height, k.hidden ? @"H" : @""]];
            NSString *info = [NSString stringWithFormat:@"tool=%@ loaded=%d toolview=%p superIsApp=%d bar=%p barSuper=%@ kids=%@",
                NSStringFromClass([tool class]), tool.isViewLoaded, tool.isViewLoaded ? tool.view : nil,
                tool.isViewLoaded && tool.view.superview == v, bar, NSStringFromClass([bar.superview class]),
                [kids componentsJoinedByString:@" "]];
            CGAffineTransform before = tool.isViewLoaded ? tool.view.transform : CGAffineTransformIdentity;
            UGLayoutOneTool(v);
            CGAffineTransform after = tool.isViewLoaded ? tool.view.transform : CGAffineTransformIdentity;
            return [info stringByAppendingFormat:@" before=(%.2f,%.2f) after=(%.2f,%.2f) frame=%@",
                    before.a, before.b, after.a, after.b, tool.isViewLoaded ? NSStringFromCGRect(tool.view.frame) : @"-"];
        }
        return @"no app view";
    }
    if ([cmd isEqualToString:@"vc"]) {
        UIViewController *vc = UGVisibleScreen();
        if (!vc) return @"none";
        UIView *v = vc.view;
        NSMutableArray *subs = [NSMutableArray array];
        for (UIView *sub in v.subviews)
            [subs addObject:[NSString stringWithFormat:@"%@(%.0f,%.0f %.0fx%.0f)", NSStringFromClass([sub class]),
                             sub.frame.origin.x, sub.frame.origin.y, sub.frame.size.width, sub.frame.size.height]];
        return [NSString stringWithFormat:@"%@ view=%@(%.0fx%.0f) subs=%@", NSStringFromClass([vc class]),
                NSStringFromClass([v class]), v.bounds.size.width, v.bounds.size.height, [subs componentsJoinedByString:@" "]];
    }
    if ([cmd isEqualToString:@"vccall"]) {
        UIViewController *vc = UGVisibleScreen();
        SEL sel = NSSelectorFromString(arg);
        if (![vc respondsToSelector:sel]) return @"no target";
        ((void (*)(id, SEL, id))objc_msgSend)(vc, sel, nil);
        return @"ok";
    }
    if ([cmd isEqualToString:@"tapbtn"]) {
        // tapbtn N: fire touch-up-inside on the Nth visible UIButton of the screen.
        // tapbtn boxN: the Nth button in the iPad tool box instead.
        BOOL inBox = [arg hasPrefix:@"box"];
        if (inBox) arg = [arg substringFromIndex:3];
        UIViewController *vc = UGVisibleScreen();
        NSMutableArray *btns = [NSMutableArray array];
        for (UIView *b in UGVisibleViews([UIButton class])) {
            UIView *box = b;
            while (box && box.tag != kUGToolBoxTag) box = box.superview;
            if (inBox ? box != nil : (vc && [b isDescendantOfView:vc.view])) [btns addObject:b];
        }
        NSInteger n = [arg integerValue];
        if (n < 0 || n >= (NSInteger)btns.count) return [NSString stringWithFormat:@"only %lu buttons", (unsigned long)btns.count];
        [(UIButton *)btns[n] sendActionsForControlEvents:UIControlEventTouchUpInside];
        return @"ok";
    }
    if ([cmd isEqualToString:@"call"]) {
        // call CLASS SELECTOR: send SELECTOR (with nil) to the first visible view of CLASS.
        NSArray *parts = [arg componentsSeparatedByString:@" "];
        Class cls = parts.count == 2 ? NSClassFromString(parts[0]) : Nil;
        NSArray *views = cls ? UGVisibleViews(cls) : nil;
        SEL sel = parts.count == 2 ? NSSelectorFromString(parts[1]) : NULL;
        if (!views.count || ![views[0] respondsToSelector:sel]) return @"no target";
        ((void (*)(id, SEL, id))objc_msgSend)(views[0], sel, nil);
        return @"ok";
    }
    if ([cmd isEqualToString:@"row"]) {
        NSArray *parts = [arg componentsSeparatedByString:@" "];
        NSArray *tables = UGVisibleViews([UITableView class]);
        UITableView *t = tables.count ? tables[0] : nil;
        if (!t) return @"no table";
        NSIndexPath *ip = [NSIndexPath indexPathForRow:[parts[0] integerValue]
                                             inSection:parts.count > 1 ? [parts[1] integerValue] : 0];
        if (ip.section >= [t numberOfSections] || ip.row >= [t numberOfRowsInSection:ip.section]) return @"no such row";
        [t selectRowAtIndexPath:ip animated:NO scrollPosition:UITableViewScrollPositionNone];
        if ([t.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
            [t.delegate tableView:t didSelectRowAtIndexPath:ip];
        return @"ok";
    }
    if ([cmd isEqualToString:@"back"]) {
        UIViewController *sel = UGTabBarController().selectedViewController;
        UINavigationController *nav = [sel isKindOfClass:[UINavigationController class]] ? (UINavigationController *)sel : sel.navigationController;
        if (!nav || nav.viewControllers.count < 2) return @"nothing to pop";
        [nav popViewControllerAnimated:YES];
        return @"ok";
    }
    if ([cmd isEqualToString:@"dump"]) {
        UIWindow *w = [UIApplication sharedApplication].keyWindow;
        NSMutableArray *lines = [NSMutableArray array];
        UGDumpView(w, 0, 12, lines);
        UGLog(@{ @"kind": @"diag", @"what": @"views", @"why": @"cmd",
                 @"orientation": @([UIApplication sharedApplication].statusBarOrientation), @"tree": lines });
        return @"ok";
    }
    return @"unknown command";
}

static void UGPollCommands(void) {
    // ugtest.sh appends to ug-cmd.txt; renaming it first is atomic, so steps
    // appended while this batch runs go into a fresh file for the next poll.
    NSString *path = UGDocPath(@"ug-cmd.txt"), *running = UGDocPath(@"ug-cmd.run");
    if (rename(path.fileSystemRepresentation, running.fileSystemRepresentation) != 0) return;
    NSString *text = [NSString stringWithContentsOfFile:running encoding:NSUTF8StringEncoding error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:running error:NULL];
    if (!text.length) return;
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!line.length) continue;
        NSString *result;
        @try { result = UGRunCommand(line); }
        @catch (NSException *e) { result = [NSString stringWithFormat:@"exception %@", e.name]; }
        UGLog(@{ @"kind": @"cmd", @"cmd": line, @"result": result ?: @"" });
    }
}
#endif

%ctor {
    @autoreleasepool {
        [NSURLProtocol registerClass:[UGServeProtocol class]];
        dispatch_async(dispatch_get_main_queue(), ^{ [UIApplication sharedApplication].applicationIconBadgeNumber = 0; });
        UGLog(@{ @"kind": @"boot",
                 @"bundle": [[NSBundle mainBundle] bundleIdentifier] ?: @"",
                 @"version": [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"" });
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
            queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
#if UG_DEBUG
                    UGDumpWindow(@"active");
#endif
                });
            }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidChangeStatusBarFrameNotification object:nil
            queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { UGFitRootToStatusBar(); }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidChangeStatusBarOrientationNotification object:nil
            queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
                // The app re-lays screens out in stages after a rotation; fit after.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ UGFitAfterRotation(); });
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    UGFitAfterRotation();
#if UG_DEBUG
                    UGDumpWindow(@"rotate");
#endif
                });
            }];
#if UG_DEBUG
        // Launch snapshots (flag file ug-snap-launch in Documents): catches
        // anything shown before the command channel starts.
        if ([[NSFileManager defaultManager] fileExistsAtPath:UGDocPath(@"ug-snap-launch")]) {
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil
                queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
                    NSArray *times = @[ @0, @0.15, @0.3, @0.5, @0.8 ];
                    [times enumerateObjectsUsingBlock:^(NSNumber *t, NSUInteger i, BOOL *stop) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            UGRunCommand([NSString stringWithFormat:@"shot launch%lu", (unsigned long)i]);
                        });
                    }];
                }];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSTimer scheduledTimerWithTimeInterval:0.5 target:[NSBlockOperation blockOperationWithBlock:^{ UGPollCommands(); }]
                                           selector:@selector(main) userInfo:nil repeats:YES];
        });
#endif
        // Warm the Top 100 cache in the background so the screen opens fast.
        dispatch_async(UGFetchQueue(), ^{
            @autoreleasepool {
                NSInteger st = 0;
                (void)UGRouteTop(&st);
            }
        });
    }
}
