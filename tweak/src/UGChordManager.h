// Chord diagrams from a tab's applicature, and transpose answered from the open tab's own shapes.
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NSArray *UGChordVariations(NSDictionary *applicature);
NSString *UGChordsXML(NSDictionary *applicature);
void UGRememberTabChords(NSArray *vars);
NSString *UGRouteApplicatures(NSDictionary *q);
