TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

THEOS ?= $(HOME)/theos
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = UGRevival
UGRevival_FILES = Tweak.xm
UGRevival_FRAMEWORKS = Foundation UIKit CoreGraphics ImageIO QuartzCore
# -marm is required. A Thumb-2 build puts even pointers in __mod_init_func,
# which iOS 6 dyld calls as ARM, and the app dies with SIGILL before main().
UGRevival_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -marm
# Test harness (debug.xm's command channel): make UGDEBUG=1. Never in a release.
ifeq ($(UGDEBUG),1)
UGRevival_CFLAGS += -DUG_DEBUG=1
endif

include $(THEOS_MAKE_PATH)/tweak.mk

# Theos can leave the dylib unsigned; iOS 6 traps an unsigned injected dylib.
after-all::
	ldid -S $(THEOS_OBJ_DIR)/UGRevival.dylib
	otool -l $(THEOS_OBJ_DIR)/UGRevival.dylib | grep -q LC_CODE_SIGNATURE
