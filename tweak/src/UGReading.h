// Reading a tab: its text size, dark mode, line wrapping and reading position.
#pragma once

#import <Foundation/Foundation.h>

// The stylesheet for a tab page. size 0 keeps the app's own text size.
NSString *UGReadingCSS(NSInteger size, BOOL dark);

// The tab page with that stylesheet added, before </head> when the page has one.
NSString *UGReadingStyledHTML(NSString *html, NSInteger size, BOOL dark);
