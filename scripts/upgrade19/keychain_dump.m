// Keychain inventory for the 1.9 upgrade rig (scripts/upgrade19/README.md).
//
// The simulator's keychain database encrypts item names, so the only way to
// list Dusk's items is from inside a process with Dusk's entitlements. rig.py
// launches Dusk with this library injected (SIMCTL_CHILD_DYLD_INSERT_LIBRARIES)
// and UPGRADE19_KEYCHAIN_DUMP=<host path>. The constructor runs before any Dusk
// code: it writes one JSON object per generic-password item (service, account,
// value length, SHA-256 of the value; never the value) and exits, so the app
// itself never starts and the container is not touched.
//
// Built by rig.py with clang for the iOS and tvOS simulators.
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>

static NSString *Hex(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *out = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [out appendFormat:@"%02x", digest[i]];
    return out;
}

// Copy mode (rig.py copy-token): UPGRADE19_KEYCHAIN_ACCOUNT names one item of
// service com.dusk-player.app. With UPGRADE19_KEYCHAIN_COPY_OUT the value is
// written to that host file (mode 0600); with UPGRADE19_KEYCHAIN_COPY_IN it is
// read from that file and stored with KeychainHelper.save's attributes, the
// way 1.9 stores a sign-in. Nothing is printed.
static void Upgrade19KeychainCopy(NSDictionary<NSString *, NSString *> *env) {
    NSString *account = env[@"UPGRADE19_KEYCHAIN_ACCOUNT"];
    NSString *outPath = env[@"UPGRADE19_KEYCHAIN_COPY_OUT"];
    NSString *inPath = env[@"UPGRADE19_KEYCHAIN_COPY_IN"];
    NSString *statusPath = env[@"UPGRADE19_KEYCHAIN_STATUS"];
    OSStatus status = errSecParam;
    if (outPath.length) {
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: @"com.dusk-player.app",
            (__bridge id)kSecAttrAccount: account,
            (__bridge id)kSecReturnData: @YES,
            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
        };
        CFTypeRef result = NULL;
        status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecSuccess) {
            NSData *value = (__bridge_transfer NSData *)result;
            [NSFileManager.defaultManager createFileAtPath:outPath contents:value
                                                attributes:@{NSFilePosixPermissions: @0600}];
        }
    } else if (inPath.length) {
        NSData *value = [NSData dataWithContentsOfFile:inPath];
        if (value.length) {
            NSDictionary *match = @{
                (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                (__bridge id)kSecAttrService: @"com.dusk-player.app",
                (__bridge id)kSecAttrAccount: account,
            };
            SecItemDelete((__bridge CFDictionaryRef)match);
            NSMutableDictionary *add = [match mutableCopy];
            add[(__bridge id)kSecValueData] = value;
            add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
            status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        }
    }
    [[NSString stringWithFormat:@"%d", (int)status] writeToFile:statusPath atomically:YES
                                                       encoding:NSUTF8StringEncoding error:nil];
    _exit(0);
}

__attribute__((constructor)) static void Upgrade19KeychainDump(void) {
    NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
    if (env[@"UPGRADE19_KEYCHAIN_ACCOUNT"].length && env[@"UPGRADE19_KEYCHAIN_STATUS"].length) {
        Upgrade19KeychainCopy(env);
        return;
    }
    NSString *path = env[@"UPGRADE19_KEYCHAIN_DUMP"];
    if (path.length == 0) return;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecReturnAttributes: @YES,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    NSMutableArray *items = [NSMutableArray array];
    if (status == errSecSuccess) {
        for (NSDictionary *item in (__bridge_transfer NSArray *)result) {
            NSData *value = item[(__bridge id)kSecValueData] ?: [NSData data];
            [items addObject:@{
                @"service": item[(__bridge id)kSecAttrService] ?: @"",
                @"account": item[(__bridge id)kSecAttrAccount] ?: @"",
                @"accessGroup": item[(__bridge id)kSecAttrAccessGroup] ?: @"",
                @"length": @(value.length),
                @"sha256": Hex(value),
            }];
        }
    }
    [items sortUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"service" ascending:YES],
        [NSSortDescriptor sortDescriptorWithKey:@"account" ascending:YES],
    ]];
    NSDictionary *out = @{@"status": @(status), @"items": items};
    NSData *json = [NSJSONSerialization dataWithJSONObject:out
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:nil];
    [json writeToFile:path atomically:YES];
    _exit(0);
}
