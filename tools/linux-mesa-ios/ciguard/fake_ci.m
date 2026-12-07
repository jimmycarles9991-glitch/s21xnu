/* Host test only (macOS): a stand-in CIContext whose GL fallback answers a non-nil object, as iOS 16's would. */
#include <objc/NSObject.h>

@interface CIContext : NSObject
+ (id)internalGLContextWithOptions:(id)options;
@end

@implementation CIContext
+ (id)internalGLContextWithOptions:(id)options
{
	(void)options;
	return (id)self;
}
@end
