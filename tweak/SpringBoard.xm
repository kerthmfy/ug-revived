// UGRevivalSB: loaded into SpringBoard only (see UGRevivalSB.plist).
//
// Ultimate Guitar Tabs 2.1.0 declares itself iPhone-only (UIDeviceFamily 1),
// so on an iPad SpringBoard launches it "classic": a 320x480 window scaled up.
// UG Revived has a native iPad layout, so on iPad hardware SpringBoard is told
// the app is not classic. The app side (src/UGCompatibility.xm) then reports
// the iPad idiom.
// Nothing else in SpringBoard is touched, and on iPhones (where "classic"
// means the 3.5-inch letterbox on a 4-inch screen) nothing changes.

static NSString *const kUGBundleID = @"com.ultimateguitar.tabs100";

@interface SBApplication : NSObject
- (NSString *)bundleIdentifier;
@end

%hook SBApplication
- (BOOL)isClassic {
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad &&
        [[self bundleIdentifier] isEqualToString:kUGBundleID])
        return NO;
    return %orig;
}
%end
