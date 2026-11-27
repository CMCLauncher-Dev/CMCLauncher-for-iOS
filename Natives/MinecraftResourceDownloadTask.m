#include <CommonCrypto/CommonDigest.h>

#import "authenticator/BaseAuthenticator.h"
#import "installer/modpack/ModpackAPI.h"
#import "AFNetworking.h"
#import "PLCore.h"
#import "LauncherPreferences.h"
#import "MinecraftResourceDownloadTask.h"
#import "MinecraftResourceUtils.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

@interface MinecraftResourceDownloadTask ()
@property AFURLSessionManager *manager;
@property(nonatomic) NSUInteger pendingDownloads;
@property(nonatomic) BOOL scheduled;
@property(nonatomic) BOOL terminal;
@property(nonatomic) BOOL metadataPrepared;
@property(nonatomic) BOOL finalizing;
@property(nonatomic) NSString *currentActivity;
@property(nonatomic) dispatch_queue_t stateQueue;
@property(nonatomic) NSMutableSet<NSString *> *enqueuedFiles;
@property(nonatomic) NSMutableSet<NSString *> *observedProgressIdentifiers;
@property(nonatomic) NSMutableArray<void (^)(void)> *pendingSuccessBlocks;
@end

static void *MinecraftDownloadStateQueueKey = &MinecraftDownloadStateQueueKey;
static const NSUInteger MinecraftDownloadMaxConcurrentTasks = 4;

@implementation MinecraftResourceDownloadTask

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
    configuration.timeoutIntervalForRequest = 86400;
    self.manager = [[AFURLSessionManager alloc] initWithSessionConfiguration:configuration];
    self.manager.completionQueue = dispatch_queue_create("com.cmc.launcher.download-completion", DISPATCH_QUEUE_SERIAL);
    self.fileList = [NSMutableArray new];
    self.progressList = [NSMutableArray new];
    self.enqueuedFiles = [NSMutableSet new];
    self.observedProgressIdentifiers = [NSMutableSet new];
    self.pendingSuccessBlocks = [NSMutableArray new];
    self.stateQueue = dispatch_queue_create("com.cmc.launcher.download-state", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_set_specific(self.stateQueue, MinecraftDownloadStateQueueKey, MinecraftDownloadStateQueueKey, NULL);
    return self;
}

- (void)runOnStateQueue:(dispatch_block_t)work {
    if (dispatch_get_specific(MinecraftDownloadStateQueueKey) == MinecraftDownloadStateQueueKey) work();
    else dispatch_sync(self.stateQueue, work);
}

- (BOOL)runBoolOnStateQueue:(BOOL (^)(void))work {
    if (dispatch_get_specific(MinecraftDownloadStateQueueKey) == MinecraftDownloadStateQueueKey) return work();
    __block BOOL result = NO;
    dispatch_sync(self.stateQueue, ^{ result = work(); });
    return result;
}

- (NSArray *)runArrayOnStateQueue:(NSArray *(^)(void))work {
    if (dispatch_get_specific(MinecraftDownloadStateQueueKey) == MinecraftDownloadStateQueueKey) return work();
    __block NSArray *result = nil;
    dispatch_sync(self.stateQueue, ^{ result = work(); });
    return result;
}

- (void)reportStatus:(NSString *)status {
    if (!self.handleStatus || !status.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.handleStatus) self.handleStatus(status); });
}

- (void)registerProgress:(NSProgress *)progress task:(NSURLSessionDownloadTask *)task name:(NSString *)name path:(NSString *)path sha:(NSString *)sha size:(NSInteger)size {
    if (!progress) return;
    progress.kind = NSProgressKindFile;
    progress.cancellable = YES;
    progress.pausable = YES;
    if (size > 0) progress.totalUnitCount = size;
    __weak MinecraftResourceDownloadTask *weakSelf = self;
    [progress setCancellationHandler:^{
        MinecraftResourceDownloadTask *owner = weakSelf;
        if (owner) [owner finishDownloadWithErrorString:@"Download cancelled."];
    }];
    [progress setPausingHandler:^{ [task suspend]; }];
    [progress setResumingHandler:^{ [task resume]; }];
    [self.progressList addObject:progress];
    [self.progress addChild:progress withPendingUnitCount:size > 0 ? (NSUInteger)size : 1];
    self.progress.totalUnitCount += size > 0 ? size : 1;
    self.textProgress.totalUnitCount = self.progress.totalUnitCount;
    BOOL first = [self runBoolOnStateQueue:^{
        if ([self.enqueuedFiles containsObject:path]) return NO;
        [self.enqueuedFiles addObject:path];
        self.pendingDownloads++;
        return YES;
    }];
    if (first) {
        [self.fileList addObject:name ?: path.lastPathComponent];
        [self.progressList addObject:@{@"name":name ?: path.lastPathComponent, @"path":path, @"sha":sha ?: @""}];
    }
}

- (void)completeOne:(BOOL)succeeded {
    BOOL changed = [self runBoolOnStateQueue:^{
        if (!self.pendingDownloads) return NO;
        self.pendingDownloads--;
        if (!succeeded) self.terminal = YES;
        return YES;
    }];
    if (!changed) return;
    if (succeeded) self.progress.completedUnitCount = MIN(self.progress.totalUnitCount, self.progress.completedUnitCount + 1);
    if (succeeded) [self checkForDownloadCompletion];
}

- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)altName toPath:(NSString *)path success:(void (^)(void))success {
    if (!url.length || !path.length || self.progress.cancelled || self.terminal) return nil;
    if ([NSFileManager.defaultManager fileExistsAtPath:path] && [self checkSHA:sha forFile:path altName:altName]) {
        if (success) success();
        return nil;
    }
    if (![self checkAccessWithDialog:YES]) return nil;

    NSString *name = altName ?: path.lastPathComponent;
    NSURL *downloadURL = [NSURL URLWithString:url];
    if (!downloadURL || ![@[@"https", @"http"] containsObject:downloadURL.scheme.lowercaseString]) {
        [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Invalid download URL for %@", name]];
        return nil;
    }
    NSURLRequest *request = [NSURLRequest requestWithURL:downloadURL];
    __weak MinecraftResourceDownloadTask *weakSelf = self;
    __block NSProgress *fileProgress = nil;
    __block NSURLSessionDownloadTask *downloadTask = nil;
    downloadTask = [self.manager downloadTaskWithRequest:request progress:nil destination:^NSURL *(NSURL *temporary, NSURLResponse *response) {
        MinecraftResourceDownloadTask *owner = weakSelf;
        if (!owner) return nil;
        NSLog(@"[MCDL] Downloading %@", name);
        NSError *directoryError = nil;
        NSString *directory = path.stringByDeletingLastPathComponent;
        if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
            NSLog(@"[MCDL] Could not create %@: %@", directory, directoryError.localizedDescription);
            return nil;
        }
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        return [NSURL fileURLWithPath:path];
    } completionHandler:^(NSURLResponse *response, NSURL *filePath, NSError *error) {
        MinecraftResourceDownloadTask *owner = weakSelf;
        if (!owner) return;
        if (error) {
            [owner finishDownloadWithError:error file:name];
            [owner completeOne:NO];
            return;
        }
        if (![owner checkSHA:sha forFile:path altName:altName]) {
            [owner finishDownloadWithErrorString:[NSString stringWithFormat:@"Failed to verify %@ after download.", name]];
            [owner completeOne:NO];
            return;
        }
        if (fileProgress) fileProgress.totalUnitCount = fileProgress.completedUnitCount;
        if (success) [owner queueSuccess:success];
        [owner completeOne:YES];
    }];
    if (!downloadTask) return nil;
    fileProgress = [self.manager downloadProgressForTask:downloadTask];
    if (!size && fileProgress.totalUnitCount <= 0) fileProgress.totalUnitCount = 1;
    [self registerProgress:fileProgress task:downloadTask name:name path:path sha:sha size:size];
    [downloadTask resume];
    return downloadTask;
}

- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)altName toPath:(NSString *)path {
    return [self createDownloadTask:url size:size sha:sha altName:altName toPath:path success:nil];
}

- (void)queueSuccess:(void (^)(void))success {
    if (!success) return;
    [self runOnStateQueue:^{ [self.pendingSuccessBlocks addObject:[success copy]]; }];
}

- (void)checkForDownloadCompletion {
    BOOL finish = [self runBoolOnStateQueue:^{
        if (!self.metadataPrepared || !self.scheduled || self.pendingDownloads || self.terminal || self.finalizing) return NO;
        self.finalizing = YES;
        return YES;
    }];
    if (finish) [self finishDownloadSuccessfully];
}

- (void)finishDownloadSuccessfully {
    NSString *gameDirectory = plc_game_dir();
    for (NSDictionary *library in self.metadata[@"libraries"]) {
        if ([library[@"skip"] boolValue]) continue;
        NSDictionary *artifact = library[@"downloads"][@"artifact"];
        if (!artifact) continue;
        NSString *relative = artifact[@"path"];
        if (![relative isKindOfClass:NSString.class] || [relative containsString:@".."] || [relative hasPrefix:@"/"]) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Invalid library path: %@", relative ?: @""]];
            return;
        }
        NSString *path = [[gameDirectory stringByAppendingPathComponent:@"libraries"] stringByAppendingPathComponent:relative];
        if (![self checkSHA:artifact[@"sha1"] forFile:path altName:library[@"name"]]) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:@"A library failed verification: %@", library[@"name"] ?: path.lastPathComponent]];
            return;
        }
    }
    NSDictionary *assets = self.metadata[@"assetIndexObj"];
    for (NSString *name in assets[@"objects"]) {
        NSDictionary *object = assets[@"objects"][name];
        NSString *hash = object[@"hash"];
        if (![hash isKindOfClass:NSString.class] || hash.length < 2) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Invalid asset hash for %@", name]];
            return;
        }
        NSString *relative = [assets[@"map_to_resources"] boolValue] ? [@"resources" stringByAppendingPathComponent:name] : [NSString stringWithFormat:@"assets/objects/%@/%@", [hash substringToIndex:2], hash];
        if (![self checkSHA:hash forFile:[gameDirectory stringByAppendingPathComponent:relative] altName:name]) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:@"An asset failed verification: %@", name]];
            return;
        }
    }
    [self.metadata removeObjectForKey:@"assetIndexObj"];
    NSArray *callbacks = [self runArrayOnStateQueue:^{
        NSArray *blocks = self.pendingSuccessBlocks.copy;
        [self.pendingSuccessBlocks removeAllObjects];
        self.terminal = YES;
        self.finalizing = NO;
        return blocks;
    }];
    for (dispatch_block_t block in callbacks) block();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.handleProgress) self.handleProgress(1.0);
        if (self.handleStatus) self.handleStatus(@"Installation verified");
        if (self.handleFinished) self.handleFinished();
    });
}

- (void)downloadVersionMetadata:(NSDictionary *)version success:(void (^)(void))success {
    NSString *versionId = version[@"id"];
    if ([versionId isEqualToString:@"latest-release"]) versionId = getPrefObject(@"internal.latest_version.release");
    if ([versionId isEqualToString:@"latest-snapshot"]) versionId = getPrefObject(@"internal.latest_version.snapshot");
    if (!versionId.length) {
        [self finishDownloadWithErrorString:@"The selected Minecraft version is unavailable. Refresh the version list and try again."];
        return;
    }
    NSString *versions = [plc_game_dir() stringByAppendingPathComponent:@"versions"];
    NSString *versionDirectory = [versions stringByAppendingPathComponent:versionId];
    NSString *jsonPath = [versionDirectory stringByAppendingPathComponent:[versionId stringByAppendingPathExtension:@"json"]];
    version = [MinecraftResourceUtils findVersion:versionId inList:remoteVersionList];

    void (^prepared)(void) = ^{
        NSMutableDictionary *json = parseJSONFromFile(jsonPath);
        if (json[@"NSErrorObject"]) {
            [self finishDownloadWithErrorString:[json[@"NSErrorObject"] localizedDescription]];
            return;
        }
        self.metadata = json;
        NSString *parentId = json[@"inheritsFrom"];
        if (parentId.length) {
            NSString *parentJSON = [[versions stringByAppendingPathComponent:parentId] stringByAppendingPathComponent:[parentId stringByAppendingPathExtension:@"json"]];
            NSMutableDictionary *parent = parseJSONFromFile(parentJSON);
            if (parent[@"NSErrorObject"]) {
                [self finishDownloadWithErrorString:[parent[@"NSErrorObject"] localizedDescription]];
                return;
            }
            [MinecraftResourceUtils processVersion:json inheritsFrom:parent];
            self.metadata = parent;
        }
        [MinecraftResourceUtils tweakVersionJson:self.metadata];
        success();
    };

    if (!version) {
        NSMutableDictionary *localJSON = parseJSONFromFile(jsonPath);
        if (localJSON[@"NSErrorObject"]) {
            [self finishDownloadWithErrorString:[localJSON[@"NSErrorObject"] localizedDescription]];
            return;
        }
        NSString *parentId = localJSON[@"inheritsFrom"];
        if (parentId.length) {
            NSDictionary *parentVersion = [MinecraftResourceUtils findVersion:parentId inList:remoteVersionList];
            NSString *parentJSON = [[versions stringByAppendingPathComponent:parentId] stringByAppendingPathComponent:[parentId stringByAppendingPathExtension:@"json"]];
            if ([[NSFileManager defaultManager] fileExistsAtPath:parentJSON]) {
                prepared();
                return;
            }
            if (!parentVersion) {
                [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Version %@ depends on unavailable version %@.", versionId, parentId]];
                return;
            }
            [self downloadVersionMetadata:parentVersion success:^{
                [MinecraftResourceUtils processVersion:localJSON inheritsFrom:self.metadata];
                self.metadata = localJSON;
                [MinecraftResourceUtils tweakVersionJson:self.metadata];
                success();
            }];
            return;
        }
        self.metadata = localJSON;
        [MinecraftResourceUtils tweakVersionJson:self.metadata];
        success();
        return;
    }
    self.currentActivity = [NSString stringWithFormat:@"Preparing %@", versionId];
    [self reportStatus:self.currentActivity];
    NSString *url = version[@"url"];
    if (![url isKindOfClass:NSString.class] || !url.length) {
        [self finishDownloadWithErrorString:@"Minecraft supplied no metadata download URL for this version."];
        return;
    }
    NSString *sha = [url.pathComponents lastObject];
    NSUInteger size = [version[@"size"] unsignedLongLongValue];
    [self createDownloadTask:url size:size sha:sha altName:nil toPath:jsonPath success:prepared];
}

- (void)downloadAssetMetadataWithSuccess:(void (^)(void))success {
    NSDictionary *assetIndex = self.metadata[@"assetIndex"];
    if (![assetIndex isKindOfClass:NSDictionary.class]) { success(); return; }
    NSString *indexId = assetIndex[@"id"];
    NSString *url = assetIndex[@"url"];
    if (!indexId.length || !url.length) { [self finishDownloadWithErrorString:@"Minecraft supplied invalid asset metadata."]; return; }
    NSString *relative = [NSString stringWithFormat:@"assets/indexes/%@.json", indexId];
    NSString *path = [plc_game_dir() stringByAppendingPathComponent:relative];
    NSString *sha = [url.pathComponents lastObject];
    NSUInteger size = [assetIndex[@"size"] unsignedLongLongValue];
    self.currentActivity = @"Downloading asset index";
    [self reportStatus:self.currentActivity];
    [self createDownloadTask:url size:size sha:sha altName:relative toPath:path success:^{
        NSMutableDictionary *json = parseJSONFromFile(path);
        if (json[@"NSErrorObject"] || ![json[@"objects"] isKindOfClass:NSDictionary.class]) {
            [self finishDownloadWithErrorString:json[@"NSErrorObject"] ? [json[@"NSErrorObject"] localizedDescription] : @"Minecraft returned an invalid asset index."];
            return;
        }
        self.metadata[@"assetIndexObj"] = json;
        success();
    }];
}

- (NSArray *)downloadClientLibraries {
    NSMutableArray *tasks = [NSMutableArray new];
    for (NSDictionary *library in self.metadata[@"libraries"]) {
        NSDictionary *artifact = library[@"downloads"][@"artifact"];
        if (![artifact isKindOfClass:NSDictionary.class] && [library[@"name"] containsString:@":"]) {
            NSArray *parts = [library[@"name"] componentsSeparatedByString:@":"];
            if (parts.count >= 3) {
                NSMutableDictionary *generated = [NSMutableDictionary new];
                generated[@"path"] = [NSString stringWithFormat:@"%@/%@/%@/%@-%@.jar", [parts[0] stringByReplacingOccurrencesOfString:@"." withString:@"/"], parts[1], parts[2], parts[1], parts[2]];
                NSString *prefix = [library[@"url"] isKindOfClass:NSString.class] ? [library[@"url"] stringByReplacingOccurrencesOfString:@"http://" withString:@"https://"] : @"https://libraries.minecraft.net/";
                generated[@"url"] = [prefix stringByAppendingString:generated[@"path"]];
                NSArray *checksums = library[@"checksums"];
                if (checksums.count) generated[@"sha1"] = checksums.firstObject;
                artifact = generated;
            }
        }
        if ([library[@"skip"] boolValue]) continue;
        if (![artifact isKindOfClass:NSDictionary.class]) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Minecraft library has no downloadable artifact: %@", library[@"name"] ?: @"unknown"]];
            return nil;
        }
        NSString *relative = artifact[@"path"];
        if (![relative isKindOfClass:NSString.class] || !relative.length || [relative containsString:@".."] || [relative hasPrefix:@"/"]) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Invalid library path: %@", relative ?: @""]];
            return nil;
        }
        NSString *path = [[plc_game_dir() stringByAppendingPathComponent:@"libraries"] stringByAppendingPathComponent:relative];
        NSUInteger size = [artifact[@"size"] unsignedLongLongValue];
        NSURLSessionDownloadTask *task = [self createDownloadTask:artifact[@"url"] size:size sha:artifact[@"sha1"] altName:library[@"name"] toPath:path];
        if (self.terminal) return nil;
        if (task) [tasks addObject:task];
    }
    return tasks;
}

- (NSArray *)downloadClientAssets {
    NSMutableArray *tasks = [NSMutableArray new];
    NSDictionary *assets = self.metadata[@"assetIndexObj"];
    if (![assets[@"objects"] isKindOfClass:NSDictionary.class]) return tasks;
    for (NSString *name in assets[@"objects"]) {
        NSDictionary *object = assets[@"objects"][name];
        NSString *hash = object[@"hash"];
        if (hash.length < 2) { [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Invalid asset hash: %@", name]]; return nil; }
        NSString *relative = [assets[@"map_to_resources"] boolValue] ? [@"resources" stringByAppendingPathComponent:name] : [NSString stringWithFormat:@"assets/objects/%@/%@", [hash substringToIndex:2], hash];
        NSString *path = [plc_game_dir() stringByAppendingPathComponent:relative];
        if ([name hasSuffix:@"/minecraft.icns"]) continue;
        NSString *url = [NSString stringWithFormat:@"https://resources.download.minecraft.net/%@/%@", [hash substringToIndex:2], hash];
        NSURLSessionDownloadTask *task = [self createDownloadTask:url size:[object[@"size"] unsignedLongLongValue] sha:hash altName:name toPath:path];
        if (self.terminal) return nil;
        if (task) [tasks addObject:task];
    }
    return tasks;
}

- (void)downloadVersion:(NSDictionary *)version {
    [self prepareForDownload];
    NSString *requested = version[@"id"] ?: @"unknown";
    self.currentActivity = [NSString stringWithFormat:@"Downloading %@ metadata", requested];
    [self reportStatus:self.currentActivity];
    [self downloadVersionMetadata:version success:^{
        if (self.terminal) return;
        [self downloadAssetMetadataWithSuccess:^{
            if (self.terminal) return;
            self.currentActivity = @"Downloading libraries and assets";
            [self reportStatus:self.currentActivity];
            NSArray *libraries = [self downloadClientLibraries];
            if (!libraries || self.terminal) return;
            NSArray *assets = [self downloadClientAssets];
            if (!assets || self.terminal) return;
            [self runOnStateQueue:^{ self.metadataPrepared = YES; }];
            if (self.progress.totalUnitCount > 1) self.progress.totalUnitCount--;
            if (self.textProgress.totalUnitCount > 0) self.textProgress.totalUnitCount = self.progress.totalUnitCount;
            [libraries makeObjectsPerformSelector:@selector(resume)];
            [assets makeObjectsPerformSelector:@selector(resume)];
            [self runOnStateQueue:^{ self.scheduled = YES; }];
            [self checkForDownloadCompletion];
        }];
    }];
}

- (void)downloadModpackFromAPI:(ModpackAPI *)api detail:(NSDictionary *)modDetail atIndex:(NSUInteger)selectedVersion {
    [self prepareForDownload];
    NSArray *urls = modDetail[@"versionUrls"];
    NSArray *sizes = modDetail[@"versionSizes"];
    NSArray *hashes = modDetail[@"versionHashes"];
    if (selectedVersion >= urls.count || selectedVersion >= sizes.count || selectedVersion >= hashes.count || ![urls[selectedVersion] isKindOfClass:NSString.class]) {
        [self finishDownloadWithErrorString:@"The selected modpack version is incomplete."];
        return;
    }
    NSString *name = [modDetail[@"title"] isKindOfClass:NSString.class] ? modDetail[@"title"] : @"modpack";
    name = [[name.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] stringByReplacingOccurrencesOfString:@" " withString:@"_"];
    NSString *packagePath = [NSTemporaryDirectory() stringByAppendingFormat:@"/%@.zip", name];
    NSString *url = urls[selectedVersion];
    [self reportStatus:[NSString stringWithFormat:@"Downloading %@", name]];
    [self createDownloadTask:url size:[sizes[selectedVersion] unsignedLongLongValue] sha:hashes[selectedVersion] altName:nil toPath:packagePath success:^{
        if (self.terminal) return;
        NSString *destination = [[plc_game_dir() stringByAppendingPathComponent:@"custom_gamedir"] stringByAppendingPathComponent:name];
        [api downloader:self submitDownloadTasksFromPackage:packagePath toPath:destination];
    }];
}

- (void)prepareForDownload {
    self.pendingDownloads = 0;
    self.enqueuedFiles = [NSMutableSet new];
    self.scheduled = NO;
    self.terminal = NO;
    self.metadataPrepared = NO;
    self.finalizing = NO;
    self.pendingSuccessBlocks = [NSMutableArray new];
    self.textProgress = [NSProgress new];
    self.textProgress.kind = NSProgressKindFile;
    self.textProgress.fileOperationKind = NSProgressFileOperationKindDownloading;
    self.textProgress.totalUnitCount = 1;
    self.progress = [NSProgress new];
    self.progress.totalUnitCount = 1;
    [self.fileList removeAllObjects];
    [self.progressList removeAllObjects];
}

- (void)finishDownloadWithErrorString:(NSString *)error {
    BOOL notify = [self runBoolOnStateQueue:^{
        if (self.terminal) return NO;
        self.terminal = YES;
        self.finalizing = NO;
        return YES;
    }];
    if (!notify) return;
    [self.progress cancel];
    [self.manager invalidateSessionCancelingTasks:YES resetSession:YES];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.handleError) self.handleError();
        showDialog(localize(@"Error", nil), error);
    });
}

- (void)finishDownloadWithError:(NSError *)error file:(NSString *)file {
    NSString *message = [NSString stringWithFormat:localize(@"launcher.mcl.error_download", NULL), file, error.localizedDescription];
    NSLog(@"[MCDL] Error: %@ %@", message, NSThread.callStackSymbols);
    [self finishDownloadWithErrorString:message];
}

- (BOOL)checkAccessWithDialog:(BOOL)show {
    BaseAuthenticator *account = BaseAuthenticator.current;
    BOOL accessible = [account.authData[@"username"] hasPrefix:@"Demo."] || account.authData[@"xboxGamertag"] != nil;
    if (!accessible && show) [self finishDownloadWithErrorString:@"Installing Minecraft requires a verified Microsoft account. Add one in Accounts."];
    return accessible;
}

- (BOOL)checkSHAIgnorePref:(NSString *)sha forFile:(NSString *)path altName:(NSString *)altName logSuccess:(BOOL)logSuccess {
    if (![sha isKindOfClass:NSString.class] || sha.length == 0) return [NSFileManager.defaultManager fileExistsAtPath:path];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return NO;
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *actual = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [actual appendFormat:@"%02x", digest[i]];
    BOOL valid = [sha.lowercaseString isEqualToString:actual];
    if (!valid || (getPrefBool(@"general.debug_logging") && logSuccess)) NSLog(@"[MCDL] SHA1 %@ for %@", valid ? @"passed" : @"failed", altName ?: path.lastPathComponent);
    return valid;
}

- (BOOL)checkSHA:(NSString *)sha forFile:(NSString *)path altName:(NSString *)altName logSuccess:(BOOL)logSuccess {
    if (getPrefBool(@"general.check_sha")) return [self checkSHAIgnorePref:sha forFile:path altName:altName logSuccess:logSuccess];
    return [NSFileManager.defaultManager fileExistsAtPath:path];
}

- (BOOL)checkSHA:(NSString *)sha forFile:(NSString *)path altName:(NSString *)altName {
    return [self checkSHA:sha forFile:path altName:altName logSuccess:altName == nil];
}

@end