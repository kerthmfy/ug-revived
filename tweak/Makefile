TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

THEOS ?= $(HOME)/theos
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = UGRevival UGRevivalSB
UGRevival_FILES = Tweak.xm \
    src/UGCacheManager.xm \
    src/UGNetworkManager.xm \
    src/UGResponseBuilder.xm \
    src/UGChordManager.xm \
    src/UGTabHandler.xm \
    src/UGSearchHandler.xm \
    src/UGCompatibility.xm \
    src/UGIPadLayout.xm \
    src/UGPrefs.xm \
    src/UGReading.xm \
    src/UGFavorites.xm \
    src/UGPadShell.xm
UGRevival_FRAMEWORKS = Foundation UIKit CoreGraphics ImageIO QuartzCore
# -marm is required. A Thumb-2 build puts even pointers in __mod_init_func,
# which iOS 6 dyld calls as ARM, and the app dies with SIGILL before main().
UGRevival_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -marm
# Test harness (debug.xm's command channel): make UGDEBUG=1. Never in a release.
ifeq ($(UGDEBUG),1)
UGRevival_CFLAGS += -DUG_DEBUG=1
endif

# SpringBoard part: lets the iPhone-only app launch in iPad mode on iPads.
UGRevivalSB_FILES = SpringBoard.xm
UGRevivalSB_FRAMEWORKS = Foundation UIKit
UGRevivalSB_CFLAGS = -fobjc-arc -marm

include $(THEOS_MAKE_PATH)/tweak.mk

# Settings > UG Revived (thank-you page).
SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

# Theos can leave the dylib unsigned; iOS 6 traps an unsigned injected dylib.
after-all::
	for d in UGRevival UGRevivalSB; do \
		ldid -S $(THEOS_OBJ_DIR)/$$d.dylib && \
		otool -l $(THEOS_OBJ_DIR)/$$d.dylib | grep -q LC_CODE_SIGNATURE || exit 1; \
	done
