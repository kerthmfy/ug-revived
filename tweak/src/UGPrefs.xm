// Settings from Settings > UG Revived, and the tweak's own small data files.
//
// Settings writes the domain's plist through cfprefsd, so it is asked for the
// value first; the file is read too, since an app's sandbox can still see it,
// and then the app's own defaults.
#import "UGCommon.h"

static NSString *const kUGPrefsDomain = @"dev.kerthmfy.ugrevived";
static NSString *const kUGPrefsFile = @"/var/mobile/Library/Preferences/dev.kerthmfy.ugrevived.plist";

static id UGPrefValue(NSString *key) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)kUGPrefsDomain);
    if (value) return CFBridgingRelease(value);

    static NSDictionary *file;
    static NSDate *stamp;
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    @synchronized (lock) {
        NSDate *modified = [[NSFileManager defaultManager] attributesOfItemAtPath:kUGPrefsFile
                                                                            error:NULL][NSFileModificationDate];
        if (!file || ![modified isEqualToDate:stamp]) {
            NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kUGPrefsFile];
            file = [d isKindOfClass:[NSDictionary class]] ? d : @{};
            stamp = modified;
        }
        id v = file[key];
        if (v) return v;
    }
    return [[NSUserDefaults standardUserDefaults] objectForKey:key];
}

BOOL UGPrefBool(NSString *key, BOOL fallback) {
    id v = key.length ? UGPrefValue(key) : nil;
    return [v isKindOfClass:[NSNumber class]] ? [v boolValue] : fallback;
}

NSInteger UGPrefInt(NSString *key, NSInteger fallback) {
    id v = key.length ? UGPrefValue(key) : nil;
    return [v isKindOfClass:[NSNumber class]] ? [v integerValue] : fallback;
}

NSDictionary *UGDataLoad(NSString *name) {
    if (!name.length) return @{};
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:UGDocPath(name)];
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

BOOL UGDataSave(NSDictionary *data, NSString *name) {
    if (!name.length || ![data isKindOfClass:[NSDictionary class]]) return NO;
    return [data writeToFile:UGDocPath(name) atomically:YES];
}

NSString *UGDataHash(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return nil;
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned long long h = 14695981039346656037ULL;   // FNV-1a, 64-bit
    const unsigned char *p = (const unsigned char *)bytes.bytes;
    for (NSUInteger i = 0; i < bytes.length; i++) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%016llx", h];
}
