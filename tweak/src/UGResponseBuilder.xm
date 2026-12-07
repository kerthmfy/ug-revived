// XML and text helpers, query parsing, and the small routes: news, account, favorites, votes, news images.
#import "UGCommon.h"

// ------------------------------------------------------------------ text helpers

NSString *UGStr(id v) {
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    return @"";
}

// NSXMLParser rejects the whole document on one invalid character, so control
// characters (other than tab, LF, CR) and U+FFFE/U+FFFF are dropped.
NSString *UGXMLClean(NSString *s) {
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

NSString *UGXMLAttr(id v) {
    NSString *s = UGXMLClean(UGStr(v));
    s = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    s = [s stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    s = [s stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    s = [s stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    return s;
}

NSString *UGHTMLEscape(NSString *s) {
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

NSString *UGDecodeEntities(NSString *s) {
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

NSString *UGURLEncode(NSString *s) {
    return (__bridge_transfer NSString *)CFURLCreateStringByAddingPercentEscapes(
        NULL, (__bridge CFStringRef)s, NULL, CFSTR("!*'();:@&=+$,/?%#[] "), kCFStringEncodingUTF8);
}

NSDictionary *UGQuery(NSURL *url) {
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

// ------------------------------------------------------------------ type mapping

// UG web type -> the app's type string. nil = not renderable by this app
// (Guitar Pro, Power, Video, Official, MuseScore need players it doesn't have).
NSString *UGAppType(NSString *ugType) {
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        m = @{ @"Chords": @"chords", @"Ukulele Chords": @"chords", @"Tabs": @"tabs",
               @"Bass Tabs": @"bass", @"Drum Tabs": @"drums" };
    });
    return m[ugType];
}

NSString *UGDate(id unix) {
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

NSString *UGRating(id r) {
    return [NSString stringWithFormat:@"%.2f", [UGStr(r) doubleValue]];
}

NSString *UGEmptyResults(void) {
    return @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<results page=\"1\" total=\"0\" bands_found=\"0\"></results>\n";
}

// A literal "]]>" would end a CDATA section early.
NSString *UGCDATASafe(NSString *s) {
    return [s stringByReplacingOccurrencesOfString:@"]]>" withString:@"]]]]><![CDATA[>"];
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

NSData *UGRouteNewsImage(NSURL *url, NSInteger *status) {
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
NSString *UGRouteNews(NSInteger *status) {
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
NSString *UGRouteUser(NSInteger *status) {
    *status = 200;
    return @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<response session_id=\"ugrevival-local\" user_id=\"1\"/>\n";
}

// Favorites live on the device. Backup/restore (GET, JSON) and sync/union
// (POST, XML) all report "nothing to synchronize".
NSString *UGRouteFavorites(NSString *method, NSInteger *status) {
    *status = 200;
    if ([method isEqualToString:@"POST"])
        return @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<response></response>\n";
    return @"{\"error_code\":0,\"tab_items\":[]}";
}

// Ratings are kept by the app; the reply echoes the user's own vote.
NSString *UGRouteVote(NSDictionary *q, NSInteger *status) {
    *status = 200;
    return [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<response error_code=\"0\"><tab_item id=\"%@\" votes=\"1\" rating=\"%@\"/></response>\n",
        UGXMLAttr(q[@"tab_id"]), UGXMLAttr(q[@"rating"])];
}
