// Search, artist pages, Top 100 and live search suggestions.
#import "UGCommon.h"

static const NSTimeInterval kTopTTL = 24 * 60 * 60;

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

// -------------------------------------------------------------- search cache
//
// A query's results are kept for an hour (typing it again, or paging back and
// forth, needs no network), and for two weeks for offline reading. With no
// network and nothing kept, the tabs already on the device are searched.

static const NSTimeInterval kUGSearchCacheTTL = 60 * 60;
static const NSTimeInterval kUGSearchCacheKeep = 14 * 24 * 60 * 60;

static NSString *UGSearchCachePath(NSString *key) {
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dir = UGDocPath(@"ug-revival-search");
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                                                    attributes:nil error:NULL];
    });
    NSString *name = key.length ? UGDataHash(key) : nil;
    return name ? [dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"xml"]] : nil;
}

// The kept results: only when the app could parse them (a cut file is no
// cache), and only while they are young enough for what was asked.
static NSString *UGSearchCacheRead(NSString *key, BOOL freshOnly) {
    if (!key.length) return nil;
    NSString *path = UGSearchCachePath(key);
    if (!path) return nil;
    NSDate *mtime = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
    NSString *xml = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!xml.length || !mtime || [xml rangeOfString:@"</results>"].location == NSNotFound) return nil;
    NSTimeInterval age = -[mtime timeIntervalSinceNow];
    if (age >= kUGSearchCacheKeep) return nil;
    if (freshOnly && age >= kUGSearchCacheTTL) return nil;
    return xml;
}

static void UGSearchCacheWrite(NSString *key, NSString *xml) {
    if (!key.length || !xml.length) return;
    if ([xml rangeOfString:@"</results>"].location == NSNotFound) return;
    NSString *path = UGSearchCachePath(key);
    if (path) [xml writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// A search with no network: the tabs on the device that match the query, in
// the app's own <results> shape, so a result still opens its kept tab.
static NSString *UGCachedSearchXML(NSString *value, NSInteger page, NSUInteger limit) {
    if (page != 1 || !value.length) return nil;
    NSArray *rows = UGTabCacheMatches(value, limit);
    if (!rows.count) return nil;
    NSMutableString *xml = [NSMutableString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<results page=\"1\" total=\"%lu\" bands_found=\"0\">\n",
        (unsigned long)rows.count];
    UGAppendResultRows(xml, rows);
    [xml appendString:@"</results>\n"];
    return xml;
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

NSString *UGRouteSearch(NSDictionary *q, NSInteger *status) {
    if ([q[@"band_id"] length]) return UGRouteBand(q[@"band_id"], MAX(1, [q[@"page"] integerValue]), status);
    if ([q[@"random"] isEqual:@"1"]) return UGRouteRandom(status);

    NSString *value = q[@"value"] ?: @"";
    NSInteger page = MAX(1, [q[@"page"] integerValue]);
    // A search the user typed is remembered, and offered next time.
    if (page == 1 && value.length) UGRecentSearchesAdd(value);

    // Typed before, or paged back to: answered as it was, with no network.
    id types = q[@"type[]"];
    NSString *typeKey = [types isKindOfClass:[NSArray class]] ? [types componentsJoinedByString:@","]
                                                             : (types ?: @"");
    NSString *cacheKey = [NSString stringWithFormat:@"%@|%ld|%@", value, (long)page, typeKey];
    NSString *keptResults = UGSearchCacheRead(cacheKey, YES);
    if (keptResults) {
        UGLog(@{ @"kind": @"route", @"route": @"search", @"cache": @"fresh" });
        *status = 200;
        return keptResults;
    }
    NSMutableString *url = [NSMutableString stringWithFormat:
        @"https://www.ultimate-guitar.com/search.php?search_type=title&value=%@&page=%ld",
        UGURLEncode(value), (long)page];
    // The app's numeric type codes are UG's own and the web search accepts them.
    for (NSString *t in q[@"type[]"]) [url appendFormat:@"&type[]=%@", UGURLEncode(t)];

    NSInteger st = 0;
    NSDictionary *d = UGPageData(UGFetch(url, &st));
    if (!d) {
        // No network: what this query answered before, else the tabs already
        // on the device that match it, so a search is never an error screen.
        NSString *stale = UGSearchCacheRead(cacheKey, NO);
        if (stale) {
            UGLog(@{ @"kind": @"route", @"route": @"search", @"cache": @"stale", @"status": @(st) });
            *status = 200;
            return stale;
        }
        NSString *offline = UGCachedSearchXML(value, page, 30);
        if (offline) {
            UGLog(@{ @"kind": @"route", @"route": @"search", @"cache": @"offline", @"status": @(st) });
            *status = 200;
            return offline;
        }
        *status = st == 404 ? 200 : 503;
        return st == 404 ? UGEmptyResults() : nil;
    }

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
    UGSearchCacheWrite(cacheKey, xml);
    UGLog(@{ @"kind": @"route", @"route": @"search", @"results": @(results.count), @"kept": @(kept),
             @"bands": @(bands), @"artist_rows": @(artistRows), @"pages": @(pages) });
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
NSString *UGRouteTop(NSInteger *status) {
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
// Drops work for a query that is no longer wanted: a search that is closed
// asks for suggestions for an empty field, which nothing should answer.
void UGSuggestCancel(void) {
    @synchronized (UGSuggestLock()) { gLatestSuggestQuery = nil; }
}

static BOOL UGIsLatestSuggest(NSString *q) {
    @synchronized (UGSuggestLock()) { return [gLatestSuggestQuery isEqualToString:q]; }
}

@interface CORESearchProxy : NSObject
- (void)onSocket:(id)sock didReadData:(NSData *)data withTag:(long)tag;
@end

// ------------------------------------------------------------------ recents
//
// The searches typed on this device, newest first, and the suggestions of a
// query typed a moment ago: a query typed again is answered without the
// network, and a failed fetch falls back to what is already known.

static NSString *const kUGSearchFile = @"ug-searches.plist";
static const NSUInteger kUGSearchKeep = 20;
static const NSTimeInterval kUGSuggestionTTL = 120;

// list with query added at the front: at most cap entries, and no duplicate.
NSArray *UGRecentMerged(NSArray *list, NSString *query, NSUInteger cap) {
    if (![list isKindOfClass:[NSArray class]]) list = @[];
    NSString *q = [query isKindOfClass:[NSString class]]
        ? [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    if (!q.length) return list;
    NSMutableArray *out = [NSMutableArray arrayWithObject:q];
    for (id old in list) {
        if (![old isKindOfClass:[NSString class]] || ![old length]) continue;
        if ([old caseInsensitiveCompare:q] == NSOrderedSame) continue;
        if (out.count >= cap) break;
        [out addObject:old];
    }
    return out;
}

// The entries of list that contain query, in list order.
NSArray *UGRecentMatching(NSArray *list, NSString *query, NSUInteger cap) {
    if (![list isKindOfClass:[NSArray class]]) return @[];
    NSString *q = [query isKindOfClass:[NSString class]]
        ? [[query lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    NSMutableArray *out = [NSMutableArray array];
    for (id s in list) {
        if (![s isKindOfClass:[NSString class]] || ![s length]) continue;
        if (q.length && [[s lowercaseString] rangeOfString:q].location == NSNotFound) continue;
        if (out.count >= cap) break;
        [out addObject:s];
    }
    return out;
}

NSArray *UGRecentSearches(void) {
    id list = UGDataLoad(kUGSearchFile)[@"searches"];
    return [list isKindOfClass:[NSArray class]] ? list : @[];
}

void UGRecentSearchesAdd(NSString *query) {
    if (!UGPrefBool(@"RecentSearches", YES)) return;
    UGDataSave(@{ @"searches": UGRecentMerged(UGRecentSearches(), query, kUGSearchKeep) }, kUGSearchFile);
}

static NSMutableDictionary *gUGSuggestionCache;   // query -> @{ items, at }, guarded by UGSuggestLock()

static NSArray *UGSuggestionCached(NSString *query, BOOL anyAge) {
    @synchronized (UGSuggestLock()) {
        id e = query.length ? gUGSuggestionCache[query] : nil;
        if (![e isKindOfClass:[NSDictionary class]]) return nil;
        NSArray *items = ((NSDictionary *)e)[@"items"];
        NSNumber *at = ((NSDictionary *)e)[@"at"];
        if (![items isKindOfClass:[NSArray class]]) return nil;
        if (!anyAge && [[NSDate date] timeIntervalSince1970] - at.doubleValue > kUGSuggestionTTL) return nil;
        return items;
    }
}

static void UGSuggestionRemember(NSString *query, NSArray *items) {
    if (!query.length || ![items isKindOfClass:[NSArray class]]) return;
    @synchronized (UGSuggestLock()) {
        if (!gUGSuggestionCache) gUGSuggestionCache = [NSMutableDictionary dictionary];
        gUGSuggestionCache[query] = @{ @"items": items, @"at": @([[NSDate date] timeIntervalSince1970]) };
        if (gUGSuggestionCache.count > 20) {
            NSDictionary *cache = gUGSuggestionCache;
            NSArray *oldest = [cache.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                id ta = [cache[a] isKindOfClass:[NSDictionary class]] ? cache[a][@"at"] : @0;
                id tb = [cache[b] isKindOfClass:[NSDictionary class]] ? cache[b][@"at"] : @0;
                return [(NSNumber *)ta compare:(NSNumber *)tb];
            }];
            for (NSUInteger i = 0; i < oldest.count && gUGSuggestionCache.count > 20; i++)
                [gUGSuggestionCache removeObjectForKey:oldest[i]];
        }
    }
}

// The app's list: a JSON array of the words to offer.
static void UGDeliverSuggestions(id proxy, NSArray *items, NSString *query) {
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


static NSArray *UGFetchSuggestions(NSString *query) {
    NSString *key = [[query lowercaseString] stringByReplacingOccurrencesOfString:@" " withString:@"_"];
    if (key.length > 5) key = [key substringToIndex:5];
    NSString *url = [NSString stringWithFormat:@"https://www.ultimate-guitar.com/static/article/suggestions/%@/%@.js",
                     UGURLEncode([key substringToIndex:1]), UGURLEncode(key)];
    NSData *body = UGFetch(url, NULL);
    id json = body ? [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL] : nil;
    NSArray *all = [json isKindOfClass:[NSDictionary class]] ? json[@"suggestions"] : nil;
    if (![all isKindOfClass:[NSArray class]]) return @[];

    // UG's suggestions are keyed by the first 5 letters, so a longer query is
    // matched by those, not by all of what was typed: "holy forever chris
    // tomlin" offers what starts with "holy".
    NSString *lower = [[key stringByReplacingOccurrencesOfString:@"_" withString:@" "]
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableArray *out = [NSMutableArray array];
    for (id s in all) {
        if (![s isKindOfClass:[NSString class]]) continue;
        if (lower.length && ![[s lowercaseString] hasPrefix:lower]) continue;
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

    // Before a word is typed, and while it is one letter long, the list offers
    // the recent searches, so the search screen opens with something to tap.
    if (query.length < 2 && UGPrefBool(@"RecentSearches", YES)) {
        NSArray *recent = UGRecentMatching(UGRecentSearches(), query, 10);
        if (recent.count) { UGDeliverSuggestions(self, recent, query); return; }
    }
    if (!query.length) return;

    __weak id proxy = self;
    dispatch_async(UGFetchQueue(), ^{
        @autoreleasepool {
            // Typing faster than the network: skip queries already superseded.
            // (No dispatch_sync to main here: the main thread can be blocked in a
            // synchronous tab request that waits on this same queue.)
            if (!UGIsLatestSuggest(query)) return;

            // The same prefix typed again is answered from the last fetch.
            NSArray *items = UGSuggestionCached(query, NO);
            if (!items) {
                items = UGFetchSuggestions(query);
                if (items.count) UGSuggestionRemember(query, items);
                // Offline: an earlier answer, else the search itself.
                else items = UGSuggestionCached(query, YES) ?: UGRecentMatching(UGRecentSearches(), query, 10);
            }
            UGDeliverSuggestions(proxy, items, query);
        }
    });
}
%end

// The app's search form and home screen, declared here for the hooks below.
@interface CORESearchForm : UIView
@end

@interface COREHomeView : UIViewController
@end

// The search field of a screen, given the screen's view or its search form:
// on the home, or on the search screen. Cleared once the search is closed,
// after the app's own call has returned (inside it, changing the field raised
// an exception and closed the app).
void UGClearSearchSoon(UIView *view) {
    __weak UIView *weakView = view;
    // When the home comes back, the app is still moving its screens: the
    // field is cleared once that has settled.
    NSArray *waits = @[ @0.2, @0.8 ];
    [waits enumerateObjectsUsingBlock:^(NSNumber *wait, NSUInteger i, BOOL *stop) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *v = weakView;
            if (!v) return;
            // Only an ivar the screen really has is read: on another screen it
            // would be a pointer from nowhere.
            UITextField *field = nil;
            Class formClass = NSClassFromString(@"CORESearchForm");
            if ([v isKindOfClass:formClass] && class_getInstanceVariable([v class], "searchTextField"))
                field = MSHookIvar<UITextField *>(v, "searchTextField");
            for (UIView *p = v; p && !field; p = p.superview) {
                id owner = p.nextResponder;
                if (![owner isKindOfClass:[UIViewController class]] ||
                    !class_getInstanceVariable([owner class], "search")) continue;
                UIView *form = MSHookIvar<UIView *>(owner, "search");
                if (form && class_getInstanceVariable([form class], "searchTextField"))
                    field = MSHookIvar<UITextField *>(form, "searchTextField");
            }
            if (!field || field.isFirstResponder) return;   // still being typed into
            if (!UGPrefBool(@"ClearSearch", !UGIsPad()) || !field.text.length) return;
            UGSuggestCancel();   // the empty field must not ask for suggestions
            field.text = @"";
        });
    }];
}

%hook CORESearchForm
// The text that was typed goes with the screen when it is closed: the app
// keeps it in the field, so the next search would start with the last one.
- (void)hideKeyboard {
    %orig;
    UGClearSearchSoon(self);
}
- (void)textFieldDidEndEditing:(UITextField *)field {
    %orig;
    UGClearSearchSoon(self);
}
%end

%hook COREHomeView
// The last search is not left in the home screen's field. On iPad it is
// cleared before the screen starts appearing: clearing it afterwards made the
// app throw while it was moving its screens back.
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (UGIsPad()) UGClearSearchSoon(self.view);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!UGIsPad()) UGClearSearchSoon(self.view);
}
%end
