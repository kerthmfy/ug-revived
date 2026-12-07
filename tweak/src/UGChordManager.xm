// Chord diagrams from a tab's applicature, and transpose answered from the open tab's own shapes.
#import "UGCommon.h"

// UG applicature -> chord variations as @[name, txt, app, fret]. UG lists
// strings high e first; the app's diagrams read low E first. Frets are
// absolute; -1 is a muted string. Only 6-string shapes are kept (ukulele
// shapes have 4 and the app draws 6). At most 4 variations per chord.
NSArray *UGChordVariations(NSDictionary *applicature) {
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

NSString *UGChordsXML(NSDictionary *applicature) {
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

void UGRememberTabChords(NSArray *vars) {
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

NSString *UGRouteApplicatures(NSDictionary *q) {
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
