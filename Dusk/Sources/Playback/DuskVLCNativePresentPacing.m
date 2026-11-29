#import "DuskVLCNativePresentPacing.h"

#import <TargetConditionals.h>
#import <objc/runtime.h>

/// GL_RENDERBUFFER, so this file needs neither the deprecated ES headers nor
/// a link against OpenGLES (TVVLCKit already brings it in).
static const NSUInteger DuskGLRenderbuffer = 0x8D41;

/// The two EAGLContext calls used, declared so they can be sent to an object
/// looked up by name.
@protocol DuskEAGLTimedPresenting <NSObject>
- (BOOL)presentRenderbuffer:(NSUInteger)target atTime:(CFTimeInterval)presentationTime;
@end

@interface NSObject (DuskEAGLCurrentContext)
+ (nullable id)currentContext;
@end

static DuskVLCPresentationTimeProvider DuskProvider = nil;
static IMP DuskOriginalPresent = NULL;
static Ivar DuskContextIvar = NULL;
static Class DuskEAGLContextClass = Nil;

static void DuskPacedPresentRenderbuffer(id self, SEL _cmd)
{
    DuskVLCPresentationTimeProvider provider = DuskProvider;
    CFTimeInterval when = provider != nil ? provider(CACurrentMediaTime()) : 0;
    if (when > 0) {
        id context = DuskContextIvar != NULL ? object_getIvar(self, DuskContextIvar) : nil;
        if (context == nil && DuskEAGLContextClass != Nil) {
            context = [DuskEAGLContextClass currentContext];
        }
        if (context != nil && [context isKindOfClass:DuskEAGLContextClass] &&
            [context respondsToSelector:@selector(presentRenderbuffer:atTime:)] &&
            [(id<DuskEAGLTimedPresenting>)context presentRenderbuffer:DuskGLRenderbuffer atTime:when]) {
            return;
        }
    }
    ((void (*)(id, SEL))DuskOriginalPresent)(self, _cmd);
}

@implementation DuskVLCNativePresentPacing

+ (BOOL)installWithProvider:(DuskVLCPresentationTimeProvider)provider
{
#if TARGET_OS_TV
    static BOOL installed = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class viewClass = objc_getClass("VLCOpenGLES2VideoView");
        Class contextClass = objc_getClass("EAGLContext");
        SEL selector = sel_registerName("presentRenderbuffer");
        Method method = viewClass != Nil ? class_getInstanceMethod(viewClass, selector) : NULL;
        if (method == NULL || contextClass == Nil ||
            strcmp(method_getTypeEncoding(method), "v16@0:8") != 0) {
            return;
        }
        DuskEAGLContextClass = contextClass;
        DuskContextIvar = class_getInstanceVariable(viewClass, "_eaglContext");
        DuskProvider = [provider copy];
        DuskOriginalPresent = method_setImplementation(method, (IMP)DuskPacedPresentRenderbuffer);
        installed = DuskOriginalPresent != NULL;
    });
    return installed;
#else
    (void)provider;
    return NO;
#endif
}

@end
