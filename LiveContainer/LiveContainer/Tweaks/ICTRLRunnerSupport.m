//
//  ICTRLRunnerSupport.m
//  LiveContainer
//
//  Built-in iCTRL runner (https://github.com/OpenMinis/iCTRL).
//
//  The iCTRL automation engine is an XCUITest runner: Xcode's prebuilt
//  XCTRunner stub plus a test bundle (iCTRLUITests.xctest) in its PlugIns
//  folder. LiveContainer runs it like the built-in SideStore: in its own
//  process, as a guest whose main() is called by LCBootstrap.
//
//  The IPA ships the runner in three pieces, all directly in
//  LiveContainer.app/Frameworks so that every installer (SideStore, AltStore,
//  iLoader, Sideloadly, ...) signs them with the same certificate as
//  LiveContainer itself:
//
//    Frameworks/iCTRLRunnerApp.framework   the runner app (stub dylibified)
//    Frameworks/iCTRLUITests.framework     the .xctest bundle, renamed
//    Frameworks/libXCTCompatShim.dylib     iCTRL's compat shim for old XCTest
//
//  Many signers never sign a nested .xctest, which makes a runner crash at
//  launch, so the test bundle is not shipped in its natural place. Before
//  each launch the pieces are copied (once per build) into a writable
//  runner bundle with the layout XCTest expects:
//
//    <LC home>/Library/iCTRLRunner/iCTRLUITests-Runner.app/
//        iCTRLUITests-Runner -> <LiveContainer.app>/Frameworks/iCTRLRunnerApp.framework/iCTRLUITests-Runner
//        Info.plist, LCAppInfo.plist, icons
//        Frameworks/libXCTCompatShim.dylib
//        PlugIns/iCTRLUITests.xctest/      (byte-identical copy)
//
//  iOS checks a bundle executable's signature against the Info.plist next to
//  it (the signature holds its hash). The runner bundle's Info.plist gets
//  LiveContainer's real bundle identifier here, so whatever XCTest,
//  testmanagerd or LaunchServices ask about "this app" matches the process
//  that is actually running; a copied executable would then be rejected
//  ("code signature invalid"). The executable is therefore a symlink: the
//  kernel validates the installer-signed file in its own, untouched bundle.
//  The test bundle is copied without any change, so its signature holds too.
//

#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>
#import "utils.h"
#import "Tweaks.h"

NSString* const LCICTRLRunnerSelectedName = @"builtinICTRLRunner";
static NSString* const kRunnerAppFramework = @"iCTRLRunnerApp.framework";
static NSString* const kRunnerTestFramework = @"iCTRLUITests.framework";
static NSString* const kRunnerCompatShim = @"libXCTCompatShim.dylib";

static NSString* LCICTRLFileStamp(NSString* path) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) {
        return @"-";
    }
    return [NSString stringWithFormat:@"%lld.%ld:%lld",
            (long long)st.st_mtimespec.tv_sec, (long)st.st_mtimespec.tv_nsec, (long long)st.st_size];
}

static BOOL LCICTRLSetBundleIdentifier(NSString* infoPlistPath, NSString* bundleId, NSString** errorOut) {
    NSMutableDictionary* info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPlistPath];
    if (!info) {
        *errorOut = [NSString stringWithFormat:@"Unable to read %@", infoPlistPath];
        return NO;
    }
    if ([info[@"CFBundleIdentifier"] isEqualToString:bundleId]) {
        return YES;
    }
    info[@"CFBundleIdentifier"] = bundleId;
    if (![info writeBinToFile:infoPlistPath atomically:YES]) {
        *errorOut = [NSString stringWithFormat:@"Unable to write %@", infoPlistPath];
        return NO;
    }
    return YES;
}

NSString* LCICTRLRunnerBundlePath(NSString* hostAppPath) {
    return [hostAppPath stringByAppendingPathComponent:[@"Frameworks" stringByAppendingPathComponent:kRunnerAppFramework]];
}

NSString* LCICTRLRunnerPrepareBundle(NSString* hostAppPath, NSString* bundleId, NSString** errorOut) {
    NSFileManager* fm = NSFileManager.defaultManager;
    NSString* frameworks = [hostAppPath stringByAppendingPathComponent:@"Frameworks"];
    NSString* srcApp = [frameworks stringByAppendingPathComponent:kRunnerAppFramework];
    NSString* srcTest = [frameworks stringByAppendingPathComponent:kRunnerTestFramework];
    NSString* srcShim = [frameworks stringByAppendingPathComponent:kRunnerCompatShim];

    NSDictionary* appInfo = [NSDictionary dictionaryWithContentsOfFile:[srcApp stringByAppendingPathComponent:@"Info.plist"]];
    NSDictionary* testInfo = [NSDictionary dictionaryWithContentsOfFile:[srcTest stringByAppendingPathComponent:@"Info.plist"]];
    NSString* appExec = appInfo[@"CFBundleExecutable"];
    NSString* testExec = testInfo[@"CFBundleExecutable"];
    if (![appExec isKindOfClass:NSString.class] || ![testExec isKindOfClass:NSString.class] ||
        ![fm fileExistsAtPath:[srcApp stringByAppendingPathComponent:appExec]] ||
        ![fm fileExistsAtPath:[srcTest stringByAppendingPathComponent:testExec]]) {
        *errorOut = @"This LiveContainer build has no complete iCTRL runner (Frameworks/iCTRLRunnerApp.framework or Frameworks/iCTRLUITests.framework is missing). Reinstall the LiveContainer+SideStore+iCTRL IPA.";
        return nil;
    }
    if (!bundleId.length) {
        *errorOut = @"Unable to determine LiveContainer's bundle identifier.";
        return nil;
    }

    const char* lcHome = getenv("LC_HOME_PATH");
    NSString* root = [@(lcHome ? lcHome : NSHomeDirectory().fileSystemRepresentation) stringByAppendingPathComponent:@"Library/iCTRLRunner"];
    NSString* destApp = [root stringByAppendingPathComponent:[appExec stringByAppendingPathExtension:@"app"]];
    NSString* destTest = [destApp stringByAppendingPathComponent:[@"PlugIns" stringByAppendingPathComponent:[testExec stringByAppendingPathExtension:@"xctest"]]];
    NSString* stampPath = [root stringByAppendingPathComponent:@"bundle.stamp"];

    // Rebuild only when the shipped pieces (i.e. LiveContainer itself) changed.
    // v2: executable linked, not copied. The host path is in the stamp since
    // the link points into the app bundle, which moves when it is reinstalled.
    NSString* stamp = [@[
        @"v2",
        bundleId,
        srcApp,
        LCICTRLFileStamp([srcApp stringByAppendingPathComponent:appExec]),
        LCICTRLFileStamp([srcApp stringByAppendingPathComponent:@"Info.plist"]),
        LCICTRLFileStamp([srcApp stringByAppendingPathComponent:@"LCAppInfo.plist"]),
        LCICTRLFileStamp([srcTest stringByAppendingPathComponent:testExec]),
        LCICTRLFileStamp([srcTest stringByAppendingPathComponent:@"Info.plist"]),
        LCICTRLFileStamp(srcShim),
    ] componentsJoinedByString:@"|"];
    NSString* oldStamp = [NSString stringWithContentsOfFile:stampPath encoding:NSUTF8StringEncoding error:nil];
    if ([oldStamp isEqualToString:stamp] &&
        [fm fileExistsAtPath:[destApp stringByAppendingPathComponent:appExec]] &&
        [fm fileExistsAtPath:[destTest stringByAppendingPathComponent:testExec]]) {
        return destApp;
    }

    NSError* error = nil;
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* tmpApp = [root stringByAppendingPathComponent:@"Building.app"];
    [fm removeItemAtPath:tmpApp error:nil];

    if (![fm copyItemAtPath:srcApp toPath:tmpApp error:&error]) {
        *errorOut = [NSString stringWithFormat:@"Unable to copy the iCTRL runner: %@", error.localizedDescription];
        return nil;
    }
    // See the top of this file: the signature of a copy would not match the
    // Info.plist changed below.
    NSString* tmpExec = [tmpApp stringByAppendingPathComponent:appExec];
    [fm removeItemAtPath:tmpExec error:nil];
    if (![fm createSymbolicLinkAtPath:tmpExec withDestinationPath:[srcApp stringByAppendingPathComponent:appExec] error:&error]) {
        [fm removeItemAtPath:tmpApp error:nil];
        *errorOut = [NSString stringWithFormat:@"Unable to link the iCTRL runner: %@", error.localizedDescription];
        return nil;
    }
    NSString* tmpTest = [tmpApp stringByAppendingPathComponent:[@"PlugIns" stringByAppendingPathComponent:[testExec stringByAppendingPathExtension:@"xctest"]]];
    [fm createDirectoryAtPath:tmpTest.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (![fm copyItemAtPath:srcTest toPath:tmpTest error:&error]) {
        [fm removeItemAtPath:tmpApp error:nil];
        *errorOut = [NSString stringWithFormat:@"Unable to copy the iCTRL test bundle: %@", error.localizedDescription];
        return nil;
    }
    if ([fm fileExistsAtPath:srcShim]) {
        NSString* tmpFrameworks = [tmpApp stringByAppendingPathComponent:@"Frameworks"];
        [fm createDirectoryAtPath:tmpFrameworks withIntermediateDirectories:YES attributes:nil error:nil];
        if (![fm copyItemAtPath:srcShim toPath:[tmpFrameworks stringByAppendingPathComponent:kRunnerCompatShim] error:&error]) {
            [fm removeItemAtPath:tmpApp error:nil];
            *errorOut = [NSString stringWithFormat:@"Unable to copy %@: %@", kRunnerCompatShim, error.localizedDescription];
            return nil;
        }
    }

    // The runner reports the identifier LiveContainer runs under. Only the
    // runner bundle's Info.plist changes: its executable is the link above.
    // The test bundle's Info.plist is covered by the test bundle's signature.
    if (!LCICTRLSetBundleIdentifier([tmpApp stringByAppendingPathComponent:@"Info.plist"], bundleId, errorOut)) {
        [fm removeItemAtPath:tmpApp error:nil];
        return nil;
    }

    [fm removeItemAtPath:destApp error:nil];
    if (![fm moveItemAtPath:tmpApp toPath:destApp error:&error]) {
        [fm removeItemAtPath:tmpApp error:nil];
        *errorOut = [NSString stringWithFormat:@"Unable to install the iCTRL runner bundle: %@", error.localizedDescription];
        return nil;
    }
    [stamp writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSLog(@"[LC] iCTRL runner bundle prepared at %@", destApp);
    return destApp;
}

// A device runner has its XCTest frameworks stripped and links the ones in
// the Developer Disk Image, which only exist while a DDI is mounted; without
// one dlopen fails with a dyld error that says nothing about the DDI. Same
// probe as iCTRL's DeveloperDiskImage.swift. A runner that embeds XCTest
// itself (simulator builds, unstripped Xcode builds) needs no DDI.
NSString* LCICTRLRunnerCheckDeveloperDiskImage(NSString* runnerBundlePath) {
    NSFileManager* fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:[runnerBundlePath stringByAppendingPathComponent:@"Frameworks/XCTest.framework"]]) {
        return nil;
    }
    NSArray<NSString*>* frameworkPaths = @[
        @"/private/preboot/Cryptexes/OS/System/Developer/Library/Frameworks/XCTest.framework",
        @"/System/Developer/Library/Frameworks/XCTest.framework",
        @"/Developer/Library/Frameworks/XCTest.framework",
    ];
    for (NSString* path in frameworkPaths) {
        if ([fm fileExistsAtPath:path]) {
            return nil;
        }
    }
    return @"The Developer Disk Image is not mounted, so the iCTRL runner cannot start (XCTest.framework is missing). A reboot unmounts it.\n\nMount it with StikDebug, the iCTRL app or Xcode, then tap the iCTRL button again.";
}

// The runner has no screen and puts itself in the background as soon as it
// launches, so a failure while it starts (XCTest refusing the test bundle, a
// library missing from the Developer Disk Image, ...) looks like LiveContainer
// simply closing. Keep what it prints during its first minute and a half in
// Library/Logs/runner-startup.log of its home and, if it exits in that time
// without having started its server, leave that output as LiveContainer's
// launch error, which the LiveContainer UI shows the next time it opens.
static const CFTimeInterval kStartupWindow = 90;
static NSString* LCICTRLStartupLogPath;
static CFAbsoluteTime LCICTRLStartTime;

static void LCICTRLReportEarlyExit(void) {
    if (!LCICTRLStartupLogPath || CFAbsoluteTimeGetCurrent() - LCICTRLStartTime > kStartupWindow) {
        return;
    }
    fflush(stdout);
    fflush(stderr);
    NSString* output = [NSString stringWithContentsOfFile:LCICTRLStartupLogPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
    if ([output containsString:@"iCTRL server ready"]) {
        // started fine and was stopped on purpose (Stop Server)
        return;
    }
    if (output.length > 3000) {
        output = [@"…\n" stringByAppendingString:[output substringFromIndex:output.length - 3000]];
    }
    NSString* message = [NSString stringWithFormat:@"The iCTRL runner exited while starting, before its server was up.\n\nIts output (also in Files › LiveContainer › iCTRLRunner › Library › Logs › runner-startup.log):\n\n%@",
                         output.length ? output : @"(nothing)"];
    [NSUserDefaults.lcUserDefaults setObject:message forKey:@"error"];
    [NSUserDefaults.lcUserDefaults synchronize];
}

void LCICTRLRunnerCaptureStartup(NSString* homePath) {
    NSString* logDir = [homePath stringByAppendingPathComponent:@"Library/Logs"];
    [NSFileManager.defaultManager createDirectoryAtPath:logDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* logPath = [logDir stringByAppendingPathComponent:@"runner-startup.log"];
    int fd = open(logPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        return;
    }
    NSString* header = [NSString stringWithFormat:@"iCTRL runner started by LiveContainer at %@\n", NSDate.date];
    write(fd, header.UTF8String, strlen(header.UTF8String));

    fflush(stdout);
    fflush(stderr);
    int savedOut = dup(STDOUT_FILENO);
    int savedErr = dup(STDERR_FILENO);
    dup2(fd, STDOUT_FILENO);
    dup2(fd, STDERR_FILENO);
    close(fd);
    setvbuf(stdout, NULL, _IOLBF, 0);
    // NSLog (XCTest reports bundle load failures with it) goes to stderr too
    setenv("CFLOG_FORCE_STDERR", "1", 1);

    LCICTRLStartupLogPath = logPath;
    LCICTRLStartTime = CFAbsoluteTimeGetCurrent();
    atexit(LCICTRLReportEarlyExit);

    // The window is over once the main run loop has run for that long; give
    // the output back so the file stays small.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStartupWindow * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        fflush(stdout);
        fflush(stderr);
        if (savedOut >= 0) { dup2(savedOut, STDOUT_FILENO); close(savedOut); }
        if (savedErr >= 0) { dup2(savedErr, STDERR_FILENO); close(savedErr); }
    });
}
