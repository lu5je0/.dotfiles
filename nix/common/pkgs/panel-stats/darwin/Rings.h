#import <AppKit/AppKit.h>

@interface RingIcon : NSObject
- (instancetype)initWithButton:(NSStatusBarButton *)button width:(CGFloat)width;
- (void)showRings:(NSArray *)rings theme:(NSString *)theme animated:(BOOL)animated;
@end
