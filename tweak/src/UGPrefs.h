// Settings from Settings > UG Revived, and the tweak's own small data files.
#pragma once

#import <Foundation/Foundation.h>

// A setting, or fallback when it was never set.
BOOL UGPrefBool(NSString *key, BOOL fallback);
NSInteger UGPrefInt(NSString *key, NSInteger fallback);

// A data file in the app's Documents, read as a dictionary and written back
// atomically. Absent or damaged files read as empty.
NSDictionary *UGDataLoad(NSString *name);
BOOL UGDataSave(NSDictionary *data, NSString *name);

// A stable 16-digit key for a string, so a page can be recognised again.
NSString *UGDataHash(NSString *text);
