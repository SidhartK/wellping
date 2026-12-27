#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Bridges Objective-C exceptions into Swift.
///
/// Needed because `HKHealthStore.requestAuthorization` raises an `NSException`
/// — not a Swift `Error` — when the HealthKit entitlement is missing or the
/// provisioning profile does not carry it. Swift cannot catch `NSException`, so
/// without this the app hard-crashes on launch.
///
/// That is not a hypothetical: this app is signed with a free personal team,
/// where entitlement provisioning is exactly the thing most likely to silently
/// go wrong.
@interface WPObjCException : NSObject

/// Runs `block`, converting any raised `NSException` into a thrown Swift error.
///
/// `NS_SWIFT_NAME` keeps Swift from importing this as the reserved name `try`.
+ (BOOL)runBlock:(void (^)(void))block error:(NSError **)error
    NS_SWIFT_NAME(run(_:));

@end

NS_ASSUME_NONNULL_END
