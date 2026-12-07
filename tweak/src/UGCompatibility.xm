// Adapts the 2.1.0 app to iOS 6 and today's service: idiom, status bar, badges, purchase and Top 100 checks, removed rating bar.
#import "UGCommon.h"

// iPad only: on an iPhone the app's own layouts are already right.
BOOL UGIsPad(void) {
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

%hook UIApplication
- (void)setStatusBarHidden:(BOOL)hidden {
    %orig(NO);
}
- (void)setStatusBarHidden:(BOOL)hidden withAnimation:(UIStatusBarAnimation)animation {
    %orig(NO, animation);
}
%end

%hook UIApplication
- (void)setApplicationIconBadgeNumber:(NSInteger)n {
    %orig(0);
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
