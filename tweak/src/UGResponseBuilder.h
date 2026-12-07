// XML and text helpers, query parsing, and the small routes: news, account, favorites, votes, news images.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NSString *UGAppType(NSString *ugType);
NSString *UGCDATASafe(NSString *s);
NSString *UGDate(id unix);
NSString *UGDecodeEntities(NSString *s);
NSString *UGEmptyResults(void);
NSString *UGHTMLEscape(NSString *s);
NSDictionary *UGQuery(NSURL *url);
NSString *UGRating(id r);
NSString *UGRouteFavorites(NSString *method, NSInteger *status);
NSString *UGRouteNews(NSInteger *status);
NSData *UGRouteNewsImage(NSURL *url, NSInteger *status);
NSString *UGRouteUser(NSInteger *status);
NSString *UGRouteVote(NSDictionary *q, NSInteger *status);
NSString *UGStr(id v);
NSString *UGURLEncode(NSString *s);
NSString *UGXMLAttr(id v);
NSString *UGXMLClean(NSString *s);
