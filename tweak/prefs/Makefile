TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

include $(THEOS)/makefiles/common.mk

# Settings > UG Revived: nothing to configure, just a thank-you page.
BUNDLE_NAME = UGRevivedPrefs
UGRevivedPrefs_FILES = UGRevivedListController.m
UGRevivedPrefs_INSTALL_PATH = /Library/PreferenceBundles
UGRevivedPrefs_FRAMEWORKS = UIKit
UGRevivedPrefs_PRIVATE_FRAMEWORKS = Preferences
UGRevivedPrefs_CFLAGS = -fobjc-arc -marm -DUG_VERSION=\"$(shell sed -n 's/^Version: //p' ../control)\"

include $(THEOS_MAKE_PATH)/bundle.mk

after-all::
	ldid -S $(THEOS_OBJ_DIR)/UGRevivedPrefs.bundle/UGRevivedPrefs
	otool -l $(THEOS_OBJ_DIR)/UGRevivedPrefs.bundle/UGRevivedPrefs | grep -q LC_CODE_SIGNATURE
