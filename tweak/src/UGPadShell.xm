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

// The app turns its own screens inside the tab bar controller's view, so that
// view's bounds are the space the user sees: the rail is a strip of it, and
// it turns with the screens. Its width is the screen's width either way.
CGFloat UGPadRail(void) {
    UITabBarController *tbc = UGTabBarController();
    if (!tbc || !tbc.isViewLoaded || !tbc.viewControllers.count) return 0;
    if (!UGIsPad() || !UGPrefBool(@"iPadSidebar", YES)) return 0;
    // The tab bar's view is the space the user sees, but long before it is
    // laid out its bounds are empty: the screen's own size answers then, so
    // the rail exists from the first layout pass.
    CGFloat width = tbc.view.bounds.size.width;
    if (width < 1) {
        CGSize screen = [UIScreen mainScreen].bounds.size;
        width = UIInterfaceOrientationIsLandscape([UIApplication sharedApplication].statusBarOrientation)
              ? MAX(screen.width, screen.height) : MIN(screen.width, screen.height);
    }
    return UGPadRailWidthFor(width);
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
    UITabBarController *tbc = UGTabBarController();
    UIView *host = tbc.isViewLoaded ? tbc.view : nil;
    if (!host) return;
    UIView *rail = [host viewWithTag:kUGRailTag];
    CGFloat w = UGPadRail();
    if (w < 1) {
        rail.hidden = YES;
        tbc.tabBar.hidden = NO;   // the app's own bar comes back
        return;
    }
    tbc.tabBar.hidden = YES;      // the rail is the navigation now
    if (!rail) {
        rail = [[UIView alloc] initWithFrame:CGRectZero];
        rail.tag = kUGRailTag;
        rail.autoresizingMask = UIViewAutoresizingFlexibleHeight;
        // iOS 6 bar look: a dark top-to-bottom gradient, drawn as the rail's
        // own layer so it shows through the buttons.
        CAGradientLayer *grad = [CAGradientLayer layer];
        grad.colors = @[ (id)[UIColor colorWithWhite:0.20 alpha:1].CGColor,
                         (id)[UIColor colorWithWhite:0.10 alpha:1].CGColor ];
        grad.name = @"UGRailGradient";
        [rail.layer insertSublayer:grad atIndex:0];
        [host addSubview:rail];
    }
    rail.hidden = NO;
    CGFloat h = host.bounds.size.height;
    rail.frame = CGRectMake(0, 0, w, h);
    for (CALayer *l in rail.layer.sublayers)
        if ([l.name isEqualToString:@"UGRailGradient"]) l.frame = rail.bounds;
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
        BOOL selected = i == (NSUInteger)tbc.selectedIndex;
        // The app's own selection look: its blue, with a light top edge like
        // the iOS 6 selected bar item.
        b.backgroundColor = selected ? [UIColor colorWithRed:0.18 green:0.42 blue:0.78 alpha:1]
                                     : [UIColor clearColor];
        if (selected) {
            UIView *edge = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 1)];
            edge.backgroundColor = [UIColor colorWithWhite:1 alpha:0.35];
            edge.userInteractionEnabled = NO;
            [b addSubview:edge];
        }
        b.adjustsImageWhenHighlighted = NO;
        // The bar's artwork is the icon, drawn at its own proportion and
        // centred over the title, which is always there so the rail reads
        // without the icon. Insets keep the pair in the button's height.
        if (item.image) {
            [b setImage:item.image forState:UIControlStateNormal];
            [b setImage:item.image forState:UIControlStateHighlighted];
            CGFloat iconBox = MIN(30, itemH * 0.45);
            CGFloat scale = iconBox / MAX(item.image.size.width, item.image.size.height);
            CGFloat iw = item.image.size.width * scale, ih = item.image.size.height * scale;
            CGFloat top = (itemH * 0.5 - iconBox) / 2 + (iconBox - ih) / 2 + 2;
            b.imageEdgeInsets = UIEdgeInsetsMake(top, (w - iw) / 2, itemH - top - ih, (w - iw) / 2);
        }
        NSString *title = item.title;
        if (title.length) {
            [b setTitle:title forState:UIControlStateNormal];
            [b setTitle:title forState:UIControlStateHighlighted];
            b.titleLabel.font = [UIFont boldSystemFontOfSize:w < 80 ? 10 : 11];
            b.titleLabel.numberOfLines = 1;
            b.titleLabel.adjustsFontSizeToFitWidth = YES;
            b.titleLabel.minimumFontSize = 8;
            b.titleLabel.textAlignment = NSTextAlignmentCenter;
            b.titleLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.6];
            b.titleLabel.shadowOffset = CGSizeMake(0, -1);
            [b setTitleColor:selected ? [UIColor whiteColor] : [UIColor colorWithWhite:0.78 alpha:1]
                    forState:UIControlStateNormal];
            [b setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
            b.titleEdgeInsets = UIEdgeInsetsMake(itemH * 0.55, -w * 0.5, 0, 0);
        }
        b.showsTouchWhenHighlighted = NO;
        [b addTarget:[UGRailLink class] action:@selector(select:) forControlEvents:UIControlEventTouchUpInside];
        [rail addSubview:b];
        // A thin dark line under each item, like the bar's separators.
        UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(6, 8 + (i + 1) * itemH - 1, w - 12, 1)];
        sep.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
        [rail addSubview:sep];
    }
    gUGShellBuilding = NO;
    [host bringSubviewToFront:rail];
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
    // Only a list: the search results, the Top 100, the favorites. A home
    // screen or a tool screen is left full width.
    if (![prev isKindOfClass:[UITableViewController class]] || !prev.isViewLoaded) return nil;
    return prev;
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

// The tab bar's view is placed once the app is up: the rail is built then if
// it was asked for before that view had a size to work with.
%hook UILayoutContainerView
- (void)setFrame:(CGRect)frame {
    %orig;
    UIView *rail = [((UIView *)self) viewWithTag:kUGRailTag];
    if (!rail || rail.hidden) UGPadShellSyncRail();
}
%end

// The tab bar controller's screens sit in one view of the tab bar's own view:
// it gives the rail its strip, in the same turned space, so every screen lays
// itself out in what is left. Nothing else about it changes.
@interface UITransitionView : UIView
@end

%hook UITransitionView
- (void)setFrame:(CGRect)frame {
    UIView *host = ((UIView *)self).superview;
    CGFloat rail = host ? UGPadRail() : 0;
    if (rail >= 1 && frame.origin.x <= 0.5 && frame.size.width >= host.bounds.size.width - 0.5) {
        // The tab bar is hidden while the rail is on: its strip goes to the
        // screens too, so a tab is read the full height of the screen.
        frame = CGRectMake(rail, 0, frame.size.width - rail, MAX(frame.size.height, host.bounds.size.height));
    }
    %orig(frame);
}
%end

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
