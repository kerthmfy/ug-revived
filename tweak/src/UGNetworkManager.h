// The fetch queue, the HTTP lock and the synchronous fetch of Ultimate Guitar pages, with their embedded JSON.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NSData *UGFetch(NSString *urlString, NSInteger *statusOut);
dispatch_queue_t UGFetchQueue(void);
id UGJSONPath(id root, NSString *path);
NSDictionary *UGPageData(NSData *html);
