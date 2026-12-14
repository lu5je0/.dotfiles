#import <AppKit/AppKit.h>
#import <JavaScriptCore/JavaScriptCore.h>

@interface RingView : NSView
- (instancetype)initWithButton:(NSStatusBarButton *)button rings:(NSArray *)rings width:(CGFloat)width;
- (void)showRings:(NSArray *)rings theme:(NSString *)theme animated:(BOOL)animated;
@end

@interface Dashboard : NSViewController <NSSearchFieldDelegate>
- (instancetype)initWithModel:(JSValue *)model onChange:(void (^)(BOOL save))onChange;
@property (nonatomic, readonly) BOOL pinned;
@property (nonatomic, readonly) NSString *samplingPage;
@property (nonatomic, readonly) BOOL showingSettings;
- (void)prepareToShow;
- (void)refreshDetails:(BOOL)details;
@end
