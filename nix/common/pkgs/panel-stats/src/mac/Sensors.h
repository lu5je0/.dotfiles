#import <Foundation/Foundation.h>

@interface PanelSensors : NSObject
- (void)sampleInto:(NSMutableDictionary *)result cpu:(BOOL)cpu gpu:(BOOL)gpu fan:(BOOL)fan details:(BOOL)details;
@end
