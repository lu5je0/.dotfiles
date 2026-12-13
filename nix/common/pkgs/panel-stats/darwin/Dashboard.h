#import <AppKit/AppKit.h>
#import <JavaScriptCore/JavaScriptCore.h>

NSImage *RingImage(NSArray *rings, CGFloat width, NSString *theme);

@interface Dashboard : NSViewController <NSTextFieldDelegate>
- (instancetype)initWithModel:(JSValue *)model onChange:(void (^)(BOOL save))onChange;
@property (nonatomic, readonly) BOOL pinned;
@property (nonatomic, readonly) BOOL showingSettings;
- (void)prepareToShow;
- (void)refresh;
@end
