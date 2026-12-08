// Search, artist pages, Top 100 and live search suggestions.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NSString *UGRouteSearch(NSDictionary *q, NSInteger *status);
NSString *UGRouteTop(NSInteger *status);

// Recent searches: merged newest first, matched against a prefix, and kept in
// the app's Documents.
NSArray *UGRecentMerged(NSArray *list, NSString *query, NSUInteger cap);
NSArray *UGRecentMatching(NSArray *list, NSString *query, NSUInteger cap);
NSArray *UGRecentSearches(void);
void UGRecentSearchesAdd(NSString *query);
