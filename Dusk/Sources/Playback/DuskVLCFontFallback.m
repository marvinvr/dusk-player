#import "DuskVLCFontFallback.h"

#import <CoreText/CoreText.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <os/lock.h>
#import <os/log.h>
#import <sys/mman.h>
#import <unistd.h>

// One OpenType collection (Noto Sans CJK 2.004 Regular), one face per region.
// Index order of `DuskCJKRegion` matches `DuskCJKPostScriptNames`.
static NSString *const DuskCJKFontResource = @"NotoSansCJK-Regular";
static NSString *const DuskCJKFontExtension = @"ttc";

typedef NS_ENUM(NSInteger, DuskCJKRegion) {
    DuskCJKRegionSimplifiedChinese = 0,
    DuskCJKRegionTraditionalChinese,
    DuskCJKRegionHongKong,
    DuskCJKRegionJapanese,
    DuskCJKRegionKorean,
    DuskCJKRegionCount
};

static NSString *const DuskCJKPostScriptNames[DuskCJKRegionCount] = {
    @"NotoSansCJKsc-Regular",
    @"NotoSansCJKtc-Regular",
    @"NotoSansCJKhk-Regular",
    @"NotoSansCJKjp-Regular",
    @"NotoSansCJKkr-Regular",
};

static os_log_t DuskFontFallbackLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(NSBundle.mainBundle.bundleIdentifier.UTF8String ?: "Dusk", "VLCKitFontFallback");
    });
    return log;
}

// MARK: - Can FreeType draw this font?

// Keyed by PostScript name; values are @YES / @NO. Fallback lookups run on the
// video output and libass threads, so access is locked.
static os_unfair_lock DuskDrawableLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSNumber *> *DuskDrawableCache;

static BOOL DuskTablesHaveOutlines(CTFontRef font)
{
    CFArrayRef tags = CTFontCopyAvailableTables(font, kCTFontTableOptionNoOptions);
    if (tags == NULL) {
        return NO;
    }
    BOOL found = NO;
    for (CFIndex index = 0; index < CFArrayGetCount(tags) && !found; index++) {
        // The array holds raw CTFontTableTag values, not CFNumbers.
        CTFontTableTag tag = (CTFontTableTag)(uintptr_t)CFArrayGetValueAtIndex(tags, index);
        switch (tag) {
        case kCTFontTableGlyf:
        case kCTFontTableCFF:
        case 'CFF2':
        case kCTFontTableSbix:
        case 'CBDT':
        case kCTFontTableEBDT:
            found = YES;
            break;
        default:
            break;
        }
    }
    CFRelease(tags);
    return found;
}

static BOOL DuskFileIsReadable(CTFontRef font)
{
    CFURLRef url = CTFontCopyAttribute(font, kCTFontURLAttribute);
    if (url == NULL) {
        return NO;
    }
    char path[PATH_MAX];
    BOOL readable = CFURLGetFileSystemRepresentation(url, true, (UInt8 *)path, sizeof(path))
        && access(path, R_OK) == 0;
    CFRelease(url);
    return readable;
}

/// libvlc and libass open the font file with FreeType, which needs a readable
/// file with glyf/CFF/CFF2 outlines or bitmap glyphs. PingFang has neither.
static BOOL DuskFreeTypeCanDraw(CTFontRef font)
{
    NSString *name = CFBridgingRelease(CTFontCopyPostScriptName(font));
    if (name == nil) {
        return YES;
    }
    os_unfair_lock_lock(&DuskDrawableLock);
    NSNumber *cached = DuskDrawableCache[name];
    os_unfair_lock_unlock(&DuskDrawableLock);
    if (cached != nil) {
        return cached.boolValue;
    }

    BOOL drawable = DuskFileIsReadable(font) && DuskTablesHaveOutlines(font);

    os_unfair_lock_lock(&DuskDrawableLock);
    if (DuskDrawableCache == nil) {
        DuskDrawableCache = [NSMutableDictionary dictionary];
    }
    DuskDrawableCache[name] = @(drawable);
    os_unfair_lock_unlock(&DuskDrawableLock);
    if (!drawable) {
        os_log(DuskFontFallbackLog(), "CoreText fallback %{public}@ cannot be drawn by FreeType", name);
    }
    return drawable;
}

// MARK: - Replacement face

static BOOL DuskFamilyHas(NSString *family, NSString *token)
{
    return [family rangeOfString:token options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static DuskCJKRegion DuskRegionForPreferredLanguages(void)
{
    for (NSString *identifier in NSLocale.preferredLanguages) {
        NSString *language = [identifier.lowercaseString stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
        if ([language hasPrefix:@"ja"]) {
            return DuskCJKRegionJapanese;
        }
        if ([language hasPrefix:@"ko"]) {
            return DuskCJKRegionKorean;
        }
        if ([language hasPrefix:@"zh"]) {
            if ([language containsString:@"-hk"] || [language containsString:@"-mo"]) {
                return DuskCJKRegionHongKong;
            }
            if ([language containsString:@"hant"] || [language containsString:@"-tw"]) {
                return DuskCJKRegionTraditionalChinese;
            }
            return DuskCJKRegionSimplifiedChinese;
        }
    }
    return DuskCJKRegionSimplifiedChinese;
}

/// CoreText already picked the region from the user's languages when it chose
/// e.g. PingFang TC over PingFang SC; keep that choice. Script and preferred
/// languages only decide for unknown families.
static DuskCJKRegion DuskRegionFor(CTFontRef fallback, UTF32Char codepoint)
{
    NSString *family = CFBridgingRelease(CTFontCopyFamilyName(fallback)) ?: @"";
    if (DuskFamilyHas(family, @" HK") || DuskFamilyHas(family, @" MO")) {
        return DuskCJKRegionHongKong;
    }
    if (DuskFamilyHas(family, @" TC")) {
        return DuskCJKRegionTraditionalChinese;
    }
    if (DuskFamilyHas(family, @" SC")) {
        return DuskCJKRegionSimplifiedChinese;
    }
    if (DuskFamilyHas(family, @"Hiragino") || DuskFamilyHas(family, @" JP")) {
        return DuskCJKRegionJapanese;
    }
    if (DuskFamilyHas(family, @"Gothic Neo") || DuskFamilyHas(family, @" KR")) {
        return DuskCJKRegionKorean;
    }
    if ((codepoint >= 0x1100 && codepoint <= 0x11FF) || (codepoint >= 0x3130 && codepoint <= 0x318F)
        || (codepoint >= 0xA960 && codepoint <= 0xA97F) || (codepoint >= 0xAC00 && codepoint <= 0xD7FF)) {
        return DuskCJKRegionKorean;
    }
    if ((codepoint >= 0x3040 && codepoint <= 0x30FF) || (codepoint >= 0x31F0 && codepoint <= 0x31FF)
        || (codepoint >= 0xFF66 && codepoint <= 0xFF9F)) {
        return DuskCJKRegionJapanese;
    }
    return DuskRegionForPreferredLanguages();
}

static UTF32Char DuskFirstCodepoint(CFStringRef string, CFRange range)
{
    if (range.length <= 0) {
        return 0;
    }
    UniChar first = CFStringGetCharacterAtIndex(string, range.location);
    if (CFStringIsSurrogateHighCharacter(first) && range.length > 1) {
        UniChar second = CFStringGetCharacterAtIndex(string, range.location + 1);
        return CFStringGetLongCharacterForSurrogatePair(first, second);
    }
    return first;
}

static BOOL DuskFontCovers(CTFontRef font, CFStringRef string, CFRange range)
{
    if (range.length <= 0 || range.length > 64) {
        return NO;
    }
    UniChar characters[64];
    CGGlyph glyphs[64];
    CFStringGetCharacters(string, range, characters);
    return CTFontGetGlyphsForCharacters(font, characters, glyphs, range.length);
}

static CTFontRef DuskReplacementFor(CTFontRef fallback, CFStringRef string, CFRange range)
{
    DuskCJKRegion region = DuskRegionFor(fallback, DuskFirstCodepoint(string, range));
    CTFontRef replacement = CTFontCreateWithName((__bridge CFStringRef)DuskCJKPostScriptNames[region],
                                                 CTFontGetSize(fallback), NULL);
    if (replacement == NULL) {
        return NULL;
    }
    NSString *name = CFBridgingRelease(CTFontCopyPostScriptName(replacement));
    if (![name isEqualToString:DuskCJKPostScriptNames[region]] || !DuskFontCovers(replacement, string, range)) {
        CFRelease(replacement);
        return NULL;
    }
    return replacement;
}

/// Stands in for `CTFontCreateForString` inside VLCKit. Same ownership: the
/// caller releases the result.
static CTFontRef DuskCreateFontForString(CTFontRef currentFont, CFStringRef string, CFRange range)
{
    CTFontRef fallback = CTFontCreateForString(currentFont, string, range);
    if (fallback == NULL || DuskFreeTypeCanDraw(fallback)) {
        return fallback;
    }
    CTFontRef replacement = DuskReplacementFor(fallback, string, range);
    if (replacement == NULL) {
        return fallback;
    }
    CFRelease(fallback);
    return replacement;
}

// MARK: - Import redirect

/// Rewrites the VLCKit image's pointer slots for `symbol`: the indirect symbol
/// table names the import behind every __got / __la_symbol_ptr entry. Only
/// this one image changes; the rest of the process keeps CoreText's function.
static NSUInteger DuskRebindImport(const struct mach_header_64 *header, intptr_t slide,
                                   const char *symbol, void *replacement)
{
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;

    const uint8_t *cursor = (const uint8_t *)(header + 1);
    for (uint32_t index = 0; index < header->ncmds; index++) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            if (strcmp(segment->segname, SEG_LINKEDIT) == 0) {
                linkedit = segment;
            }
        } else if (command->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)command;
        } else if (command->cmd == LC_DYSYMTAB) {
            dysymtab = (const struct dysymtab_command *)command;
        }
        cursor += command->cmdsize;
    }
    if (linkedit == NULL || symtab == NULL || dysymtab == NULL || dysymtab->nindirectsyms == 0) {
        return 0;
    }

    uintptr_t linkeditBase = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symbols = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
    const char *strings = (const char *)(linkeditBase + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(linkeditBase + dysymtab->indirectsymoff);
    size_t pageSize = (size_t)getpagesize();
    NSUInteger rebound = 0;

    cursor = (const uint8_t *)(header + 1);
    for (uint32_t index = 0; index < header->ncmds; index++) {
        const struct load_command *command = (const struct load_command *)cursor;
        cursor += command->cmdsize;
        if (command->cmd != LC_SEGMENT_64) {
            continue;
        }
        const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
        if (strncmp(segment->segname, "__DATA", 6) != 0 && strcmp(segment->segname, "__AUTH_CONST") != 0) {
            continue;
        }
        const struct section_64 *sections = (const struct section_64 *)(segment + 1);
        for (uint32_t sectionIndex = 0; sectionIndex < segment->nsects; sectionIndex++) {
            const struct section_64 *section = &sections[sectionIndex];
            uint32_t type = section->flags & SECTION_TYPE;
            if (type != S_LAZY_SYMBOL_POINTERS && type != S_NON_LAZY_SYMBOL_POINTERS) {
                continue;
            }
            void **slots = (void **)((uintptr_t)slide + section->addr);
            uint64_t count = section->size / sizeof(void *);
            for (uint64_t slot = 0; slot < count; slot++) {
                uint32_t symbolIndex = indirect[section->reserved1 + slot];
                if (symbolIndex & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) {
                    continue;
                }
                if (symbolIndex >= symtab->nsyms) {
                    continue;
                }
                uint32_t stringIndex = symbols[symbolIndex].n_un.n_strx;
                if (stringIndex >= symtab->strsize || strcmp(strings + stringIndex, symbol) != 0) {
                    continue;
                }
                // __DATA_CONST is read-only once dyld has bound it.
                uintptr_t page = (uintptr_t)&slots[slot] & ~(uintptr_t)(pageSize - 1);
                BOOL readOnly = strcmp(segment->segname, "__DATA_CONST") == 0
                    || strcmp(segment->segname, "__AUTH_CONST") == 0;
                if (readOnly && mprotect((void *)page, pageSize, PROT_READ | PROT_WRITE) != 0) {
                    continue;
                }
                slots[slot] = replacement;
                if (readOnly) {
                    mprotect((void *)page, pageSize, PROT_READ);
                }
                rebound++;
            }
        }
    }
    return rebound;
}

static BOOL DuskRegisterBundledFont(void)
{
    NSURL *url = [NSBundle.mainBundle URLForResource:DuskCJKFontResource withExtension:DuskCJKFontExtension];
    if (url == nil) {
        os_log_error(DuskFontFallbackLog(), "Bundled CJK font missing");
        return NO;
    }
    CFErrorRef error = NULL;
    if (!CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, &error)) {
        CFIndex code = error ? CFErrorGetCode(error) : 0;
        if (error) {
            CFRelease(error);
        }
        if (code != kCTFontManagerErrorAlreadyRegistered) {
            os_log_error(DuskFontFallbackLog(), "Registering the CJK font failed (%ld)", (long)code);
            return NO;
        }
    }
    // The redirect hands out faces by PostScript name; make sure they resolve
    // to the registered collection and not to some other installed font.
    for (NSInteger region = 0; region < DuskCJKRegionCount; region++) {
        CTFontRef font = CTFontCreateWithName((__bridge CFStringRef)DuskCJKPostScriptNames[region], 12, NULL);
        NSString *name = font ? CFBridgingRelease(CTFontCopyPostScriptName(font)) : nil;
        if (font) {
            CFRelease(font);
        }
        if (![name isEqualToString:DuskCJKPostScriptNames[region]]) {
            os_log_error(DuskFontFallbackLog(), "CJK face %{public}@ did not resolve", DuskCJKPostScriptNames[region]);
            return NO;
        }
    }
    return YES;
}

static BOOL DuskInstallFallback(void)
{
    Class playerClass = NSClassFromString(@"VLCMediaPlayer");
    Dl_info info;
    if (playerClass == Nil || dladdr((__bridge const void *)playerClass, &info) == 0 || info.dli_fbase == NULL) {
        os_log_error(DuskFontFallbackLog(), "VLCKit image not found");
        return NO;
    }
    const struct mach_header *image = (const struct mach_header *)info.dli_fbase;
    if (image->magic != MH_MAGIC_64) {
        return NO;
    }
    intptr_t slide = 0;
    BOOL found = NO;
    for (uint32_t index = 0; index < _dyld_image_count(); index++) {
        if (_dyld_get_image_header(index) == image) {
            slide = _dyld_get_image_vmaddr_slide(index);
            found = YES;
            break;
        }
    }
    if (!found || !DuskRegisterBundledFont()) {
        return NO;
    }
    NSUInteger rebound = DuskRebindImport((const struct mach_header_64 *)image, slide,
                                          "_CTFontCreateForString", (void *)DuskCreateFontForString);
    if (rebound == 0) {
        os_log_error(DuskFontFallbackLog(), "VLCKit has no CTFontCreateForString import to redirect");
        return NO;
    }
    os_log(DuskFontFallbackLog(), "CJK subtitle fallback active (%lu import slots)", (unsigned long)rebound);
    return YES;
}

@implementation DuskVLCFontFallback

+ (BOOL)install
{
    static BOOL installed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        installed = DuskInstallFallback();
    });
    return installed;
}

@end
