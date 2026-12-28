// Looks for a newer release on GitHub and downloads its installer. No UI here.
#import "Core.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *const Repo = @"kubsonit/simple-disk-usage";

@implementation Release

+ (NSString *)page { return [NSString stringWithFormat:@"https://github.com/%@/releases", Repo]; }

static BOOL IsBelow(NSString *folder) { return [NSBundle.mainBundle.bundlePath hasPrefix:[folder stringByAppendingString:@"/"]]; }
+ (BOOL)isInHome { return IsBelow([NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]); }
+ (BOOL)isInstalled { return self.isInHome || IsBelow(@"/Applications"); } // a copy started from elsewhere would not be replaced by the installer

static NSData *Get(NSString *url, NSString **error) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
    [r setValue:@"SimpleDiskUsage" forHTTPHeaderField:@"User-Agent"];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSData *result = nil;
    __block NSString *problem = nil;
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *data, NSURLResponse *response, NSError *e) {
        if (e) problem = e.localizedDescription;
        else if (((NSHTTPURLResponse *)response).statusCode != 200) problem = [NSString stringWithFormat:@"GitHub odpowiedział błędem %ld.", (long)((NSHTTPURLResponse *)response).statusCode];
        else result = data;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (error) *error = problem;
    return result;
}

// All releases, not only the latest: the newest one can be for Windows alone.
+ (Release *)check:(NSString **)error {
    NSData *json = Get([NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=30", Repo], error);
    return json ? [self parse:json current:AppVersion()] : nil;
}

static BOOL IsVersion(NSString *v) { return [v rangeOfString:@"^[0-9]+(\\.[0-9]+){1,3}$" options:NSRegularExpressionSearch].location != NSNotFound; }

+ (Release *)parse:(NSData *)json current:(NSString *)current {
    NSArray *releases = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    if (![releases isKindOfClass:NSArray.class]) return nil;
    Release *best = nil;
    for (NSDictionary *r in releases) {
        if (![r isKindOfClass:NSDictionary.class] || [r[@"draft"] boolValue] || [r[@"prerelease"] boolValue]) continue;
        for (NSDictionary *a in r[@"assets"]) {
            NSString *name = a[@"name"], *url = a[@"browser_download_url"], *digest = a[@"digest"];
            // The version is in the file name, so the tag can have any form.
            if (![name isKindOfClass:NSString.class] || ![name hasPrefix:@"SimpleDiskUsage-"] || ![name hasSuffix:@".pkg"]) continue;
            NSString *version = [name.stringByDeletingPathExtension substringFromIndex:16];
            if (!IsVersion(version) || [version compare:best.version ?: current options:NSNumericSearch] != NSOrderedDescending) continue;
            if (![url isKindOfClass:NSString.class] || ![url hasPrefix:[NSString stringWithFormat:@"https://github.com/%@/releases/download/", Repo]] || ![digest isKindOfClass:NSString.class] || ![digest hasPrefix:@"sha256:"]) continue;
            best = [Release new];
            best.version = version;
            best.url = url;
            best.asset = name;
            best.sha256 = [digest substringFromIndex:7];
        }
    }
    return best;
}

- (NSString *)download:(Job *)job error:(NSString **)error {
    NSData *data = Get(self.url, error);
    if (!data || job.cancel) return nil;
    atomic_store(&job->bytes, (int64_t)data.length);
    // Only this user can write to the new folder.
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"SimpleDiskUsage-" stringByAppendingString:NSUUID.UUID.UUIDString]], *file = [folder stringByAppendingPathComponent:self.asset];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    if ([data writeToFile:file atomically:YES] && [self verify:file]) return file;
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    if (error) *error = @"Pobrany plik jest uszkodzony. Spróbuj ponownie.";
    return nil;
}

- (BOOL)verify:(NSString *)file {
    NSData *data = [NSData dataWithContentsOfFile:file];
    if (!data) return NO;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString new];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return [hex isEqual:self.sha256.lowercaseString];
}
@end
