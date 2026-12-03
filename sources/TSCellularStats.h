//
//  TSCellularStats.h
//  TrollSpeed
//
//  Cellular traffic accounting (daily / monthly) + quota enforcement.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *TSFormattedBytes(uint64_t bytes);

@interface TSCellularStats : NSObject

+ (instancetype)sharedInstance;

/// Start the 1-second sampling timer. Call only inside the HUD process.
- (void)start;
- (void)stop;

/// Reload accumulators from disk (after an external reset from the app).
- (void)reloadFromDisk;

@property (nonatomic, readonly) uint64_t todayBytes;
@property (nonatomic, readonly) uint64_t monthBytes;
@property (nonatomic, readonly) BOOL quotaTriggered;

@end

NS_ASSUME_NONNULL_END