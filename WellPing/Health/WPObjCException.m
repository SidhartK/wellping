#import "WPObjCException.h"

@implementation WPObjCException

+ (BOOL)runBlock:(void (^)(void))block error:(NSError **)error {
    @try {
        block();
        return YES;
    }
    @catch (NSException *exception) {
        if (error) {
            *error = [NSError errorWithDomain:@"WellPing.ObjCException"
                                         code:0
                                     userInfo:@{
                NSLocalizedDescriptionKey: exception.reason ?: exception.name
            }];
        }
        return NO;
    }
}

@end
