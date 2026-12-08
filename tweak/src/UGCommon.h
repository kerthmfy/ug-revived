// Shared declarations and constants of the UG Revival modules.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#include <sys/sysctl.h>
#import <substrate.h>

#import "UGCacheManager.h"
#import "UGNetworkManager.h"
#import "UGResponseBuilder.h"
#import "UGChordManager.h"
#import "UGTabHandler.h"
#import "UGSearchHandler.h"
#import "UGCompatibility.h"
#import "UGIPadLayout.h"
#import "UGFavorites.h"
#import "UGReading.h"
#import "UGPrefs.h"
#import "UGPadShell.h"

static NSString *const kHandledKey = @"UGRevivalHandled";
static NSString *const kAppTabURL = @"http://app.ultimate-guitar.com/iphone/tab.php?id=%@&app_version=2.1.0";
static const NSInteger kUGToolBoxTag = 0x5549;


