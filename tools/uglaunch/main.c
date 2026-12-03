// uglaunch: open an app by bundle id from the command line (iOS 6, root SSH).
// Needs the com.apple.springboard.launchapplications entitlement (ent.plist).
//   uglaunch com.ultimateguitar.tabs100
#include <stdio.h>
#include <dlfcn.h>
#include <CoreFoundation/CoreFoundation.h>

typedef int (*SBSLaunchFn)(CFStringRef identifier, Boolean suspended);
typedef CFStringRef (*SBSErrorFn)(int error);

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: uglaunch <bundle-id>\n"); return 2; }
    void *sbs = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    SBSLaunchFn launch = sbs ? (SBSLaunchFn)dlsym(sbs, "SBSLaunchApplicationWithIdentifier") : NULL;
    if (!launch) { fprintf(stderr, "SpringBoardServices unavailable\n"); return 3; }
    CFStringRef bid = CFStringCreateWithCString(NULL, argv[1], kCFStringEncodingUTF8);
    int err = launch(bid, false);
    CFRelease(bid);
    if (err) {
        SBSErrorFn describe = (SBSErrorFn)dlsym(sbs, "SBSApplicationLaunchingErrorString");
        char buf[256] = "";
        if (describe) CFStringGetCString(describe(err), buf, sizeof buf, kCFStringEncodingUTF8);
        fprintf(stderr, "launch failed: %d %s\n", err, buf);
        return 1;
    }
    return 0;
}
