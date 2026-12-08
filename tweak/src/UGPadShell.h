// iPad shell: a navigation rail down the left side, and the list a tab was
// opened from beside the tab itself.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// The rail's width for an app view of this width, and the panel's; 0 when
// there is no room for it (iPhone widths, a very narrow slide-over).
CGFloat UGPadRailWidthFor(CGFloat width);
CGFloat UGPadPanelWidthFor(CGFloat width);

// The rail's width now: 0 when it is off (iPhone, or switched off in Settings).
CGFloat UGPadRail(void);

// Draws the rail and its selection again: after a tab change or a rotation.
void UGPadShellSyncRail(void);

// Fits a tab's screen: beside the rail, and beside the list it was opened
// from when there is room for both. Called once the screen itself is fitted.
void UGPadShellFitTab(UIViewController *tab);

// Gives the borrowed list back to the app: the tab is closing.
void UGPadShellReleaseTab(UIViewController *tab);

// After a rotation: the rail, the tab and the panel for the new size.
void UGPadShellRelayout(void);
