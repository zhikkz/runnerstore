//
//  ICTRLRunnerOverlay.m
//  LiveContainer
//
//  While the built-in iCTRL runner owns LiveContainer's process, tapping the
//  LiveContainer icon brings the XCTest runner to the front, and its window is
//  an empty XCTest shell. This page says what is running and offers the two
//  things a user wants there: go back to LiveContainer (which ends the runner),
//  or send the runner back to the background.
//
//  It is shown only after the runner has been in the background once, so the
//  first launch (XCTest bootstrap, the "Enable UI Automation" passcode prompt)
//  is left alone, and it is a separate window, never the key window.
//

@import UIKit;
#import <objc/message.h>
#import "LCSharedUtils.h"
#import "../LiveContainer/utils.h"
#import "Localization.h"

static UIWindow *LCICTRLOverlayWindow;
static BOOL LCICTRLWasInBackground = NO;

static void LCICTRLHideOverlay(void) {
    LCICTRLOverlayWindow.hidden = YES;
    LCICTRLOverlayWindow = nil;
}

static void LCICTRLSuspendToHomeScreen(void) {
    LCICTRLHideOverlay();
    UIApplication *app = UIApplication.sharedApplication;
    SEL suspend = NSSelectorFromString(@"suspend");
    if ([app respondsToSelector:suspend]) {
        ((void (*)(id, SEL))objc_msgSend)(app, suspend);
    }
}

static void LCICTRLReturnToLiveContainer(void) {
    // Next launch of this process is LiveContainer's own UI. The runner keeps
    // its paired keys and settings in Documents/iCTRLRunner, so starting it
    // again later needs no re-pairing.
    NSUserDefaults *ud = NSUserDefaults.lcUserDefaults;
    [ud removeObjectForKey:@"selected"];
    [ud removeObjectForKey:@"selectedContainer"];
    [ud removeObjectForKey:@"launchAppUrlScheme"];
    [ud setBool:NO forKey:@"LCOpenSideStore"];
    [ud synchronize];
    [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithClassicMode:0];
}

static UIButton *LCICTRLMakeButton(NSString *title, BOOL prominent, void (^handler)(void)) {
    UIButtonConfiguration *config = prominent ? [UIButtonConfiguration filledButtonConfiguration]
                                              : [UIButtonConfiguration grayButtonConfiguration];
    config.title = title;
    config.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    config.buttonSize = UIButtonConfigurationSizeLarge;
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        handler();
    }]];
    return button;
}

static void LCICTRLShowOverlay(UIWindowScene *scene) {
    if (LCICTRLOverlayWindow || !scene) {
        return;
    }

    UIViewController *vc = [UIViewController new];
    UIView *root = vc.view;
    root.backgroundColor = UIColor.systemBackgroundColor;

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"dot.radiowaves.left.and.right"]];
    icon.tintColor = UIColor.systemGreenColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:56 weight:UIImageSymbolWeightRegular];

    UILabel *title = [UILabel new];
    title.text = @"lc.ictrl.overlay.title".loc;
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    title.adjustsFontForContentSizeCategory = YES;
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 0;

    UILabel *message = [UILabel new];
    message.text = @"lc.ictrl.overlay.message".loc;
    message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    message.adjustsFontForContentSizeCategory = YES;
    message.textColor = UIColor.secondaryLabelColor;
    message.textAlignment = NSTextAlignmentCenter;
    message.numberOfLines = 0;

    UIButton *keepRunning = LCICTRLMakeButton(@"lc.ictrl.overlay.keepRunning".loc, YES, ^{
        LCICTRLSuspendToHomeScreen();
    });
    __weak UIViewController *weakVC = vc;
    UIButton *backToLC = LCICTRLMakeButton(@"lc.ictrl.overlay.backToLC".loc, NO, ^{
        UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"lc.ictrl.overlay.backToLC".loc
                                                                         message:@"lc.ictrl.overlay.backToLCConfirm".loc
                                                                  preferredStyle:UIAlertControllerStyleAlert];
        [confirm addAction:[UIAlertAction actionWithTitle:@"lc.ictrl.overlay.stopRunner".loc style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            LCICTRLReturnToLiveContainer();
        }]];
        [confirm addAction:[UIAlertAction actionWithTitle:@"lc.common.cancel".loc style:UIAlertActionStyleCancel handler:nil]];
        [weakVC presentViewController:confirm animated:YES completion:nil];
    });

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, message, keepRunning, backToLC]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 16;
    [stack setCustomSpacing:28 afterView:message];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerYAnchor constraintEqualToAnchor:root.safeAreaLayoutGuide.centerYAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:root.readableContentGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:root.readableContentGuide.trailingAnchor constant:-16],
    ]];

    UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelNormal + 10;
    window.rootViewController = vc;
    // visible but never key: the runner's own window keeps that role
    window.hidden = NO;
    LCICTRLOverlayWindow = window;
}

static UIWindowScene *LCICTRLSceneFromNotification(NSNotification *note) {
    if ([note.object isKindOfClass:UIWindowScene.class]) {
        return note.object;
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

__attribute__((constructor))
static void LCICTRLRunnerOverlayInit(void) {
    if (!NSUserDefaults.isICTRLRunner) {
        return;
    }
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:UISceneDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        LCICTRLWasInBackground = YES;
        LCICTRLHideOverlay();
    }];
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        LCICTRLWasInBackground = YES;
        LCICTRLHideOverlay();
    }];
    [nc addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if (LCICTRLWasInBackground) {
            LCICTRLShowOverlay(LCICTRLSceneFromNotification(note));
        }
    }];
}
