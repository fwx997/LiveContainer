"""Run the upstream PKCS#12 parser and Security signer on native macOS APIs."""
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "LiveContainerSwiftUI/codesign"

PROGRAM = r'''
#import <Foundation/Foundation.h>
#import "CodeSigner.h"
#import "LiveContainerSwiftUI-Swift.h"
int main(int argc, char **argv) { @autoreleasepool {
    NSCAssert(argc == 5, @"fixture arguments");
    NSData *p12 = [NSData dataWithContentsOfFile:@(argv[1])];
    NSString *password = @(argv[2]);
    NSError *error = nil;
    LCCertWrapper *certificate = [LCCertWrapper certificateWithPKCS12Data:p12 password:password error:&error];
    NSCAssert(certificate && !error, @"Certificate import failed: %@", error);
    NSCAssert([certificate.organizationalUnit isEqualToString:@"TEAMTEST01"], @"Wrong team");
    NSCAssert(certificate.notValidAfter.timeIntervalSinceNow > 0, @"Wrong expiry");
    NSCAssert(![LCPKCS12Parser identityWithData:p12 password:@"wrong-password" error:&error], @"Wrong password accepted");
    if (!password.length) {
        NSCAssert([LCCertWrapper certificateWithPKCS12Data:p12 password:@"store-password" error:nil], @"Empty-password store fallback failed");
    }
    NSCAssert(![LCCertWrapper certificateWithPKCS12Data:[NSData data] password:password error:&error], @"Empty file accepted");
    NSURL *file = [NSURL fileURLWithPath:@(argv[3])];
    NSData *entitlements = [NSData dataWithContentsOfFile:@(argv[4])];
    NSCAssert([SecuritySigner adhocSignMachOAtPath:file bundleId:@"test.security.fixture" entitlementData:entitlements], @"Adhoc signing failed");
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL signedOK = NO;
    [SecuritySigner signWithFileURLs:@[file] key:p12 pass:password completionHandler:^(BOOL success, NSError *signError) {
        signedOK = success;
        if (!success) NSLog(@"Signing failed: %@", signError);
        dispatch_semaphore_signal(done);
    }];
    NSCAssert(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)) == 0, @"Signing timed out");
    NSCAssert(signedOK, @"CMS signing failed");
    puts("PKCS12 import, team, expiry, password rejection and both signatures passed");
} return 0; }
'''


def run(*args, cwd=None, timeout=120):
    result = subprocess.run(list(map(str, args)), cwd=cwd, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise AssertionError(f"{args[0]} failed ({result.returncode}):\n{result.stdout}\n{result.stderr}")
    return result.stdout.strip()


def build_harness(work):
    pin = json.loads((ROOT / "LiveContainer.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"][0]
    dependency = work / "swift-asn1"
    run("git", "init", dependency)
    run("git", "-C", dependency, "fetch", "--depth=1", pin["location"], pin["state"]["revision"])
    run("git", "-C", dependency, "checkout", "--detach", "FETCH_HEAD")
    files = sorted((dependency / "Sources/SwiftASN1").rglob("*.swift"))
    run("xcrun", "swiftc", "-parse-as-library", "-emit-library", "-static", "-emit-module",
        "-module-name", "SwiftASN1", "-package-name", "swift_asn1", *files,
        "-o", work / "libSwiftASN1.a", cwd=work)
    shim = work / "Identity.h"
    shim.write_text("#import <Security/Security.h>\nSecIdentityRef _Nullable SecIdentityCreate("
                    "CFAllocatorRef _Nullable, SecCertificateRef _Nonnull, SecKeyRef _Nonnull) CF_RETURNS_RETAINED;\n")
    macho_header = work / "LCMachOUtils.h"
    macho_header.write_text("#ifndef LC_PARSE_MACHO_TEST_H\n#define LC_PARSE_MACHO_TEST_H\n"
                            "#import <Foundation/Foundation.h>\n#import <mach-o/loader.h>\n"
                            "#include <stdbool.h>\n#include <stdint.h>\n"
                            "typedef void (^LCParseMachOCallback)(const char *, struct mach_header_64 *, int, void *, uint64_t);\n"
                            "NSString *LCParseMachO(const char *path, bool readOnly, LCParseMachOCallback callback);\n#endif\n")
    macho_impl = work / "LCMachOUtils.m"
    macho_impl.write_text("""#import \"LCMachOUtils.h\"
#import <errno.h>
#import <fcntl.h>
#import <sys/mman.h>
#import <sys/stat.h>\n#import <string.h>
#import <unistd.h>

NSString *LCParseMachO(const char *path, bool readOnly, LCParseMachOCallback callback) {
    int fd = open(path, readOnly ? O_RDONLY : O_RDWR);
    if (fd < 0) return [NSString stringWithFormat:@"open failed: %s", strerror(errno)];
    struct stat info = {0};
    if (fstat(fd, &info) != 0 || info.st_size < sizeof(struct mach_header_64)) {
        close(fd);
        return @"invalid Mach-O file";
    }
    int protection = readOnly ? PROT_READ : PROT_READ | PROT_WRITE;
    int flags = readOnly ? MAP_PRIVATE : MAP_SHARED;
    void *mapped = mmap(NULL, (size_t)info.st_size, protection, flags, fd, 0);
    if (mapped == MAP_FAILED) {
        close(fd);
        return [NSString stringWithFormat:@"mmap failed: %s", strerror(errno)];
    }
    uint32_t magic = *(uint32_t *)mapped;
    if (magic != MH_MAGIC_64 && magic != MH_MAGIC) {
        munmap(mapped, (size_t)info.st_size);
        close(fd);
        return @"test harness supports thin Mach-O files only";
    }
    callback(path, (struct mach_header_64 *)mapped, fd, mapped, (uint64_t)info.st_size);
    if (!readOnly) msync(mapped, (size_t)info.st_size, MS_SYNC);
    munmap(mapped, (size_t)info.st_size);
    close(fd);
    return nil;
}
""")
    run("xcrun", "swiftc", "-parse-as-library", "-emit-library", "-static", "-emit-module", "-module-name", "LiveContainerSwiftUI",
        "-emit-objc-header-path", work / "LiveContainerSwiftUI-Swift.h", "-import-objc-header", shim,
        SOURCE / "PKCS12Parser.swift", SOURCE / "PKCS12Crypto.swift", "-I", work, "-L", work, "-lSwiftASN1",
        "-o", work / "libLCParser.a", cwd=work)
    app = work / "SignerCheck.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "check",
        "CFBundleIdentifier": "test.security.fixture", "CFBundlePackageType": "APPL", "CFBundleVersion": "1"}))
    main = work / "main.m"
    main.write_text(PROGRAM)
    binary = app / "MacOS/check"
    objects = []
    for index, source in enumerate([SOURCE / "CodeSigner.m", main, macho_impl]):
        obj = work / f"signer-{index}.o"
        run("xcrun", "clang", "-fobjc-arc", "-fblocks", "-include", macho_header,
            "-I", SOURCE, "-I", work, "-c", source, "-o", obj)
        objects.append(obj)
    run("xcrun", "swiftc", *objects, "-L", work, "-lLCParser", "-lSwiftASN1",
        "-framework", "Foundation", "-framework", "Security", "-o", binary)
    return binary


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "Native Apple security APIs are required")
class SecuritySignerTests(unittest.TestCase):
    def test_import_and_sign_with_current_and_legacy_certificates(self):
        with tempfile.TemporaryDirectory(prefix="lc-security-sign-") as directory:
            work = Path(directory)
            binary = build_harness(work)
            openssl = Path(run("brew", "--prefix", "openssl@3")) / "bin/openssl"
            code = work / "sample.c"
            code.write_text("int sample(void) { return 42; }\n")
            original = work / "sample.dylib"
            run("xcrun", "clang", "-dynamiclib", "-arch", "arm64", code, "-o", original)
            entitlements = work / "entitlements.plist"
            entitlements.write_bytes(plistlib.dumps({"get-task-allow": True}))
            variants = [("modern", "rsa:2048", "test-password", []),
                        ("legacy", "rsa:2048", "test-password", ["-legacy"]),
                        ("empty", "rsa:2048", "", []),
                        ("elliptic", "ec", "test-password", [])]
            for label, kind, password, extra in variants:
                with self.subTest(label=label):
                    key, cert, p12 = [work / (label + suffix) for suffix in (".key", ".crt", ".p12")]
                    options = ["-pkeyopt", "ec_paramgen_curve:P-256"] if kind == "ec" else []
                    run(openssl, "req", "-x509", "-newkey", kind, *options, "-nodes", "-keyout", key,
                        "-out", cert, "-days", "1", "-subj", "/CN=Unit Test/OU=TEAMTEST01",
                        "-addext", "basicConstraints=critical,CA:FALSE", "-addext", "keyUsage=critical,digitalSignature",
                        "-addext", "extendedKeyUsage=codeSigning")
                    run(openssl, "pkcs12", "-export", "-inkey", key, "-in", cert, "-out", p12,
                        "-passout", "pass:" + password, *extra)
                    target = work / (label + ".dylib")
                    shutil.copy2(original, target)
                    run(binary, p12, password, target, entitlements, timeout=60)
                    run("codesign", "--verify", "--strict", target)


if __name__ == "__main__":
    unittest.main()