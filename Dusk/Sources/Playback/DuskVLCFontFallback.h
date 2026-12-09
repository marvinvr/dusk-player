#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Gives libvlc's subtitle renderers a CJK fallback font they can draw.
///
/// FreeType (SRT, WebVTT and other text subtitles) and libass (ASS/SSA) inside
/// VLCKit both ask CoreText's `CTFontCreateForString` for a fallback when the
/// subtitle font lacks a glyph, then open the returned font's file themselves.
/// For Chinese CoreText answers PingFang, which Apple now ships with `hvgl`
/// outlines only (no `glyf`/`CFF`) in a private framework: FreeType cannot
/// open it, so the characters come out as boxes, and libass repeats the failed
/// search on every frame (issues #109 and #85).
///
/// `+install` registers the bundled Noto Sans CJK (process scope) and redirects
/// VLCKit's import of `CTFontCreateForString`, inside the VLCKit image only, to
/// a wrapper that keeps CoreText's answer unless FreeType cannot draw it. Then
/// it returns the Noto Sans CJK face for the same region (SC, TC, HK, JP, KR).
/// Helvetica Neue stays the primary subtitle font, so Latin text is unchanged.
@interface DuskVLCFontFallback : NSObject

/// Idempotent. Call before the first VLC media player renders text. Returns
/// whether the fallback is active; NO when the font or the VLCKit import slot
/// could not be found (subtitles then behave exactly as before).
+ (BOOL)install NS_SWIFT_NAME(install());

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
