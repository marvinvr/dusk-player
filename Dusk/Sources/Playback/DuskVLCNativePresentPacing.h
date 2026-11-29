#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns the host time to present the frame libvlc is about to show at, or 0
/// to present at once. Called on libvlc's video output thread.
typedef CFTimeInterval (^DuskVLCPresentationTimeProvider)(CFTimeInterval now);

/// Paces libvlc's native OpenGL ES video view to vsync.
///
/// libvlc 3's iOS/tvOS output (`modules/video_output/ios.m`) waits until a
/// picture's date and then calls `-[VLCOpenGLES2VideoView presentRenderbuffer]`,
/// which is a bare `[_eaglContext presentRenderbuffer:GL_RENDERBUFFER]` (checked
/// against the shipped TVVLCKit 3.7.3 binary). With no target time, the
/// refresh a frame lands on is decided by jitter whenever the present sits on
/// a vsync edge. This replaces that one method with
/// `presentRenderbuffer:atTime:` and the time from `provider`, and falls back
/// to the original implementation for anything it cannot pace.
///
/// tvOS only. Installing is idempotent and returns NO when the class, method
/// or ivar it relies on is missing (another VLCKit build): playback is then
/// simply unpaced.
@interface DuskVLCNativePresentPacing : NSObject

+ (BOOL)installWithProvider:(DuskVLCPresentationTimeProvider)provider;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
