// Favorites: the search bar of each list, and an alphabetical order.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// Scrolls a favorites list back to its search bar when the app restored a
// saved scroll position that hid it.
void UGRevealFavSearch(UITableViewController *list);
