// Settings > UG Revived: reading, search and favorites options.
//
// A value is written through cfprefsd to
// /var/mobile/Library/Preferences/dev.kerthmfy.ugrevived.plist, which the
// tweak reads (UGPrefs). The app picks a change up the next time it needs the
// value: the next tab opened, the next search.
#import <UIKit/UIKit.h>

#define UG_PREFS_DOMAIN @"dev.kerthmfy.ugrevived"

// The private Preferences.framework, declared by hand: the vendored headers
// use syntax the iOS 6.1 SDK's compiler setup rejects. Only what this page
// uses, with the framework's cell types.
typedef enum {
    PSGroupCell, PSLinkCell, PSLinkListCell, PSListItemCell, PSTitleValueCell, PSSliderCell,
    PSSwitchCell, PSStaticTextCell, PSEditTextCell, PSSegmentCell, PSGiantIconCell, PSGiantCell,
    PSSecureEditTextCell, PSButtonCell, PSEditTextViewCell, PSSpinnerCell
} PSCellType;

@interface PSSpecifier : NSObject
+ (PSSpecifier *)emptyGroupSpecifier;
+ (PSSpecifier *)preferenceSpecifierNamed:(NSString *)name target:(id)target
                                      set:(SEL)set get:(SEL)get
                                   detail:(Class)detail cell:(PSCellType)cell edit:(Class)edit;
- (void)setProperty:(id)value forKey:(NSString *)key;
- (id)propertyForKey:(NSString *)key;
@end

@interface PSListController : UIViewController <UITableViewDelegate, UITableViewDataSource> {
    NSMutableArray *_specifiers;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section;
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section;
@end

@interface PSListItemsController : PSListController
@end

@interface UGRevivedListController : PSListController
@end

static id UGSetting(NSString *key) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)UG_PREFS_DOMAIN);
    return value ? CFBridgingRelease(value) : nil;
}

static void UGSetSetting(NSString *key, id value) {
    if (!key.length) return;
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)(value ?: @0),
                             (__bridge CFStringRef)UG_PREFS_DOMAIN);
    CFPreferencesAppSynchronize((__bridge CFStringRef)UG_PREFS_DOMAIN);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)(UG_PREFS_DOMAIN ".changed"), NULL, NULL, true);
}

@implementation UGRevivedListController

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    id value = UGSetting([specifier propertyForKey:@"key"]);
    return value ?: [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    UGSetSetting([specifier propertyForKey:@"key"], value);
}

- (PSSpecifier *)switchNamed:(NSString *)name key:(NSString *)key on:(BOOL)on {
    PSSpecifier *sw = [PSSpecifier preferenceSpecifierNamed:name target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil cell:PSSwitchCell edit:nil];
    [sw setProperty:key forKey:@"key"];
    [sw setProperty:UG_PREFS_DOMAIN forKey:@"defaults"];
    [sw setProperty:@(on) forKey:@"default"];
    return sw;
}

- (PSSpecifier *)groupWithFooter:(NSString *)footer {
    PSSpecifier *group = [PSSpecifier emptyGroupSpecifier];
    [group setProperty:footer forKey:@"footerText"];
    [group setProperty:@1 forKey:@"footerAlignment"];   // centered
    return group;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *list = [NSMutableArray array];

        [list addObject:[self groupWithFooter:@"Reading a tab: its text, its screen and where you left it."]];
        PSSpecifier *font = [PSSpecifier preferenceSpecifierNamed:@"Tab font size" target:self
                                                             set:@selector(setPreferenceValue:specifier:)
                                                             get:@selector(readPreferenceValue:)
                                                          detail:[PSListItemsController class]
                                                            cell:PSLinkListCell edit:nil];
        [font setProperty:@"TabFontSize" forKey:@"key"];
        [font setProperty:UG_PREFS_DOMAIN forKey:@"defaults"];
        [font setProperty:@0 forKey:@"default"];
        [font setProperty:@[ @0, @13, @15, @18, @21 ] forKey:@"values"];
        [font setProperty:@[ @"App default", @"Small (13 pt)", @"Medium (15 pt)",
                             @"Large (18 pt)", @"Larger (21 pt)" ] forKey:@"titles"];
        [list addObject:font];
        [list addObject:[self switchNamed:@"Dark reading mode" key:@"DarkReading" on:NO]];
        [list addObject:[self switchNamed:@"Remember reading position" key:@"RememberPosition" on:YES]];
        [list addObject:[self switchNamed:@"Keep screen awake while reading" key:@"KeepAwake" on:YES]];

        [list addObject:[self groupWithFooter:@"On iPad: the app's own bottom tab bar, as on iPhone. Turn on "
                                              @"Side navigation for a rail down the left instead. The list stays "
                                              @"beside a tab in landscape."]];
        [list addObject:[self switchNamed:@"Side navigation" key:@"iPadSidebar" on:NO]];
        [list addObject:[self switchNamed:@"List beside the tab" key:@"iPadSplit" on:YES]];

        [list addObject:[self groupWithFooter:@"Recent searches are offered before a word is typed."]];
        [list addObject:[self switchNamed:@"Recent searches" key:@"RecentSearches" on:YES]];
        // Cleared on iPhone; on iPad setting the field's text after a search
        // made the app throw, so it is off there.
        [list addObject:[self switchNamed:@"Clear the last search" key:@"ClearSearch" on:NO]];
        [list addObject:[self switchNamed:@"Sort favorites by name" key:@"FavoritesSort" on:YES]];

        _specifiers = list;
    }
    return _specifiers;
}

// The logo and thank-you note sit in the first section's header.
- (UIView *)headerView {
    CGFloat W = self.view.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, 240)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    header.backgroundColor = [UIColor clearColor];

    NSString *path = [[NSBundle bundleForClass:[self class]] pathForResource:@"logo" ofType:@"png"];
    UIImageView *logo = [[UIImageView alloc] initWithImage:[UIImage imageWithContentsOfFile:path]];
    logo.frame = CGRectMake(floor((W - 120) / 2), 22, 120, 120);
    logo.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [header addSubview:logo];

    UILabel *title = [self labelWithFrame:CGRectMake(0, 150, W, 30) font:[UIFont boldSystemFontOfSize:24]];
    title.text = @"UG Revived";
    [header addSubview:title];

    UILabel *version = [self labelWithFrame:CGRectMake(0, 180, W, 18) font:[UIFont systemFontOfSize:13]];
    version.text = @"Version " UG_VERSION;
    [header addSubview:version];

    UILabel *thanks = [self labelWithFrame:CGRectMake(20, 208, W - 40, 22) font:[UIFont systemFontOfSize:15]];
    thanks.text = @"Thank you for using UG Revived!";
    [header addSubview:thanks];
    return header;
}

- (UILabel *)labelWithFrame:(CGRect)frame font:(UIFont *)font {
    UILabel *label = [[UILabel alloc] initWithFrame:frame];
    label.font = font;
    label.textAlignment = NSTextAlignmentCenter;
    label.backgroundColor = [UIColor clearColor];
    label.textColor = [UIColor colorWithRed:0.30 green:0.34 blue:0.42 alpha:1];   // iOS 6 group label color
    label.shadowColor = [UIColor whiteColor];
    label.shadowOffset = CGSizeMake(0, 1);
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    return label;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return section == 0 ? [self headerView] : [super tableView:tableView viewForHeaderInSection:section];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return section == 0 ? 240 : [super tableView:tableView heightForHeaderInSection:section];
}

@end
