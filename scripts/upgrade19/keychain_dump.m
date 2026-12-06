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

__attribute__((constructor)) static void Upgrade19KeychainDump(void) {
    NSString *path = NSProcessInfo.processInfo.environment[@"UPGRADE19_KEYCHAIN_DUMP"];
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
