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
