// The tab route, tab packs and their background warming.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NSString *UGRoutePacks(NSDictionary *q, NSInteger *status);
void UGPackCachePrune(void);
NSString *UGRouteTab(NSDictionary *q, NSInteger *status);
dispatch_queue_t UGWarmQueue(void);
