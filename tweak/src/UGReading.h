// Reading a tab: its text size, dark mode, line wrapping and reading position.
#pragma once

#import <Foundation/Foundation.h>

// The stylesheet for a tab page. size 0 keeps the app's own text size, and
// maxWidth 0 the app's own width (a wide screen keeps a readable column).
NSString *UGReadingCSS(NSInteger size, BOOL dark, CGFloat maxWidth);

// The tab page with that stylesheet added, before </head> when the page has one.
NSString *UGReadingStyledHTML(NSString *html, NSInteger size, BOOL dark, CGFloat maxWidth);
