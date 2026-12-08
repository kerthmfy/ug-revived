// Favorites: the search bar of each list, and an alphabetical order.
//
// The lists (Songs, Bands, PlayLists) are the app's own table controllers.
// The app restores a saved scroll position when a list is opened, which hides
// the search bar; the same happens after switching lists. The sort works on the
// list's own rows, so a row and its tab never come apart, and a list whose
// items have no name is left alone.
#import "UGCommon.h"
#include <string.h>

static const void *kUGFavSortedKey = &kUGFavSortedKey;   // sorted in this appearance
static const void *kUGFavSearchKey = &kUGFavSearchKey;   // the search text of this list

void UGRevealFavSearch(UITableViewController *list) {
    if (![list isKindOfClass:[UITableViewController class]] || !list.isViewLoaded) return;
    UITableView *t = list.tableView;
    CGFloat h = t.tableHeaderView.bounds.size.height;
    if (t.isEditing || h <= 0) return;   // edit mode hides it on purpose
    if (t.contentOffset.y > 0 && t.contentOffset.y <= h + 0.5)
        t.contentOffset = CGPointMake(t.contentOffset.x, 0);
}

// The name a favorites row is sorted by: the app keeps its rows as
// dictionaries (or small objects) with one of these keys.
static NSString *UGFavNameOf(id item) {
    for (NSString *key in @[ @"name", @"title", @"song_name", @"artist_name", @"band_name" ]) {
        id v = nil;
        @try {
            if ([item isKindOfClass:[NSDictionary class]]) v = ((NSDictionary *)item)[key];
            else if ([item respondsToSelector:NSSelectorFromString(key)])
                v = ((id (*)(id, SEL))objc_msgSend)(item, NSSelectorFromString(key));
        } @catch (__unused id e) { v = nil; }
        if ([v isKindOfClass:[NSString class]] && [v length]) return v;
    }
    return nil;
}

// The mutable array of rows on the controller, when every row has a name to
// sort by. Other arrays (tools, sections) are never touched.
static NSMutableArray *UGFavRows(id controller) {
    for (Class c = [controller class]; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(c, &count);
        NSMutableArray *found = nil;
        for (unsigned int i = 0; i < count && !found; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0] != '@' || strchr(type, '?')) continue;   // objects, never blocks
            id v = nil;
            @try { v = object_getIvar(controller, ivars[i]); } @catch (__unused id e) { v = nil; }
            if (![v isKindOfClass:[NSMutableArray class]] || [(NSArray *)v count] < 2) continue;
            BOOL named = YES;
            for (id item in v) {
                if (!UGFavNameOf(item)) { named = NO; break; }
            }
            if (named) found = v;
        }
        free(ivars);
        if (found) return found;
    }
    return nil;
}

static void UGSortFavList(UITableViewController *list) {
    if (![list isKindOfClass:[UITableViewController class]] || !list.isViewLoaded) return;
    if (objc_getAssociatedObject(list, kUGFavSortedKey)) return;
    // A search filters the rows and keeps its own order; the list is sorted
    // again once the search is cleared and the list is opened.
    if ([objc_getAssociatedObject(list, kUGFavSearchKey) length]) return;
    objc_setAssociatedObject(list, kUGFavSortedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray *rows = UGFavRows(list);
    if (!rows) return;
    [rows sortUsingComparator:^NSComparisonResult(id a, id b) {
        return [UGFavNameOf(a) localizedCaseInsensitiveCompare:UGFavNameOf(b)];
    }];
    [list.tableView reloadData];
}

// The rows are filled from the app's database after the list appears, so the
// sort runs a moment later, and a list already sorted is left as it is.
static void UGArrangeFavList(UITableViewController *list) {
    if (!UGPrefBool(@"FavoritesSort", YES)) return;
    __weak UITableViewController *weakList = list;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (weakList) UGSortFavList(weakList);
    });
}

static void UGFavDidAppear(UITableViewController *list) {
    UGRevealFavSearch(list);
    UGArrangeFavList(list);
}

static void UGFavDidSearch(UITableViewController *list, id text) {
    NSString *search = [text isKindOfClass:[NSString class]] ? text : @"";
    objc_setAssociatedObject(list, kUGFavSearchKey, search.length ? search : nil,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    UGRevealFavSearch(list);
}

%hook COREFavoritesBands
- (void)hideSearchField {}
- (void)offsetTable {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)setSearchText:(id)text andScrollPos:(int)pos {
    %orig;
    UGFavDidSearch((UITableViewController *)self, text);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGFavDidAppear((UITableViewController *)self);
}
%end

%hook COREFavoritesSongs
- (void)hideSearchField {}
- (void)offsetTable {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)setSearchText:(id)text andScrollPos:(int)pos {
    %orig;
    UGFavDidSearch((UITableViewController *)self, text);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGFavDidAppear((UITableViewController *)self);
}
%end

%hook COREFavoritesPlayLists
- (void)hideSearchField {}
- (void)offsetTable {
    %orig;
    UGRevealFavSearch((UITableViewController *)self);
}
- (void)setSearchText:(id)text andScrollPos:(int)pos {
    %orig;
    UGFavDidSearch((UITableViewController *)self, text);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UGFavDidAppear((UITableViewController *)self);
}
%end
