// Documents paths, the debug log and the id-to-URL map that tab and artist links use.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NSString *UGDocPath(NSString *name);
void UGLog(NSDictionary *entry);
void UGRememberURLs(NSArray *items);
NSString *UGURLForKey(NSString *key);
NSObject *UGURLLock(void);
NSMutableDictionary *UGURLMap(void);

// A tab page kept on the device: its XML, its chord variations, UG's type (for
// offline search) and when it was fetched. Pages stay fresh for a week and are
// kept for two months, so a tab opens again with no network at all.
BOOL UGTabCacheValid(NSString *xml);
BOOL UGTabCacheEntryFresh(NSDictionary *entry, NSTimeInterval now);
BOOL UGTabCacheEntryKept(NSDictionary *entry, NSTimeInterval now);
NSString *UGTabCachePath(NSString *dir, NSString *tid);
NSDictionary *UGTabCacheRead(NSString *tid, BOOL *fresh);
BOOL UGTabCacheWrite(NSString *tid, NSString *xml, NSArray *chords, NSString *type);
NSArray *UGTabCacheMatches(NSString *query, NSUInteger limit);
void UGTabCachePrune(void);
