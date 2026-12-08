// iPad shell: a navigation rail down the left side, and the list the tab was
// opened from beside the tab itself.
//
// Both are drawn around the app's own screens: the tab bar's items become the
// rail (the tab bar itself hides while the rail is on), and the screen under a
// tab is moved beside it instead of being replaced. The app's controllers,
// their views and their animations are kept.
#import "UGCommon.h"

static const NSInteger kUGRailTag = 0x554C;        // 'UG'
static const NSInteger kUGPanelTag = 0x554D;
static const NSInteger kUGPanelLineTag = 0x554E;
static const NSInteger kUGRailButtonTag = 0x600;
static BOOL gUGShellBuilding;   // the rail is being rebuilt: its own subviews are no news

// Sizes come from the screen at hand, never from a model: the rail is a narrow
// strip of a wide screen, the panel a bit over a third, on any iPad size.
CGFloat UGPadRailWidthFor(CGFloat width) {
    if (width < 600) return 0;
    return MAX(64, MIN(96, round(width * 0.085)));
}

CGFloat UGPadPanelWidthFor(CGFloat width) {
    if (width < 700) return 0;
    return MAX(300, MIN(460, round(width * 0.36)));
}

static UIView *UGShellAppView(void) {
    for (UIView *v in [UIApplication sharedApplication].keyWindow.subviews)
        if ([v isKindOfClass:NSClassFromString(@"UGTABSProApplicationView")]) return v;
    return nil;
}

CGFloat UGPadRail(void) {
    UIView *app = UGShellAppView();
    UITabBarController *tbc = UGTabBarController();
    if (!app || !tbc || !tbc.viewControllers.count) return 0;
    if (!UGIsPad() || !UGPrefBool(@"iPadSidebar", YES)) return 0;
    return UGPadRailWidthFor(app.bounds.size.width);
}

// The rail's buttons are the tab bar's: same items, same selection, so a tap
// goes through the tab bar controller's own delegate.
@interface UGRailLink : NSObject
+ (void)select:(UIButton *)sender;
@end

@implementation UGRailLink
+ (void)select:(UIButton *)sender {
    UITabBarController *tbc = UGTabBarController();
    NSUInteger i = (NSUInteger)(sender.tag - kUGRailButtonTag);
    if (!tbc || i >= tbc.viewControllers.count) return;
    UIViewController *vc = tbc.viewControllers[i];
    if ([tbc.delegate respondsToSelector:@selector(tabBarController:shouldSelectViewController:)] &&
        ![tbc.delegate tabBarController:tbc shouldSelectViewController:vc]) return;
    tbc.selectedIndex = i;
    if ([tbc.delegate respondsToSelector:@selector(tabBarController:didSelectViewController:)])
        [tbc.delegate tabBarController:tbc didSelectViewController:vc];
    UGPadShellSyncRail();
}
@end

void UGPadShellSyncRail(void) {
    if (gUGShellBuilding) return;   // the adds below come from this rebuild
    UIView *app = UGShellAppView();
    UITabBarController *tbc = UGTabBarController();
    if (!app) return;
    UIView *rail = [app viewWithTag:kUGRailTag];
    CGFloat w = UGPadRail();
    if (w < 1 || !tbc) {
        rail.hidden = YES;
        tbc.tabBar.hidden = NO;   // the app's own bar comes back
        gUGShellBuilding = NO;
        return;
    }
    tbc.tabBar.hidden = YES;      // the rail is the navigation now
    if (!rail) {
        rail = [[UIView alloc] initWithFrame:CGRectZero];
        rail.tag = kUGRailTag;
        rail.backgroundColor = [UIColor colorWithWhite:0.10 alpha:1];
        rail.autoresizingMask = UIViewAutoresizingFlexibleHeight;
        [app addSubview:rail];
    }
    rail.hidden = NO;
    CGFloat h = app.bounds.size.height;
    rail.frame = CGRectMake(0, 0, w, h);
    gUGShellBuilding = YES;
    for (UIView *v in [rail.subviews copy]) [v removeFromSuperview];

    NSArray *items = tbc.tabBar.items;
    NSUInteger n = MIN(items.count, tbc.viewControllers.count);
    CGFloat itemH = MAX(56, MIN(84, floor((h - 16) / MAX(1, n))));
    for (NSUInteger i = 0; i < n; i++) {
        UITabBarItem *item = items[i];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = kUGRailButtonTag + i;
        b.frame = CGRectMake(0, 8 + i * itemH, w, itemH);
        b.backgroundColor = i == (NSUInteger)tbc.selectedIndex ? [UIColor colorWithWhite:0.26 alpha:1]
                                                               : [UIColor clearColor];
        // The bar's artwork is drawn for a light bar: the title reads better
        // on the dark rail, and the image is used when there is no title.
        NSString *title = item.title;
        if (title.length) {
            [b setTitle:title forState:UIControlStateNormal];
            b.titleLabel.font = [UIFont systemFontOfSize:w < 80 ? 10 : 11];
            b.titleLabel.numberOfLines = 2;
            b.titleLabel.textAlignment = NSTextAlignmentCenter;
            [b setTitleColor:[UIColor colorWithWhite:0.92 alpha:1] forState:UIControlStateNormal];
            [b setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
        } else if (item.image) {
            [b setImage:item.image forState:UIControlStateNormal];
        }
        [b addTarget:[UGRailLink class] action:@selector(select:) forControlEvents:UIControlEventTouchUpInside];
        [rail addSubview:b];
    }
    gUGShellBuilding = NO;
    [app bringSubviewToFront:rail];
}

// The screen a tab was opened from: the one under it in the same navigation
// stack, and only when it is a list (search results, Top 100, favorites...).
static UIViewController *UGSplitList(UIViewController *tab) {
    if (!UGPrefBool(@"iPadSplit", YES)) return nil;
    UINavigationController *nav = tab.navigationController;
    NSArray *stack = nav.viewControllers;
    NSUInteger i = [stack indexOfObjectIdenticalTo:tab];
    if (i == NSNotFound || i == 0) return nil;
    UIViewController *prev = stack[i - 1];
    if (![prev isKindOfClass:[UIViewController class]] || !prev.isViewLoaded) return nil;
    if ([prev isKindOfClass:NSClassFromString(@"Tab")]) return nil;
    for (UIView *v in prev.view.subviews)
        if ([v isKindOfClass:[UITableView class]]) return prev;
    return nil;
}

void UGPadShellReleaseTab(UIViewController *tab) {
    UIView *container = tab.isViewLoaded ? tab.view.superview : nil;
    UIView *panel = [container viewWithTag:kUGPanelTag];
    if (!panel) return;
    for (UIView *v in [panel.subviews copy])
        if (v.tag != kUGPanelLineTag) [v removeFromSuperview];   // the app gets it back
    [panel removeFromSuperview];
}

void UGPadShellFitTab(UIViewController *tab) {
    if (!UGIsPad() || ![tab isKindOfClass:[UIViewController class]] || !tab.isViewLoaded) return;
    UIView *root = tab.view, *container = root.superview;
    if (!container) return;
    CGRect b = container.bounds;

    UIViewController *list = UGSplitList(tab);
    BOOL landscape = UIInterfaceOrientationIsLandscape([UIApplication sharedApplication].statusBarOrientation);
    CGFloat panelW = (list && landscape) ? MIN(UGPadPanelWidthFor(b.size.width), b.size.width * 0.5) : 0;
    if (panelW < 200) { UGPadShellReleaseTab(tab); return; }

    UIView *panel = [container viewWithTag:kUGPanelTag];
    if (!panel) {
        panel = [[UIView alloc] initWithFrame:CGRectZero];
        panel.tag = kUGPanelTag;
        panel.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1];
        UIView *line = [[UIView alloc] initWithFrame:CGRectZero];
        line.tag = kUGPanelLineTag;
        line.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
        [panel addSubview:line];
        [container addSubview:panel];
    }
    panel.hidden = NO;
    panel.frame = CGRectMake(0, 0, panelW, b.size.height);
    UIView *line = [panel viewWithTag:kUGPanelLineTag];
    line.frame = CGRectMake(panelW - 1, 0, 1, b.size.height);

    // The list keeps its controller and its own scrolling; only its place
    // changes, and only while this tab is on screen.
    UIView *listView = list.view;
    if (listView.superview != panel) {
        listView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [panel addSubview:listView];
    }
    listView.frame = panel.bounds;

    // The tab takes the room that is left, so the app fits it there.
    root.frame = CGRectMake(panelW, 0, b.size.width - panelW, b.size.height);
}

void UGPadShellRelayout(void) {
    if (!UGIsPad()) return;
    UGPadShellSyncRail();
    UIViewController *vc = UGVisibleScreen();
    if (!vc || !vc.isViewLoaded) return;
    if ([vc isKindOfClass:NSClassFromString(@"Tab")]) UGPadShellFitTab(vc);
}

%hook UITabBarController
// A tab changed (the app's own bar is hidden, but the app still switches
// tabs itself): the rail follows.
- (void)setSelectedIndex:(NSUInteger)index {
    %orig;
    UGPadShellSyncRail();
}
- (void)setSelectedViewController:(UIViewController *)vc {
    %orig;
    UGPadShellSyncRail();
}
%end

%hook Tab
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    UGPadShellReleaseTab((UIViewController *)self);
}
%end

%hook UGTABSProApplicationView
- (void)didMoveToSuperview {
    %orig;
    UGPadShellSyncRail();
}
- (void)didAddSubview:(UIView *)subview {
    %orig;
    if (gUGShellBuilding || subview.tag == kUGRailTag) return;
    UGPadShellSyncRail();
}
%end
