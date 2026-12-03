// Settings > UG Revived. There is nothing to configure: the page thanks the
// user, shows the UG Revived logo and credits the author.

#import <UIKit/UIKit.h>

// The private Preferences.framework, declared by hand: the vendored headers
// use syntax the iOS 6.1 SDK's compiler setup rejects. Only what this page uses.
@interface PSSpecifier : NSObject
+ (id)emptyGroupSpecifier;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

@interface PSListController : UIViewController <UITableViewDelegate, UITableViewDataSource> {
    NSMutableArray *_specifiers;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section;
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section;
@end

@interface UGRevivedListController : PSListController
@end

@implementation UGRevivedListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        PSSpecifier *group = [PSSpecifier emptyGroupSpecifier];
        [group setProperty:@"made with ♥ by kerthmfy" forKey:@"footerText"];
        [group setProperty:@1 forKey:@"footerAlignment"];   // centered
        _specifiers = [@[ group ] mutableCopy];
    }
    return _specifiers;
}

// The logo and thank-you note sit in the first section's header.
- (UIView *)headerView {
    CGFloat W = self.view.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, 260)];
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

    UILabel *thanks = [self labelWithFrame:CGRectMake(20, 204, W - 40, 50) font:[UIFont systemFontOfSize:15]];
    thanks.numberOfLines = 0;
    thanks.text = @"Thank you for using UG Revived! There is nothing to set up: open Ultimate Guitar Tabs and play.";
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
    return section == 0 ? 260 : [super tableView:tableView heightForHeaderInSection:section];
}

@end
