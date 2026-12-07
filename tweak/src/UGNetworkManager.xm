// The fetch queue, the HTTP lock and the synchronous fetch of Ultimate Guitar pages, with their embedded JSON.
#import "UGCommon.h"

static NSString *const kUserAgent =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15";

// ------------------------------------------------------------------ fetching

// One serial queue for every live fetch. iOS 6 CFNetwork crashed in
// imdb-revival with several synchronous requests alive at once.
dispatch_queue_t UGFetchQueue(void) {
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

NSData *UGFetch(NSString *urlString, NSInteger *statusOut) {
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
id UGJSONPath(id root, NSString *path) {
    id v = root;
    for (NSString *key in [path componentsSeparatedByString:@"."]) {
        if (![v isKindOfClass:[NSDictionary class]]) return nil;
        v = ((NSDictionary *)v)[key];
    }
    return v;
}

// Returns store.page.data from a UG page, or nil.
NSDictionary *UGPageData(NSData *html) {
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
