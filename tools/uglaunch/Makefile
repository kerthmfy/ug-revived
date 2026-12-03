TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

THEOS ?= $(HOME)/theos
include $(THEOS)/makefiles/common.mk

TOOL_NAME = uglaunch
uglaunch_FILES = main.c
uglaunch_FRAMEWORKS = CoreFoundation
# -marm: see tweak/Makefile (iOS 6 dyld + Thumb-2 init pointers).
uglaunch_CFLAGS = -marm
uglaunch_CODESIGN_FLAGS = -Sent.plist

include $(THEOS_MAKE_PATH)/tool.mk
