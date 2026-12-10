// Screen layout: the iPad layout of every screen, plus the iPhone home and search placements.
#import "UGCommon.h"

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

void UGFitRootToStatusBar(void) {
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

void UGLayoutOneTool(UIView *appView) {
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
void UGDumpView(UIView *v, NSUInteger depth, NSUInteger maxDepth, NSMutableArray *out) {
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

__attribute__((unused)) void UGDumpWindow(NSString *why) {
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

// iPad: the app puts the suggestions above the field, right under the status
// bar, and two suggestions tall. They are placed under the field instead, over
// the home's tiles, down to the 49 pt tab bar. Only a list the app has filled
// is placed: an empty one is left where the app put it (and hidden). Every
// move happens once the app's own call has returned: moving these views inside
// it raised an exception on an iPad 2 when a search was closed.
static void UGPlacePadHints(UIView *hints) {
    UIView *root = hints.superview;
    UITextField *tf = root ? UGFirstTextField(root) : nil;
    UITableView *list = [hints isKindOfClass:[UITableView class]] ? (UITableView *)hints : nil;
    if (!tf || !list) return;
    CGFloat content = list.contentSize.height;
    if (content <= 0) return;                     // nothing to show yet
    CGRect tfr = [tf convertRect:tf.bounds toView:root];
    CGFloat top = CGRectGetMaxY(tfr) + 4;
    CGFloat room = MAX(0, root.bounds.size.height - 49 - 4 - top);   // to the tab bar
    CGFloat h = MIN(content, room);
    if (h <= 0) return;
    hints.frame = CGRectMake(tfr.origin.x, top, tfr.size.width, h);
    [root bringSubviewToFront:hints];             // the home's tiles come after it
    list.contentOffset = CGPointZero;

    // The little scroll arrows follow the list, and the shadow strip under it.
    NSMutableArray *arrows = [NSMutableArray array];
    for (UIView *v in root.subviews) {
        if (![v isKindOfClass:[UIImageView class]]) continue;
        CGSize sz = v.frame.size;
        if (sz.width == 12 && sz.height == 8) { [arrows addObject:v]; continue; }
        if (v.frame.origin.x == tfr.origin.x && sz.width == tfr.size.width)
            v.frame = CGRectMake(tfr.origin.x, top + h, tfr.size.width, sz.height);
    }
    [arrows sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return a.frame.origin.y <= b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
    }];
    CGFloat ax = floor(CGRectGetMidX(tfr) - 6);
    if (arrows.count > 0) [arrows[0] setFrame:CGRectMake(ax, top + 2, 12, 8)];
    if (arrows.count > 1) [arrows[1] setFrame:CGRectMake(ax, top + h - 10, 12, 8)];
}

@interface Hints : UITableView
- (NSArray *)tipsArray;
@end

%hook Hints
// The app fills the list (and shows it) on every new set of suggestions: it
// gets its place under the field once that has happened.
- (void)reloadData {
    %orig;
    if (!UGIsPad()) return;
    __weak UIView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *hints = weakSelf;
        if (hints.superview) UGPlacePadHints(hints);
    });
}
// The app asks for a row after it has emptied its list while a search is
// closed (when leaving its results, or on SEARCH): the row it no longer has
// used to raise an exception and close the app. It gets a plain cell instead.
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSArray *tips = [self tipsArray];
    BOOL has = [tips isKindOfClass:[NSArray class]] && indexPath.section == 0 &&
               indexPath.row < (NSInteger)tips.count;
    if (has) return %orig;
    return [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
}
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

// iPhone search: the keyboard leaves almost no room under the field, so the
// suggestions open upwards instead, from the top of the screen down to the
// field. On iPad they go under the field: see UGPlacePadHints.
UIViewController *UGVisibleScreen(void);

// The suggestions, placed once the app has reloaded the list: when the list is
// placed it may not have been reloaded yet and have no height of its own.
static void UGPlaceHints(UIViewController *vc) {
    if (!vc.isViewLoaded) return;
    UIView *root = vc.view;
    UIView *hints = MSHookIvar<UIView *>(vc, "hintsTable");
    UIView *form = MSHookIvar<UIView *>(vc, "search");
    UITextField *tf = form ? MSHookIvar<UITextField *>(form, "searchTextField") : nil;
    if (!hints || !tf || hints.superview != root) return;

    if (UGIsPad()) {
        // iPad: under the field, once the app's own call has returned.
        __weak UIView *weakPadHints = hints;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *h = weakPadHints;
            if (h.superview) UGPlacePadHints(h);
        });
        return;
    }

    CGRect tfr = [tf convertRect:tf.bounds toView:root];
    UITableView *list = [hints isKindOfClass:[UITableView class]] ? (UITableView *)hints : nil;
    // No height yet: the whole room is used, and the list shows what fits.
    CGFloat wanted = MAX(hints.frame.size.height, list.contentSize.height);
    // The keyboard leaves almost no room under the field, so the suggestions
    // open upwards instead: from the top of the screen down to the field,
    // clear of the keyboard and the field's own text.
    CGFloat room = MAX(0, CGRectGetMinY(tfr) - 4);
    CGFloat h = MAX(0, wanted > 0 ? MIN(wanted, room) : room);
    CGFloat top = MAX(0, CGRectGetMinY(tfr) - 4 - h);
    hints.frame = CGRectMake(tfr.origin.x, top, tfr.size.width, h);
    list.contentOffset = CGPointZero;
    // Once the app's own call has returned, the list is shown where it was
    // just placed: the app leaves it faded out, and it scrolls the list to its
    // end after a rotation. Both are done here, not inside the app's call,
    // where changing its views raised an exception.
    __weak UITableView *weakList = list;
    __weak UIView *weakRoot = root;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *l = weakList;
        UIView *r = weakRoot;
        if (!l || !r || l.superview != r) return;
        if (l.contentSize.height > 0) {
            l.hidden = NO;
            l.alpha = 1;
            [r bringSubviewToFront:l];   // the home's buttons are added after it
        }
        l.contentOffset = CGPointZero;
    });

    NSMutableArray *arrows = [NSMutableArray array];
    for (UIView *v in root.subviews) {
        if (![v isKindOfClass:[UIImageView class]]) continue;
        CGSize sz = v.frame.size;
        if (sz.width == 12 && sz.height == 8) { [arrows addObject:v]; continue; }
        if ((sz.width == 320 || sz.width == 480) || (v.frame.origin.x == tfr.origin.x && sz.width == tfr.size.width))
            v.frame = CGRectMake(tfr.origin.x, top + h, tfr.size.width, sz.height);   // shadow strip
    }
    [arrows sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return a.frame.origin.y <= b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
    }];
    CGFloat ax = floor(CGRectGetMidX(tfr) - 6);
    if (arrows.count > 0) [arrows[0] setFrame:CGRectMake(ax, top + 2, 12, 8)];
    if (arrows.count > 1) [arrows[1] setFrame:CGRectMake(ax, top + h - 10, 12, 8)];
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
        UGPlaceHints(self);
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
    else if (!UGIsPad()) { UGTightenPhoneHome(self); UGHomeExtras(self); UGPlaceHints(self); }
}
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (UGIsPad()) [self fixUIAfrerRotation:UIInterfaceOrientationLandscapeLeft];
    else { MSHookIvar<UIView *>(self, "nowPlayingButton").hidden = YES; UGTightenPhoneHome(self); UGHomeExtras(self); UGPlaceHints(self); }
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
    UGPadShellFitTab(tab);   // the rail, and the list beside the tab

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

UITabBarController *UGTabBarController(void) {
    for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews)
        if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")])
            return MSHookIvar<UITabBarController *>(v, "tabBarController");
    return nil;
}

// The visible app screen: selected tab, then the top of its navigation stack.
UIViewController *UGVisibleScreen(void) {
    UIViewController *vc = UGTabBarController().selectedViewController;
    if ([vc isKindOfClass:[UINavigationController class]]) vc = [(UINavigationController *)vc topViewController];
    return vc;
}

// Rotation callbacks don't reach the screens inside the tab bar's navigation
// stacks (the app adds its views to the window by hand), so the orientation
// notification drives the refit instead.
void UGFitAfterRotation(void) {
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
    // The rail's strip, the tab and the panel are sized for the new screen.
    UGPadShellRelayout();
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
    UGFitTab(self);   // the drawer stays closed while reading
}
%end
