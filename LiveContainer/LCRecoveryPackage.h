#import "../LiveContainerSwiftUI/Utilities/archive.h"
#import "../LiveContainerSwiftUI/Utilities/archive_entry.h"

// Extract only named regular files. Archive paths never become output paths.
static BOOL LCRecoveryReadFile(struct archive *archive, struct archive_entry *entry, NSURL *output) {
    la_int64_t expected = archive_entry_size(entry);
    NSUInteger limit = [output.pathExtension isEqualToString:@"ipa"] ? 512 * 1024 * 1024 : 64 * 1024 * 1024;
    if (archive_entry_filetype(entry) != AE_IFREG || archive_entry_symlink(entry) || archive_entry_hardlink(entry)
        || expected < 0 || expected > limit) return NO;
    if (![NSFileManager.defaultManager createDirectoryAtURL:output.URLByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSOutputStream *stream = [NSOutputStream outputStreamWithURL:output append:NO];
    [stream open];
    uint8_t buffer[65536];
    la_ssize_t count;
    NSUInteger total = 0;
    BOOL success = YES;
    while ((count = archive_read_data(archive, buffer, sizeof(buffer))) > 0) {
        total += count;
        if (total > limit || total > expected) { success = NO; break; }
        NSInteger offset = 0;
        while (offset < count) {
            NSInteger written = [stream write:buffer + offset maxLength:count - offset];
            if (written <= 0) { success = NO; break; }
            offset += written;
        }
        if (!success) break;
    }
    [stream close];
    return success && count == 0 && total == expected && !stream.streamError;
}

static BOOL LCRecoveryExtract(NSURL *zip, NSDictionary<NSString *, NSURL *> *files, NSSet<NSString *> *forbidden, NSError **error) {
    struct archive *archive = archive_read_new();
    archive_read_support_format_zip(archive);
    BOOL success = archive_read_open_filename(archive, zip.fileSystemRepresentation, 65536) == ARCHIVE_OK;
    NSMutableSet *seen = [NSMutableSet set];
    struct archive_entry *entry;
    int status = ARCHIVE_FATAL;
    while (success && (status = archive_read_next_header(archive, &entry)) == ARCHIVE_OK) {
        const char *raw = archive_entry_pathname(entry);
        NSString *name = raw ? [NSString stringWithUTF8String:raw] : nil;
        if (!name || [forbidden containsObject:name]) { success = NO; break; }
        NSURL *output = files[name];
        if (!output) { archive_read_data_skip(archive); continue; }
        if ([seen containsObject:name] || !LCRecoveryReadFile(archive, entry, output)) { success = NO; break; }
        [seen addObject:name];
    }
    archive_read_free(archive);
    success = success && status == ARCHIVE_EOF && seen.count == files.count;
    if (!success && error) *error = LCRecoveryError(@"恢复 ZIP 不完整、重复或损坏，原备份未被替换。");
    return success;
}

static NSString *LCRecoveryRenderInstaller(NSString *script, NSDictionary *receipt) {
    NSDictionary *tokens = @{@"__BUILD__": receipt[@"build"], @"__IPA_SHA256__": receipt[@"ipaSHA256"],
                              @"__CORE_SHA256__": receipt[@"bootstrapSHA256"]};
    for (NSString *token in tokens) script = [script stringByReplacingOccurrencesOfString:token withString:tokens[token]];
    return script;
}

static BOOL LCRecoveryCheckSums(NSURL *directory, NSDictionary<NSString *, NSString *> *expected, NSError **error) {
    NSString *text = [NSString stringWithContentsOfURL:[directory URLByAppendingPathComponent:@"SHA256SUMS"]
                                            encoding:NSUTF8StringEncoding error:error];
    if (!text) return NO;
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (!line.length) continue;
        NSArray *parts = [line componentsSeparatedByString:@"  "];
        if (parts.count != 2 || ![expected[parts[1]] isEqualToString:parts[0]] || [seen containsObject:parts[1]]) return NO;
        [seen addObject:parts[1]];
    }
    return seen.count == expected.count;
}

static NSDictionary *LCRecoveryUnpackPackage(NSURL *zip, NSURL *directory, NSError **error) {
    NSDictionary *names = @{@"assets/LiveContainer+SideStore+SideInstaller.ipa": LCRecoveryIPA,
                            @"assets/siboot-aarch64": @"siboot-aarch64", @"install.sh": @"install.sh",
                            @"install-local.sh": @"install-local.sh", @"SHA256SUMS": @"SHA256SUMS"};
    NSMutableDictionary *entries = [NSMutableDictionary dictionary];
    for (NSString *name in names) entries[[@"siboot-local/" stringByAppendingString:name]] = [directory URLByAppendingPathComponent:names[name]];
    if (!LCRecoveryExtract(zip, entries, nil, error)) return nil;
    NSURL *ipa = [directory URLByAppendingPathComponent:LCRecoveryIPA];
    NSURL *metadata = [directory URLByAppendingPathComponent:@"metadata"];
    NSDictionary *ipaFiles = @{@"Payload/LiveContainer.app/Info.plist": [metadata URLByAppendingPathComponent:@"Info.plist"],
        @"Payload/LiveContainer.app/Recovery/install.sh": [metadata URLByAppendingPathComponent:@"install.sh"],
        @"Payload/LiveContainer.app/Recovery/install-local.sh": [metadata URLByAppendingPathComponent:@"install-local.sh"]};
    if (!LCRecoveryExtract(ipa, ipaFiles, [NSSet setWithObject:@"Payload/LiveContainer.app/Recovery/siboot-aarch64"], error)) return nil;
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[metadata URLByAppendingPathComponent:@"Info.plist"]];
    NSString *ipaHash = LCRecoveryHash(ipa, error);
    NSString *coreHash = LCRecoveryHash([directory URLByAppendingPathComponent:@"siboot-aarch64"], error);
    if (!LCRecoveryValidBuild(info[@"CFBundleVersion"]) || [info[@"LCRecoveryFormatVersion"] intValue] != 2
        || !LCRecoveryValidRevision(info[@"LCRecoveryPackageRevision"])
        || !ipaHash || !coreHash || ![coreHash isEqualToString:info[@"LCRecoveryBootstrapSHA256"]]) {
        if (error) *error = LCRecoveryError(@"恢复工具与 IPA 版本不匹配，原备份未被替换。");
        return nil;
    }
    NSDictionary *receipt = @{@"build": info[@"CFBundleVersion"], @"packageRevision": info[@"LCRecoveryPackageRevision"], @"ipaSHA256": ipaHash,
                              @"bootstrapSHA256": coreHash, @"format": @2, @"kind": @"complete-zip"};
    NSString *template = [NSString stringWithContentsOfURL:[metadata URLByAppendingPathComponent:@"install.sh"] encoding:NSUTF8StringEncoding error:error];
    NSString *installer = [NSString stringWithContentsOfURL:[directory URLByAppendingPathComponent:@"install.sh"] encoding:NSUTF8StringEncoding error:error];
    NSString *installerHash = LCRecoveryHash([directory URLByAppendingPathComponent:@"install.sh"], error);
    NSData *entry = [NSData dataWithContentsOfURL:[directory URLByAppendingPathComponent:@"install-local.sh"]];
    NSData *expectedEntry = [NSData dataWithContentsOfURL:[metadata URLByAppendingPathComponent:@"install-local.sh"]];
    NSDictionary *sums = installerHash ? @{@"install.sh": installerHash, @"assets/LiveContainer+SideStore+SideInstaller.ipa": ipaHash,
                                          @"assets/siboot-aarch64": coreHash} : @{};
    if (!template || ![installer isEqualToString:LCRecoveryRenderInstaller(template, receipt)]
        || !entry.length || ![entry isEqualToData:expectedEntry] || !LCRecoveryCheckSums(directory, sums, error)) {
        if (error) *error = LCRecoveryError(@"恢复 ZIP 的脚本或校验信息不匹配，原备份未被替换。");
        return nil;
    }
    [NSFileManager.defaultManager removeItemAtURL:metadata error:nil];
    NSMutableDictionary *result = [receipt mutableCopy];
    result[@"entrySHA256"] = LCRecoveryHash([directory URLByAppendingPathComponent:@"install-local.sh"], error);
    return result[@"entrySHA256"] ? result : nil;
}
