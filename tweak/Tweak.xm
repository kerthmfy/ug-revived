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
        // A keystroke goes through the field's delegate; setting text does
        // not, so the app's own suggestion path is driven here as typing does.
        NSString *old = f.text ?: @"";
        f.text = arg;
        [f sendActionsForControlEvents:UIControlEventEditingChanged];
        id<UITextFieldDelegate> delegate = f.delegate;
        if ([delegate respondsToSelector:@selector(textField:shouldChangeCharactersInRange:replacementString:)]) {
            [delegate textField:f shouldChangeCharactersInRange:NSMakeRange(0, old.length) replacementString:arg];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:UITextFieldTextDidChangeNotification object:f];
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
            [out addObject:[NSString stringWithFormat:@"%@ s=%ld r=%ld off=%.0f inset=%.0f size=%.0f hdr=%@ hdrHidden=%d alpha=%.1f superHidden=%d",
                NSStringFromClass([t.delegate class]), (long)[t numberOfSections],
                [t numberOfSections] > 0 ? (long)[t numberOfRowsInSection:0] : 0,
                t.contentOffset.y, t.contentInset.top, t.contentSize.height,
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
        // The longest list on screen: a filter menu or a dropdown is shorter
        // than the rows it sits over.
        UITableView *t = nil;
        NSInteger most = -1;
        for (UITableView *u in UGVisibleViews([UITableView class])) {
            NSInteger rows = (NSInteger)[u numberOfRowsInSection:0];
            if (rows > most) { most = rows; t = u; }
        }
        if (!t) return @"no table";
        NSIndexPath *ip = [NSIndexPath indexPathForRow:[parts[0] integerValue]
                                             inSection:parts.count > 1 ? [parts[1] integerValue] : 0];
        // A table whose counts cannot be read (a custom data source that
        // builds its rows itself) is still tapped.
        NSInteger sections = (NSInteger)[t numberOfSections];
        if (sections > 0 && (ip.section >= sections || ip.row >= (NSInteger)[t numberOfRowsInSection:ip.section]))
            return @"no such row";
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
        return UGReadingCSS(UGPrefInt(@"TabFontSize", 0), UGPrefBool(@"DarkReading", NO),
                            UGIsPad() ? 720 : 0);
    }
    if ([cmd isEqualToString:@"recent"]) {
        if ([arg hasPrefix:@"add "]) { UGRecentSearchesAdd([arg substringFromIndex:4]); return @"ok"; }
        if ([arg isEqualToString:@"clear"]) { UGDataSave(@{}, @"ug-searches.plist"); return @"ok"; }
        return [UGRecentSearches() componentsJoinedByString:@" | "];
    }
    if ([cmd isEqualToString:@"js"]) {
        // js CODE: runs code in the tab's page and answers what it returns.
        NSString *code = arg.length ? arg : [NSString stringWithContentsOfFile:UGDocPath(@"ug-js.txt")
                                                                     encoding:NSUTF8StringEncoding error:NULL];
        if (!code.length) return @"no code (argument or Documents/ug-js.txt)";
        UIWebView *web = nil;
        for (UIWebView *w in UGVisibleViews([UIWebView class])) { web = w; break; }
        if (!web) return @"no web view";
        NSString *out = [web stringByEvaluatingJavaScriptFromString:code];
        return out.length ? out : @"(empty)";
    }
    if ([cmd isEqualToString:@"screen"]) {
        // The geometry the iPad shell has to work with: the window, the app
        // view and its container, and the rail, with their turns.
        UIWindow *win = [UIApplication sharedApplication].keyWindow;
        UIView *app = nil, *container = nil;
        for (UIView *v in win.subviews)
            if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) app = v;
        for (UIView *v in app.subviews)
            if ([v isKindOfClass:NSClassFromString(@"UILayoutContainerView")]) container = v;
        UIView *rail = [win viewWithTag:0x554C] ?: [app viewWithTag:0x554C];
        return [NSString stringWithFormat:
            @"win=%@ screen=%@ appFrame=%@ status=%ld device=%ld app=%@ t=%@ rail=%@ t=%@ container=%@ t=%@",
            NSStringFromCGRect(win.frame), NSStringFromCGRect([UIScreen mainScreen].bounds),
            NSStringFromCGRect([UIScreen mainScreen].applicationFrame),
            (long)[UIApplication sharedApplication].statusBarOrientation,
            (long)[UIDevice currentDevice].orientation,
            NSStringFromCGRect(app.frame), NSStringFromCGAffineTransform(app.transform),
            rail ? NSStringFromCGRect(rail.frame) : @"none",
            rail ? NSStringFromCGAffineTransform(rail.transform) : @"-",
            container ? NSStringFromCGRect(container.frame) : @"none",
            container ? NSStringFromCGAffineTransform(container.transform) : @"-"];
    }
    if ([cmd isEqualToString:@"shell"]) {
        // The iPad shell as it stands: rail, tab bar, panel and the screen.
        UIView *app = nil;
        for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews)
            if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) app = v;
        UIView *rail = [[app viewWithTag:0x554C] isKindOfClass:[UIView class]] ? [app viewWithTag:0x554C] : nil;
        UIView *panel = [[app viewWithTag:0x554D] isKindOfClass:[UIView class]] ? [app viewWithTag:0x554D] : nil;
        UITabBarController *tbc = UGTabBarController();
        UIViewController *vc = UGVisibleScreen();
        return [NSString stringWithFormat:@"rail=%.0f railView=%@ tabBar=%@ panel=%@ screen=%@ %.0fx%.0f",
                UGPadRail(), rail && !rail.hidden ? @"shown" : @"none",
                tbc.tabBar.hidden ? @"hidden" : @"shown", panel && !panel.hidden ? @"shown" : @"none",
                NSStringFromClass([vc class]),
                vc.isViewLoaded ? vc.view.bounds.size.width : 0, vc.isViewLoaded ? vc.view.bounds.size.height : 0];
    }
    if ([cmd isEqualToString:@"rail"]) {
        // The tab bar's items as the rail reads them: title and artwork size.
        UITabBarController *tbc = UGTabBarController();
        if (!tbc) return @"no tab bar controller";
        NSMutableArray *out = [NSMutableArray array];
        NSArray *items = tbc.tabBar.items;
        for (NSUInteger i = 0; i < items.count; i++) {
            UITabBarItem *it = items[i];
            [out addObject:[NSString stringWithFormat:@"%lu:%@|img=%@", (unsigned long)i,
                it.title ?: @"-", it.image ? [NSString stringWithFormat:@"%.0fx%.0f", it.image.size.width, it.image.size.height] : @"none"]];
        }
        return [out componentsJoinedByString:@" ; "];
    }
    if ([cmd isEqualToString:@"methods"]) {
        // methods CLASS: the class's own and instance method names.
        Class cls = NSClassFromString(arg);
        if (!cls) return @"no such class";
        NSMutableArray *out = [NSMutableArray array];
        unsigned int n = 0;
        Method *list = class_copyMethodList(object_getClass(cls), &n);
        for (unsigned int i = 0; i < n; i++)
            [out addObject:[NSString stringWithFormat:@"+%s", sel_getName(method_getName(list[i]))]];
        free(list);
        list = class_copyMethodList(cls, &n);
        for (unsigned int i = 0; i < n; i++)
            [out addObject:[NSString stringWithFormat:@"-%s", sel_getName(method_getName(list[i]))]];
        free(list);
        return [out componentsJoinedByString:@" "];
    }
    if ([cmd isEqualToString:@"classes"]) {
        // classes PART: the loaded class names that contain PART.
        int count = objc_getClassList(NULL, 0);
        if (count <= 0) return @"no classes";
        Class *all = (Class *)malloc(sizeof(Class) * (NSUInteger)count);
        if (!all) return @"no memory";
        count = objc_getClassList(all, count);
        NSMutableArray *out = [NSMutableArray array];
        for (int i = 0; i < count; i++) {
            const char *name = class_getName(all[i]);
            if (name && strstr(name, arg.UTF8String)) [out addObject:[NSString stringWithUTF8String:name]];
        }
        free(all);
        return [out componentsJoinedByString:@" "];
    }
    if ([cmd isEqualToString:@"text"]) {
        // text: the text in the first visible text field, the search bar.
        for (UITextField *field in UGVisibleViews([UITextField class]))
            return [NSString stringWithFormat:@"\"%@\"", field.text ?: @""];
        return @"no text field";
    }
    if ([cmd isEqualToString:@"ivars"]) {
        // ivars [CLASS]: the visible screen's instance variables and what they
        // hold (the object's class), for finding the app's views.
        UIViewController *vc = UGVisibleScreen();
        if ([vc isKindOfClass:[UINavigationController class]]) vc = [(UINavigationController *)vc topViewController];
        if (arg.length) {
            Class want = NSClassFromString(arg);
            for (UIViewController *c in vc.navigationController.viewControllers)
                if ([c isKindOfClass:want]) { vc = c; break; }
        }
        if (!vc) return @"no screen";
        NSMutableArray *out = [NSMutableArray arrayWithObject:NSStringFromClass([vc class])];
        unsigned int count = 0;
        for (Class c = [vc class]; c && c != [NSObject class]; c = class_getSuperclass(c)) {
            Ivar *list = class_copyIvarList(c, &count);
            for (unsigned int i = 0; i < count; i++) {
                const char *name = ivar_getName(list[i]);
                const char *type = ivar_getTypeEncoding(list[i]);
                if (!name || !type || type[0] != '@') continue;
                id v = nil;
                @try { v = object_getIvar(vc, list[i]); } @catch (__unused id e) { v = nil; }
                [out addObject:[NSString stringWithFormat:@"%s=%s", name,
                                   v ? class_getName([v class]) : "-"]];
            }
            free(list);
        }
        return [out componentsJoinedByString:@" "];
    }
    if ([cmd isEqualToString:@"hintsclear"]) {
        // Test only: empties the list of suggestions through the app's own
        // setter, so backing out of a search can be tried with it empty.
        SEL setter = NSSelectorFromString(@"setAllTipsArray:");
        UIViewController *screen = UGVisibleScreen();
        if ([screen isKindOfClass:[UINavigationController class]])
            screen = [(UINavigationController *)screen topViewController];
        NSMutableArray *tried = [NSMutableArray array];
        NSMutableArray *holders = [NSMutableArray arrayWithObject:screen ?: [NSNull null]];
        for (UIViewController *c in screen.navigationController.viewControllers) {
            [holders addObject:c];
            for (Class k = [c class]; k && k != [NSObject class]; k = class_getSuperclass(k)) {
                Ivar iv = class_getInstanceVariable(k, "search");
                if (!iv) continue;
                id form = nil;
                @try { form = object_getIvar(c, iv); } @catch (__unused id e) { form = nil; }
                if (form) [holders addObject:form];
            }
        }
        BOOL done = NO;
        for (id holder in holders) {
            if (holder == [NSNull null] || ![holder respondsToSelector:setter]) continue;
            ((void (*)(id, SEL, id))objc_msgSend)(holder, setter, @[]);
            [tried addObject:NSStringFromClass([holder class])];
            done = YES;
        }
        for (UIViewController *c in screen.navigationController.viewControllers) {
            for (Class k = [c class]; k && k != [NSObject class]; k = class_getSuperclass(k)) {
                if (!class_getInstanceVariable(k, "hintsTable")) continue;
                UITableView *t = MSHookIvar<UITableView *>(c, "hintsTable");
                [t reloadData];
            }
        }
        return done ? [NSString stringWithFormat:@"ok %@", [tried componentsJoinedByString:@","]]
                    : @"no setter";
    }
    if ([cmd isEqualToString:@"hintson"]) {
        // Test only: the app fades the list in after a real keystroke, which
        // a scripted one does not always do. Shows it so a tap can be tested.
        UIViewController *vc = UGVisibleScreen();
        UIView *hints = vc ? MSHookIvar<UIView *>(vc, "hintsTable") : nil;
        if (!hints) return @"no list";
        hints.hidden = NO;
        hints.alpha = 1;
        return @"ok";
    }
    if ([cmd isEqualToString:@"hints"]) {
        // The search field and the suggestions list, with their geometry.
        UIViewController *vc = UGVisibleScreen();
        if (!vc || !vc.isViewLoaded) return @"no screen";
        UIView *root = vc.view;
        UIView *hints = MSHookIvar<UIView *>(vc, "hintsTable");
        UIView *form = MSHookIvar<UIView *>(vc, "search");
        UITextField *tf = form ? MSHookIvar<UITextField *>(form, "searchTextField") : nil;
        return [NSString stringWithFormat:@"screen=%@ root=%@ form=%@ tf=%@ hints=%@ hidden=%d alpha=%.2f content=%@ super=%@",
                NSStringFromClass([vc class]), NSStringFromCGRect(root.bounds),
                form ? NSStringFromCGRect(form.frame) : @"none",
                tf ? NSStringFromCGRect([tf convertRect:tf.bounds toView:root]) : @"none",
                hints ? NSStringFromCGRect(hints.frame) : @"none", hints.hidden, hints.alpha,
                [hints isKindOfClass:[UITableView class]] ? NSStringFromCGSize(((UITableView *)hints).contentSize) : @"-",
                hints ? NSStringFromClass([hints.superview class]) : @"-"];
    }
    if ([cmd isEqualToString:@"selfcheck"]) {
        // Everything the tweak decides on its own, checked in the app: the
        // answers are in the probe log, so the app's look isn't needed.
        NSMutableArray *out = [NSMutableArray array];
        NSUInteger failed = 0;
#define UG_CHECK(cond, name) do { \
            BOOL ok_ = (cond); \
            if (!ok_) failed++; \
            [out addObject:[NSString stringWithFormat:@"%@ %@", ok_ ? @"ok" : @"FAIL", name]]; } while (0)
        UG_CHECK(UGPadRailWidthFor(500) == 0, @"rail: none on a narrow screen");
        UG_CHECK(UGPadRailWidthFor(768) == 65, @"rail: 65 pt on 768");
        UG_CHECK(UGPadRailWidthFor(1024) == 87, @"rail: 87 pt on 1024");
        UG_CHECK(UGPadRailWidthFor(1536) == 96, @"rail: capped at 96 pt");
        UG_CHECK(UGPadPanelWidthFor(600) == 0, @"panel: no room on a narrow screen");
        UG_CHECK(UGPadPanelWidthFor(768) == 300, @"panel: 300 pt at its narrowest");
        UG_CHECK(UGPadPanelWidthFor(1024) == 369, @"panel: 369 pt on 1024");
        UG_CHECK(UGPadPanelWidthFor(1536) == 460, @"panel: capped at 460 pt");
        NSString *css = UGReadingCSS(18, NO, 720);
        UG_CHECK([css rangeOfString:@"font-size:18px"].location != NSNotFound, @"css: the picked size");
        UG_CHECK([css rangeOfString:@"max-width:720px"].location != NSNotFound, @"css: a column on a wide screen");
        UG_CHECK([UGReadingCSS(0, NO, 0) rangeOfString:@"max-width:"].location == NSNotFound,
                 @"css: the app's width on a phone");
        UG_CHECK([UGReadingCSS(0, YES, 0) rangeOfString:@"#111"].location != NSNotFound, @"css: dark");
        UG_CHECK([UGRecentMerged(@[ @"a" ], @"A", 20) isEqual:@[ @"A" ]], @"recent: no duplicate in another case");
        UG_CHECK([UGDataHash(@"x") isEqualToString:UGDataHash(@"x")], @"hash: the same page keeps its key");
        NSString *page = @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tab id=\"1\" name=\"n\">"
                          "<content><![CDATA[x]]></content></tab>\n";
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        UG_CHECK(UGTabCacheValid(page), @"cache: a tab page is accepted");
        UG_CHECK(!UGTabCacheValid([page substringToIndex:page.length - 10]), @"cache: a cut page is refused");
        UG_CHECK(!UGTabCacheValid(@""), @"cache: an empty page is refused");
        UG_CHECK(!UGTabCacheValid(@"<?xml version=\"1.0\"?>\n<results/>\n"), @"cache: another route's page is refused");
        UG_CHECK(UGTabCacheEntryFresh(@{ @"at": @(now) }, now), @"cache: what was just read is fresh");
        UG_CHECK(!UGTabCacheEntryFresh(@{ @"at": @(now - 8 * 24 * 60 * 60) }, now), @"cache: a week old is read again");
        UG_CHECK(UGTabCacheEntryKept(@{ @"at": @(now - 8 * 24 * 60 * 60) }, now), @"cache: a week old is kept for offline");
        UG_CHECK(!UGTabCacheEntryKept(@{ @"at": @(now - 61 * 24 * 60 * 60) }, now), @"cache: two months old goes");
        UG_CHECK([UGTabCachePath(@"/tmp", @"1001") isEqualToString:@"/tmp/1001.plist"], @"cache: a tab's file");
        UG_CHECK([UGTabCachePath(@"/tmp", @"../1001") isEqualToString:@"/tmp/1001.plist"], @"cache: an odd id stays in its folder");
        UG_CHECK(UGTabCachePath(@"/tmp", @"") == nil, @"cache: no id, no file");
        if (UGIsPad()) {
            UITabBarController *tbc = UGTabBarController();
            CGFloat rail = UGPadRail();
            if (tbc) UG_CHECK(rail > 0 ? tbc.tabBar.hidden : !tbc.tabBar.hidden,
                              @"shell: the rail replaces the tab bar");
            UIViewController *vc = UGVisibleScreen();
            if (vc && vc.isViewLoaded && vc.view.superview)
                UG_CHECK(vc.view.frame.size.width <= vc.view.superview.bounds.size.width + 0.5,
                         @"shell: a screen fits what is left of the width");
        }
#undef UG_CHECK
        return [NSString stringWithFormat:@"%lu ok, %lu failed: %@", (unsigned long)(out.count - failed),
                                          (unsigned long)failed, [out componentsJoinedByString:@" | "]];
    }
    if ([cmd isEqualToString:@"cache"]) {
        // cache | cache prune: what is kept on the device, and its size.
        if ([arg isEqualToString:@"prune"]) {
            UGTabCachePrune();
            UGPackCachePrune();
            return @"pruned";
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        NSUInteger tabs = [[fm contentsOfDirectoryAtPath:UGDocPath(@"ug-revival-tabs") error:NULL] count];
        NSUInteger packs = [[fm contentsOfDirectoryAtPath:UGDocPath(@"ug-revival-packs") error:NULL] count];
        NSUInteger search = [[fm contentsOfDirectoryAtPath:UGDocPath(@"ug-revival-search") error:NULL] count];
        return [NSString stringWithFormat:@"tabs=%lu packs=%lu searches=%lu", (unsigned long)tabs,
                                          (unsigned long)packs, (unsigned long)search];
    }
    if ([cmd isEqualToString:@"stress"]) {
        // stress [N]: N tab pages asked for at once, for the first tab in the
        // Top 100 cache. The fetch queue takes them one at a time, so this
        // checks that concurrent requests are serialised and all answered.
        NSString *top = [NSString stringWithContentsOfFile:UGDocPath(@"ug-revival-top.xml")
                                                  encoding:NSUTF8StringEncoding error:NULL];
        NSRegularExpression *ids = [NSRegularExpression regularExpressionWithPattern:@"tab\\.php\\?id=(\\d+)"
                                                                             options:0 error:NULL];
        NSTextCheckingResult *hit = top ? [ids firstMatchInString:top options:0
                                                           range:NSMakeRange(0, top.length)] : nil;
        if (!hit) return @"no tab id: open the Top 100 first";
        NSString *tid = [top substringWithRange:[hit rangeAtIndex:1]];
        NSUInteger n = arg.length ? (NSUInteger)MAX(1, MIN(50, [arg integerValue])) : 5;
        __block int32_t good = 0, bad = 0;
        NSDate *start = [NSDate date];
        dispatch_apply(n, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t i) {
            NSInteger st = 0;
            NSString *page = UGRouteTab(@{ @"id": tid }, &st);
            if (st == 200 && page.length) __sync_fetch_and_add(&good, 1);
            else __sync_fetch_and_add(&bad, 1);
        });
        return [NSString stringWithFormat:@"%d ok, %d failed of %lu in %.0f ms (tab %@)", (int)good, (int)bad,
                                          (unsigned long)n, -[start timeIntervalSinceNow] * 1000, tid];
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

#if UG_DEBUG
// Debug builds only: an uncaught Objective-C exception is written to the probe
// log with its reason and call stack before the app aborts. iOS 6's SDK takes
// a plain function here, not a block.
static void UGUncaughtException(NSException *e) {
    UGLog(@{ @"kind": @"exception", @"route": @"uncaught", @"name": e.name ?: @"",
             @"reason": e.reason ?: @"", @"stack": [e.callStackSymbols componentsJoinedByString:@" | "] ?: @"" });
}
#endif

%ctor {
    @autoreleasepool {
        [NSURLProtocol registerClass:[UGServeProtocol class]];
#if UG_DEBUG
        NSSetUncaughtExceptionHandler(&UGUncaughtException);
#endif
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
        // Keep what is kept on the device small: expired pages go at launch
        // (they are read on the fetch queue, so this doesn't delay the app).
        dispatch_async(UGFetchQueue(), ^{
            @autoreleasepool {
                UGTabCachePrune();
                UGPackCachePrune();
            }
        });
    }
}
