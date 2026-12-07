// Screen layout: the iPad layout of every screen, plus the iPhone home and search placements.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

void UGDumpView(UIView *v, NSUInteger depth, NSUInteger maxDepth, NSMutableArray *out);
void UGDumpWindow(NSString *why);
void UGFitAfterRotation(void);
void UGFitRootToStatusBar(void);
void UGLayoutOneTool(UIView *appView);
UITabBarController *UGTabBarController(void);
UIViewController *UGVisibleScreen(void);
