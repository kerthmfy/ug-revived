// Tests of the tweak's own logic, run on a Mac by tools/tests/run.sh.
//
// This file is the last part of the generated program: the tweak's pure
// functions are put in front of it, taken from tweak/src as they are, so a
// test can never pass against a copy that has drifted. It does not compile on
// its own.
//
// Placeholder fixtures only: made-up songs, artists and chord shapes, with no
// tab or lyric content from anyone.

static NSUInteger gPass;
static NSUInteger gFail;

static void ok(BOOL cond, NSString *what) {
    if (cond) {
        gPass++;
        return;
    }
    gFail++;
    printf("FAIL  %s\n", what.UTF8String);
}

// A tab as the route reads it from a page, and a chord in the shapes UG
// describes: frets from the high string down, -1 for a muted string.
static NSDictionary *UGTabFixture(void) {
    return @{ @"id": @"1001", @"song_name": @"Probe & Song", @"artist_name": @"Probe Artist",
              @"type": @"Chords", @"version": @"1", @"rating": @"4.5", @"votes": @"12",
              @"username": @"probe", @"user_id": @"1", @"date": @"1325376000" };
}

static NSDictionary *UGApplicatureFixture(void) {
    return @{ @"C": @[ @{ @"frets": @[ @0, @1, @0, @2, @3, @-1 ],
                         @"fingers": @[ @0, @1, @0, @2, @3, @0 ],
                         @"fret": @1 } ] };
}

static void testText(void) {
    // HTML entities, named and numeric, as UG's pages carry them.
    ok([UGDecodeEntities(@"&amp;&lt;&gt;&#65;&#x42;&nbsp;") isEqualToString:@"&<>AB\u00a0"],
       @"entities: named and numeric decode");
    ok([UGDecodeEntities(@"&ndash;&euro;") isEqualToString:@"\u2013\u20ac"], @"entities: the extra names decode");
    ok([UGDecodeEntities(@"&unknown;") isEqualToString:@"&unknown;"], @"entities: an unknown name stays as it is");
    ok([UGDecodeEntities(@"plain text") isEqualToString:@"plain text"], @"entities: text without them is unchanged");
    ok([UGDecodeEntities(@"a & b") isEqualToString:@"a & b"], @"entities: a bare ampersand stays");

    // XML escaping and CDATA.
    ok([UGHTMLEscape(@"a & b < c > d") isEqualToString:@"a &amp; b &lt; c &gt; d"], @"escape: three characters");
    NSString *attr = UGXMLAttr(@"q\"uote & <tag>");
    ok([attr rangeOfString:@"&quot;"].location != NSNotFound, @"attr: the quote is escaped");
    ok([attr rangeOfString:@"&amp;"].location != NSNotFound, @"attr: the ampersand is escaped");
    NSString *lines = UGXMLAttr(@"a\nb\rc");
    ok([lines isEqualToString:@"a b c"], @"attr: a newline becomes a space");
    ok([UGXMLClean(@"a\x01" @"b\tc\nd\re\x1f") isEqualToString:@"ab\tc\nd\re"],
       @"clean: controls go, tabs and newlines stay");
    ok([UGCDATASafe(@"a]]>b") isEqualToString:@"a]]]]><![CDATA[>b"], @"cdata: a body cannot close itself early");
    ok([UGCDATASafe(@"plain") isEqualToString:@"plain"], @"cdata: plain text is unchanged");
}

static void testSearch(void) {
    // The app's own query string.
    NSURL *url = [NSURL URLWithString:@"http://app.ultimate-guitar.com/iphone/search.php"
                                       "?value=the%20beatles&page=2&type%5B%5D=200&type%5B%5D=300&random=0"];
    NSDictionary *q = url ? UGQuery(url) : @{};
    ok([q[@"value"] isEqualToString:@"the beatles"], @"query: a value is decoded");
    ok([q[@"page"] isEqualToString:@"2"], @"query: a page is read");
    ok([q[@"type[]"] isEqual:@[ @"200", @"300" ]], @"query: repeated keys are an array");
    ok([q[@"random"] isEqualToString:@"0"], @"query: a plain key is a string");

    // UG's search results, as the app's <result> rows.
    NSMutableString *xml = [NSMutableString string];
    NSArray *rows = @[ @{ @"id": @"1001", @"song_name": @"Probe & Song", @"artist_name": @"Probe Artist",
                          @"type": @"Chords", @"version": @"1", @"rating": @"4.5", @"votes": @"12",
                          @"date": @"1325376000" },
                        @{ @"id": @"1002", @"song_name": @"x", @"artist_name": @"y", @"type": @"Power" },
                        @{ @"song_name": @"no id", @"artist_name": @"y", @"type": @"Chords" },
                        @{ @"id": @"1003", @"song_name": @"x", @"artist_name": @"y", @"type": @"Bass Tabs" } ];
    NSUInteger kept = UGAppendResultRows(xml, rows);
    ok(kept == 2, @"search: only rows the app can show are kept");
    ok([xml rangeOfString:@"id=\"1001\""].location != NSNotFound, @"search: the kept row's id");
    ok([xml rangeOfString:@"name=\"Probe &amp; Song\""].location != NSNotFound, @"search: a name is escaped");
    ok([xml rangeOfString:@"type=\"chords\""].location != NSNotFound, @"search: the app's type code");
    ok([xml rangeOfString:@"type_2=\"\""].location != NSNotFound, @"search: the second type stays empty");
    ok([xml rangeOfString:@"rating=\"4.50\""].location != NSNotFound, @"search: the rating");
    ok([xml rangeOfString:@"date=\"2012-01-01 00:00:00\""].location != NSNotFound, @"search: the date");
    ok([xml rangeOfString:@"id=\"1002\""].location == NSNotFound, @"search: an unshowable type is dropped");
    ok([xml rangeOfString:@"id=\"1003\""].location != NSNotFound, @"search: bass tabs are shown");
    ok([xml rangeOfString:@"url=\"http://app.ultimate-guitar.com/iphone/tab.php?id=1001&amp;app_version=2.1.0\""]
           .location != NSNotFound, @"search: the row points at the tab");
}

static void testTabPage(void) {
    // A page as the app parses it, built from a fixture.
    NSString *content = @"[Verse]\n[ch]C[/ch]  [ch]G[/ch]\nplaceholder line\n";
    NSString *chords = UGChordsXML(UGApplicatureFixture());
    NSString *xml = UGTabXMLFromPage(UGTabFixture(), content, @"chords", @"E A D G B E", chords);
    ok(xml != nil, @"tab: a page is built");
    ok([xml hasPrefix:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>"], @"tab: the page starts with its declaration");
    ok([xml rangeOfString:@"<tab id=\"1001\" tab_id=\"1001\""].location != NSNotFound, @"tab: the id and its copy");
    ok([xml rangeOfString:@"name=\"Probe &amp; Song\""].location != NSNotFound, @"tab: the name is escaped");
    ok([xml rangeOfString:@"artist=\"Probe Artist\""].location != NSNotFound, @"tab: the artist");
    ok([xml rangeOfString:@"type=\"chords\""].location != NSNotFound, @"tab: the app's type");
    ok([xml rangeOfString:@"rating=\"4.50\""].location != NSNotFound, @"tab: the rating");
    ok([xml rangeOfString:@"tuning=\"E A D G B E\""].location != NSNotFound, @"tab: the tuning");
    ok([xml rangeOfString:@"date=\"2012-01-01 00:00:00\""].location != NSNotFound, @"tab: the date");
    ok([xml rangeOfString:@"<content><![CDATA[<pre>[Verse]"].location != NSNotFound, @"tab: the body is CDATA");
    ok([xml rangeOfString:@"class=\"chord\">C</font>"].location != NSNotFound, @"tab: chords are marked for the app");
    ok([xml rangeOfString:@"class=\"chord\">G</font>"].location != NSNotFound, @"tab: every chord is marked");
    ok([xml rangeOfString:@"<chords>"].location != NSNotFound, @"tab: the diagrams come with it");
    ok([xml hasSuffix:@"</tab>\n"], @"tab: the page closes");
    ok(UGTabCacheValid(xml), @"tab: the app's parser accepts it");

    // A body that would end its own CDATA, and a page without chords.
    NSString *cut = UGTabXMLFromPage(UGTabFixture(), @"placeholder]]>line", @"tabs", nil, @"");
    // The body is HTML-escaped before it goes into the CDATA, so its own "]]>"
    // can never end it: only the one that closes the body is there.
    ok([cut rangeOfString:@"]]&gt;line"].location != NSNotFound, @"tab: a body's own end is escaped");
    ok([cut componentsSeparatedByString:@"]]>"].count == 2, @"tab: only the CDATA's own end closes it");
    ok(UGTabCacheValid(cut), @"tab: the parser accepts that page too");
    ok([cut rangeOfString:@"tuning=\"E A D G B E\""].location != NSNotFound, @"tab: a missing tuning falls back");
    ok([cut rangeOfString:@"<chords>"].location == NSNotFound, @"tab: no diagrams, none added");
    ok(UGTabXMLFromPage(nil, @"x", @"chords", nil, nil) == nil, @"tab: no fields, no page");
}

static void testChords(void) {
    // Diagrams, from the shapes UG describes.
    NSArray *vars = UGChordVariations(UGApplicatureFixture());
    ok(vars.count == 1, @"chords: every chord is a variation");
    ok([vars[0][0] isEqualToString:@"C"], @"chords: the chord's name");
    ok([vars[0][1] isEqualToString:@"x 3 2 0 1 0"], @"chords: the frets run from the low string");
    ok([vars[0][2] isEqualToString:@"0 3 2 0 1 0"], @"chords: the fingers line up with the frets");
    ok([vars[0][3] isEqualToString:@"1"], @"chords: the base fret");

    NSDictionary *odd = @{ @"C": @[ @{ @"frets": @[ @0, @1, @0, @2, [NSNull null], @-1 ] },
                                   @{ @"frets": @[ @0, @1 ] },
                                   @{ @"frets": @[ @0, @1, @0, @2, @3, @-1 ], @"fret": @0 } ] };
    NSArray *kept = UGChordVariations(odd);
    ok(kept.count == 1, @"chords: shapes that don't fit are dropped");
    ok([kept[0][3] isEqualToString:@"1"], @"chords: the base fret is at least one");
    ok(UGChordVariations(nil).count == 0, @"chords: no shapes, no diagrams");

    NSString *xml = UGChordsXML(UGApplicatureFixture());
    ok([xml rangeOfString:@"<chord><name>C</name><variations>"].location != NSNotFound, @"diagrams: a chord opens");
    ok([xml rangeOfString:@"<variation><txt>x 3 2 0 1 0</txt><app>0 3 2 0 1 0</app><fret>1</fret></variation>"]
           .location != NSNotFound, @"diagrams: a variation holds its shape");
    ok([xml componentsSeparatedByString:@"<chord>"].count == 2, @"diagrams: one chord element per chord");
    ok([UGChordsXML(nil) isEqualToString:@""], @"diagrams: no shapes, nothing");
}

static void testTranspose(void) {
    ok(UGPitch(@"C") == 0, @"pitch: C");
    ok(UGPitch(@"A#") == 10 && UGPitch(@"Bb") == 10, @"pitch: two names for one note");
    ok(UGPitch(@"B") == 11 && UGPitch(@"Cb") == 11, @"pitch: B and Cb");
    ok(UGPitch(@"H") == -1, @"pitch: an unknown name");

    NSInteger root = 0, bass = 0;
    NSString *suffix = nil;
    ok(UGSplitChord(@"C#m7", &root, &suffix, &bass), @"split: a chord with a suffix");
    ok(root == 1 && [suffix isEqualToString:@"m7"] && bass == -1, @"split: the root and its suffix");
    ok(UGSplitChord(@"G/B", &root, &suffix, &bass), @"split: a chord over a bass note");
    ok(root == 7 && [suffix isEqualToString:@""] && bass == 11, @"split: the bass note is read");
    ok(!UGSplitChord(@"Hm", &root, &suffix, &bass), @"split: an unknown root");

    NSArray *shifted = UGShiftShape(@[ @"C", @"x 3 2 0 1 0", @"0 0 0 0 0 0", @"1" ], 2);
    ok([shifted[1] isEqualToString:@"x 5 4 2 3 2"], @"shift: every fret moves by two");
    ok([shifted[3] isEqualToString:@"2"], @"shift: the base fret follows the lowest");
    NSArray *octave = UGShiftShape(@[ @"C", @"x 12 11 10 9 8", @"0 0 0 0 0 0", @"8" ], 12);
    ok([octave[1] isEqualToString:@"x 12 11 10 9 8"], @"shift: an octave down when the neck runs out");
    NSArray *muted = UGShiftShape(@[ @"D", @"x x 0 2 3 2", @"0 0 0 0 0 0", @"1" ], 1);
    ok([muted[1] isEqualToString:@"x x 1 3 4 3"], @"shift: muted strings stay muted");

    // The transposed page the app asks for, from the chord it showed.
    UGRememberTabChords(UGChordVariations(UGApplicatureFixture()));
    NSString *xml = UGRouteApplicatures(@{ @"D": @"", @"tuning": @"E A D G B E" });
    ok([xml rangeOfString:@"<name>D</name>"].location != NSNotFound, @"transpose: the chord asked for");
    ok([xml rangeOfString:@"<txt>x 5 4 2 3 2</txt>"].location != NSNotFound, @"transpose: the shape is moved");
    NSString *none = UGRouteApplicatures(@{ @"H": @"", @"tuning": @"E A D G B E" });
    ok([none rangeOfString:@"<chords></chords>"].location != NSNotFound, @"transpose: an unknown chord matches nothing");
}

static void testCache(void) {
    NSString *page = @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tab id=\"1001\" name=\"n\">"
                      "<content><![CDATA[x]]></content></tab>\n";
    NSTimeInterval t = 1000000;

    // What a kept page is, and what it is not.
    ok(UGTabCacheValid(page), @"cache: a whole tab page is kept");
    ok(!UGTabCacheValid([page substringToIndex:page.length - 12]), @"cache: a cut page is refused");
    ok(!UGTabCacheValid(@""), @"cache: an empty page is refused");
    ok(!UGTabCacheValid(@"<?xml version=\"1.0\"?>\n<results/>\n"), @"cache: another route's page is refused");
    ok(!UGTabCacheValid(@"<tab id=\"1\"><content>x</content>"), @"cache: a page with no end is refused");

    // Expiration: fresh for a week, kept for two months.
    ok(UGTabCacheEntryFresh(@{ @"at": @(t) }, t + 60), @"cache: a page read a minute ago is fresh");
    ok(!UGTabCacheEntryFresh(@{ @"at": @(t) }, t + 8 * 24 * 60 * 60), @"cache: a week old is read again");
    ok(UGTabCacheEntryKept(@{ @"at": @(t) }, t + 8 * 24 * 60 * 60), @"cache: a week old is kept for offline");
    ok(UGTabCacheEntryKept(@{ @"at": @(t) }, t + 59 * 24 * 60 * 60), @"cache: two months short of the end");
    ok(!UGTabCacheEntryKept(@{ @"at": @(t) }, t + 61 * 24 * 60 * 60), @"cache: two months old goes");
    ok(!UGTabCacheEntryFresh(@{}, t), @"cache: a page with no date is no cache");
    ok(!UGTabCacheEntryKept(@{ @"at": @"soon" }, t), @"cache: a page with a bad date is no cache");

    // Where a kept page lives: always in the cache folder, whatever the id.
    ok([UGTabCachePath(@"/tmp", @"1001") isEqualToString:@"/tmp/1001.plist"], @"cache: a page's file is its id");
    ok([UGTabCachePath(@"/tmp", @"../1001") isEqualToString:@"/tmp/1001.plist"], @"cache: an odd id stays inside");
    ok([UGTabCachePath(@"/tmp", @"a/b c") isEqualToString:@"/tmp/abc.plist"], @"cache: ids are letters and digits");
    ok([UGTabCachePath(@"/tmp", @"../../etc/passwd") isEqualToString:@"/tmp/etcpasswd.plist"],
       @"cache: an id cannot reach another folder");
    ok(UGTabCachePath(@"/tmp", @"") == nil, @"cache: no id, no file");
    ok(UGTabCachePath(@"", @"1001") == nil, @"cache: no folder, no file");
}

static void testRequests(void) {
    // A newer query makes older suggestion work stale: the guard the
    // suggestion path uses to drop what it should not deliver.
    @synchronized (UGSuggestLock()) { gLatestSuggestQuery = @"beatles"; }
    ok(!UGIsLatestSuggest(@"bea"), @"cancellation: an older query's work is dropped");
    ok(UGIsLatestSuggest(@"beatles"), @"cancellation: the newest query's work runs");
    ok(!UGIsLatestSuggest(@""), @"cancellation: an empty query is not the newest");

    // The fetch queue runs one job at a time: requests never overlap.
    __block int32_t inFlight = 0, maxInFlight = 0, ran = 0;
    dispatch_queue_t fetch = UGFetchQueue();
    ok(fetch != NULL, @"concurrency: there is a fetch queue");
    dispatch_apply(50, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t i) {
        dispatch_sync(fetch, ^{
            int32_t now = __sync_fetch_and_add(&inFlight, 1) + 1;   // the count with this job in it
            if (now > maxInFlight) maxInFlight = now;
            usleep(200);
            __sync_fetch_and_sub(&inFlight, 1);
            __sync_fetch_and_add(&ran, 1);
        });
    });
    ok(ran == 50, @"concurrency: every queued job ran");
    ok(maxInFlight == 1, @"concurrency: the fetch queue ran them one at a time");

    // The http lock can be taken twice (a nested fetch), and it keeps its
    // holders apart.
    NSRecursiveLock *lock = UGHTTPLock();
    ok(lock != nil, @"concurrency: there is an http lock");
    [lock lock];
    [lock lock];
    [lock unlock];
    [lock unlock];
    ok(YES, @"concurrency: the http lock is recursive");

    __block int32_t guarded = 0;
    dispatch_apply(20, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t i) {
        [UGHTTPLock() lock];
        int32_t v = guarded;
        usleep(100);
        guarded = v + 1;
        [UGHTTPLock() unlock];
    });
    ok(guarded == 20, @"concurrency: the holders of the http lock were alone");
}

int main(void) {
    @autoreleasepool {
        testText();
        testSearch();
        testTabPage();
        testChords();
        testTranspose();
        testCache();
        testRequests();
        printf(gFail ? "\n%lu passed, %lu failed\n" : "\n%lu checks passed\n",
               (unsigned long)gPass, (unsigned long)gFail);
    }
    return gFail ? 1 : 0;
}
