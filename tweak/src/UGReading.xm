// Reading a tab: its text size, dark mode, wrapped lines, the reading
// position, and the screen staying awake while reading.
//
// The app shows a tab by loading its HTML into a UIWebView, so a tab is
// changed with a stylesheet added to that page and with the web view's scroll
// offset, never by changing the app's own screens.
#import "UGCommon.h"

static NSString *const kUGReadingFile = @"ug-reading.plist";
static const NSUInteger kUGReadingKeep = 300;    // tabs remembered, oldest dropped

static const void *kUGReadingKey = &kUGReadingKey;        // document key of the loaded page
static const void *kUGReadingOffset = &kUGReadingOffset;  // offset to resume at
static __weak UIWebView *gUGTabReader;                   // the tab page being read
static BOOL gUGReadingAwake;                             // the idle timer is off because of us

// On a wide screen the text keeps a readable column instead of running the
// full width; a phone keeps the app's own width.
static CGFloat UGReadingWidth(void) {
    return UGIsPad() ? 720 : 0;
}

static NSInteger UGReadingSize(void) {
    NSInteger size = UGPrefInt(@"TabFontSize", 0);
    return (size >= 10 && size <= 32) ? size : 0;
}

// The stylesheet: the app's own text size unless one was picked, and wrapped
// lines so a long chord line is read instead of scrolled sideways.
NSString *UGReadingCSS(NSInteger size, BOOL dark, CGFloat maxWidth) {
    NSMutableString *css = [NSMutableString stringWithString:
        @"html{-webkit-text-size-adjust:none;}\n"
         // The app gives the page's body an inline width of 0 pt, which lets
         // the text run wider than the screen: it fills the page instead.
         "body{margin:0 !important;padding:0 8px 40px !important;width:auto !important;}\n"
         "pre{white-space:pre-wrap !important;word-wrap:break-word !important;}\n"];
    if (size >= 10) [css appendFormat:@"body,pre{font-size:%ldpx !important;}\npre{line-height:1.35 !important;}\n",
                                              (long)size];
    if (maxWidth >= 300) [css appendFormat:
        @"body{max-width:%.0fpx !important;margin-left:auto !important;margin-right:auto !important;}\n", maxWidth];
    if (dark) [css appendString:@"html,body{background:#111 !important;color:#d8d8d8 !important;}\n"
                               "pre{color:inherit !important;}\n"
                               "font.chord,a{color:#9ecbff !important;}\n"];
    return css;
}

NSString *UGReadingStyledHTML(NSString *html, NSInteger size, BOOL dark, CGFloat maxWidth) {
    if (![html isKindOfClass:[NSString class]] || !html.length) return html;
    NSString *style = [NSString stringWithFormat:@"<style type=\"text/css\">%@</style>",
                                                 UGReadingCSS(size, dark, maxWidth)];
    NSRange head = [html rangeOfString:@"</head>" options:NSCaseInsensitiveSearch];
    if (head.location != NSNotFound)
        return [html stringByReplacingCharactersInRange:head withString:[style stringByAppendingString:@"</head>"]];
    return [style stringByAppendingString:html];
}

static NSString *UGJSString(NSString *s) {
    NSMutableString *out = [NSMutableString stringWithString:@"'"];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '\'' || c == '\\') [out appendFormat:@"\\%C", c];
        else if (c == '\n') [out appendString:@"\\n"];
        else [out appendFormat:@"%C", c];
    }
    [out appendString:@"'"];
    return out;
}

// A page loaded before its web view reached the tab is styled here instead.
static void UGApplyReadingScript(UIWebView *web) {
    NSInteger size = UGReadingSize();
    BOOL dark = UGPrefBool(@"DarkReading", NO);
    if (!size && !dark) return;
    NSString *css = [UGReadingCSS(size, dark, UGReadingWidth()) stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSString *js = [NSString stringWithFormat:
        @"(function(){var s=document.getElementById('ug-reading');"
         "if(!s){var h=document.head||document.getElementsByTagName('head')[0];if(!h)return;"
         "s=document.createElement('style');s.id='ug-reading';h.appendChild(s);}"
         "s.textContent=%@;})()", UGJSString(css)];
    [web stringByEvaluatingJavaScriptFromString:js];
}

static UIWebView *UGTabWebView(UIViewController *tab) {
    if (![tab isKindOfClass:[UIViewController class]] || !tab.isViewLoaded) return nil;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:tab.view];
    for (NSUInteger i = 0; i < queue.count && i < 200; i++) {
        UIView *v = queue[i];
        if ([v isKindOfClass:[UIWebView class]]) return (UIWebView *)v;
        [queue addObjectsFromArray:v.subviews];
    }
    return nil;
}

// The tab page of the app: its web view sits in the tab's own view, and the
// visible screen names the tab when the page is loaded from the tab bar.
static UIViewController *UGTabController(UIWebView *web) {
    Class tabClass = NSClassFromString(@"Tab");
    if (!tabClass) return nil;
    for (UIView *v = web; v; v = v.superview) {
        id owner = v.nextResponder;
        if ([owner isKindOfClass:tabClass]) return owner;
    }
    UIViewController *vc = UGVisibleScreen();
    if ([vc isKindOfClass:tabClass] && [web isDescendantOfView:vc.view]) return vc;
    return nil;
}

static NSDictionary *UGReadingEntry(NSDictionary *positions, NSString *key) {
    id e = key.length ? positions[key] : nil;
    return [e isKindOfClass:[NSDictionary class]] ? e : nil;
}

static CGFloat UGStoredOffset(NSString *key) {
    id y = UGReadingEntry(UGDataLoad(kUGReadingFile), key)[@"y"];
    return [y isKindOfClass:[NSNumber class]] ? [y doubleValue] : 0;
}

static void UGStoreOffset(NSString *key, CGFloat y) {
    if (!key.length || !UGPrefBool(@"RememberPosition", YES)) return;
    NSMutableDictionary *positions = [UGDataLoad(kUGReadingFile) mutableCopy];
    if (y < 40) [positions removeObjectForKey:key];    // at the top: nothing to resume
    else positions[key] = @{ @"y": @(y), @"t": @([[NSDate date] timeIntervalSince1970]) };
    if (positions.count > kUGReadingKeep) {
        NSDictionary *sorted = positions;
        NSArray *oldest = [sorted.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            id ta = UGReadingEntry(sorted, a)[@"t"], tb = UGReadingEntry(sorted, b)[@"t"];
            return [(NSNumber *)ta ?: @0 compare:(NSNumber *)tb ?: @0];
        }];
        for (NSUInteger i = 0; i < oldest.count && positions.count > kUGReadingKeep; i++)
            [positions removeObjectForKey:oldest[i]];
    }
    UGDataSave(positions, kUGReadingFile);
}

// The page the app is about to show. It is remembered here, keyed on the page
// as the app made it (so the text size never changes which page a position
// belongs to), and its reading position is looked up. A tab is loaded before
// its screen is on the window, so this is all that is known at this point.
static void UGReadingRemember(UIWebView *web, NSString *html) {
    if (![html isKindOfClass:[NSString class]] || !html.length) return;
    NSString *key = UGDataHash(html);
    objc_setAssociatedObject(web, kUGReadingKey, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
    CGFloat y = UGStoredOffset(key);
    objc_setAssociatedObject(web, kUGReadingOffset, y > 0 ? @(y) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// The page the app is about to show, prepared for reading. The app shows a
// tab with loadHTMLString: (a page it made itself) and sometimes loadData:,
// so both go through here.
static NSString *UGStyledTabString(UIWebView *web, NSString *html) {
    if (![html isKindOfClass:[NSString class]] || !html.length) return html;
    UGReadingRemember(web, html);
    NSInteger size = UGReadingSize();
    BOOL dark = UGPrefBool(@"DarkReading", NO);
    if (!size && !dark) return html;
    return UGReadingStyledHTML(html, size, dark, UGReadingWidth());
}

static NSData *UGStyledTabData(UIWebView *web, NSData *data) {
    NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!html.length) return data;
    NSString *styled = UGStyledTabString(web, html);
    NSData *out = [styled dataUsingEncoding:NSUTF8StringEncoding];
    return out ?: data;
}

static void UGSaveReading(UIWebView *web) {
    NSString *key = objc_getAssociatedObject(web, kUGReadingKey);
    if (!key.length || ![web respondsToSelector:@selector(scrollView)]) return;
    CGFloat y = web.scrollView.contentOffset.y;
    UGStoreOffset(key, y);
    // Coming back to this tab resumes where it was left, not where it started.
    objc_setAssociatedObject(web, kUGReadingOffset, y > 0 ? @(y) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void UGRestoreReading(UIWebView *web) {
    NSNumber *target = objc_getAssociatedObject(web, kUGReadingOffset);
    if (![target isKindOfClass:[NSNumber class]] || target.doubleValue < 1) return;
    if (!UGPrefBool(@"RememberPosition", YES)) return;
    if (![web respondsToSelector:@selector(scrollView)]) return;
    // The page's own height is known only once it is laid out: try twice.
    for (NSNumber *delay in @[ @0.4, @1.2 ]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            // Another page loaded meanwhile: its own position applies now.
            if (objc_getAssociatedObject(web, kUGReadingOffset) != target) return;
            UIScrollView *scroll = [web respondsToSelector:@selector(scrollView)] ? web.scrollView : nil;
            if (!scroll) return;
            CGFloat y = target.doubleValue;
            if (y > scroll.contentSize.height) return;    // the page is shorter than it was
            [scroll setContentOffset:CGPointMake(scroll.contentOffset.x, y) animated:NO];
        });
    }
}

static void UGReadingAwake(BOOL on) {
    if (on == gUGReadingAwake) return;
    gUGReadingAwake = on;
    [UIApplication sharedApplication].idleTimerDisabled = on;
}

// A tab is loaded before its screen is on the window: once it is, the page is
// styled in place (the stylesheet is added to the document itself).
static void UGReadingEventually(UIWebView *web) {
    __weak UIWebView *weakWeb = web;
    for (NSNumber *step in @[ @0.3, @0.9, @1.8 ]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(step.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIWebView *page = weakWeb;
            if (!page || !UGTabController(page)) return;
            UGApplyReadingScript(page);
            UGRestoreReading(page);
            if (UGPrefBool(@"KeepAwake", YES)) UGReadingAwake(YES);
        });
    }
}

static void UGTabReading(UIViewController *tab) {
    UIWebView *web = UGTabWebView(tab);
    if (!web) return;
    gUGTabReader = web;
    UGApplyReadingScript(web);
    UGRestoreReading(web);
    if (UGPrefBool(@"KeepAwake", YES)) UGReadingAwake(YES);
}

%hook UIWebView
- (void)loadHTMLString:(NSString *)html baseURL:(NSURL *)base {
    UIWebView *web = self;
    UIViewController *tab = UGTabController(web);
    if (tab) UGSaveReading(web);                      // the page this one replaces
    NSString *page = tab ? UGStyledTabString(web, html) : html;
    if (!tab) UGReadingRemember(web, html);
    %orig(page, base);
    if (tab) {
        UGRestoreReading(web);
        if (UGPrefBool(@"KeepAwake", YES)) UGReadingAwake(YES);
    }
    UGReadingEventually(web);
}
- (void)loadData:(NSData *)data MIMEType:(NSString *)mime textEncodingName:(NSString *)enc baseURL:(NSURL *)base {
    UIWebView *web = self;
    UIViewController *tab = (!mime || [mime hasPrefix:@"text/html"]) ? UGTabController(web) : nil;
    if (tab) {
        UGSaveReading(web);                          // the page this one replaces
        data = UGStyledTabData(web, data);
        gUGTabReader = web;
    } else if ((!mime || [mime hasPrefix:@"text/html"])) {
        UGReadingRemember(web, [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
    }
    %orig(data, mime, enc, base);
    if (tab) {
        UGRestoreReading(web);
        if (UGPrefBool(@"KeepAwake", YES)) UGReadingAwake(YES);
    }
    UGReadingEventually(web);
}
%end

%hook Tab
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UGTabReading((UIViewController *)self);
}
// The web view is in the screen once it has appeared: style the page then.
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGTabReading((UIViewController *)self);
}
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    // Reading stops when the tab closes, so a long tab doesn't keep the
    // screen awake while another screen is open.
    if (gUGTabReader) UGSaveReading(gUGTabReader);
    gUGTabReader = nil;
    UGReadingAwake(NO);
}
%end

%ctor {
    // The app going to the background ends the reading session too.
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) { UGReadingAwake(NO); }];
}
