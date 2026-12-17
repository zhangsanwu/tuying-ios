#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#if !TARGET_OS_SIMULATOR
NS_ASSUME_NONNULL_BEGIN

// Keep the vendor SDK behind the device-only map view.
FOUNDATION_EXPORT void TYStartMap(NSString *key);
FOUNDATION_EXPORT void TYStopMap(void);

@interface TYTrailMap : UIView
- (void)displayPaths:(NSArray<NSArray<CLLocation *> *> *)paths
               marks:(NSArray<CLLocation *> *)marks
               focus:(nullable CLLocation *)focus
               reset:(NSInteger)reset
         interactive:(BOOL)interactive
           completed:(BOOL)completed
    NS_SWIFT_NAME(display(paths:marks:focus:reset:interactive:completed:));
- (void)moveCursor:(nullable CLLocation *)focus reset:(NSInteger)reset NS_SWIFT_NAME(moveCursor(_:reset:));
@property (nonatomic, copy, nullable) void (^onMark)(NSInteger index);
- (void)detach;
@end

NS_ASSUME_NONNULL_END
#endif
