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
#import "src/UGCommon.h"

static NSString *const kFixtureDir = @"/Library/UGRevival/fixtures";

// ------------------------------------------------------------------ routes

typedef struct { NSInteger status; __unsafe_unretained NSString *note; } UGStatus;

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
    if ([cmd isEqualToString:@"css"]) {
        // The stylesheet the next tab gets, from the current settings.
        return UGReadingCSS(UGPrefInt(@"TabFontSize", 0), UGPrefBool(@"DarkReading", NO));
    }
    if ([cmd isEqualToString:@"recent"]) {
        if ([arg hasPrefix:@"add "]) { UGRecentSearchesAdd([arg substringFromIndex:4]); return @"ok"; }
        if ([arg isEqualToString:@"clear"]) { UGDataSave(@{}, @"ug-searches.plist"); return @"ok"; }
        return [UGRecentSearches() componentsJoinedByString:@" | "];
    }
    if ([cmd isEqualToString:@"readpos"]) {
        // Reading positions kept for tabs read on this device.
        return [NSString stringWithFormat:@"%lu tabs remembered",
                                          (unsigned long)UGDataLoad(@"ug-reading.plist").count];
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
