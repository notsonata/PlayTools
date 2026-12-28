//
//  UnrealRenderSize.m
//  PlayTools
//
//  Lets Unreal Engine games render at a chosen height (for example 4K) on the Mac.
//  PlayCover writes the Unreal config overrides; this file makes the game's own view follow
//  them: it swizzles FIOSView's render size methods and keeps its Metal view from going
//  below the screen's native scale. Objective-C method swizzles only; inert unless the
//  per-game unrealRenderHeight setting is above 0 and the game has a FIOSView class.
//
// Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#include <math.h>
#include <stdatomic.h>
#include <string.h>
#import <PlayTools/PlayTools-Swift.h>

typedef NS_ENUM(NSInteger, UnrealSwizzleResult) {
    UnrealSwizzleResultReplaced,
    UnrealSwizzleResultClassMissing,
    UnrealSwizzleResultMethodMissing,
    UnrealSwizzleResultSignatureMismatch,
    UnrealSwizzleResultAlreadyInstalled
};

// UNREAL-SWIZZLE-BEGIN (the standalone check in the notes extracts this block)

static BOOL UnrealSignatureMatches(Method method, const char *result, NSArray<NSString *> *arguments) {
    const char *types = method_getTypeEncoding(method);
    if (types == NULL) {
        return NO;
    }
    // NSMethodSignature throws on encodings it cannot parse; an unreadable one counts as a mismatch
    @try {
        NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:types];
        if (signature == nil || strcmp(signature.methodReturnType, result) != 0
            || signature.numberOfArguments != arguments.count + 2) {
            return NO;
        }
        for (NSUInteger index = 0; index < arguments.count; index++) {
            const char *actual = [signature getArgumentTypeAtIndex:index + 2];
            if (actual == NULL || strcmp(actual, arguments[index].UTF8String) != 0) {
                return NO;
            }
        }
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

/// Replaces an instance method only when it exists and its return and argument types are exactly the
/// expected ones. Otherwise nothing changes. `previous` receives the implementation that was in place.
static UnrealSwizzleResult UnrealSwizzleChecked(Class cls, SEL selector, IMP replacement, IMP *previous,
                                                const char *returnType, NSArray<NSString *> *arguments) {
    if (cls == Nil) {
        return UnrealSwizzleResultClassMissing;
    }
    Method method = class_getInstanceMethod(cls, selector);
    if (method == NULL) {
        return UnrealSwizzleResultMethodMissing;
    }
    if (!UnrealSignatureMatches(method, returnType, arguments)) {
        return UnrealSwizzleResultSignatureMismatch;
    }
    IMP original = method_getImplementation(method);
    if (original == replacement || *previous != NULL) {
        return UnrealSwizzleResultAlreadyInstalled;
    }
    *previous = original;
    class_replaceMethod(cls, selector, replacement, method_getTypeEncoding(method));
    return UnrealSwizzleResultReplaced;
}

// UNREAL-SWIZZLE-END

static os_log_t UnrealLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("io.playcover.playtools", "unreal-render"); });
    return log;
}

static IMP previousCalculate, previousUpdate, previousSetScale;
static Class unrealViewClass;
static CGFloat targetHeight;
static _Atomic(int) calculateCount, updateCount, raisedCount;

/// Target height by the aspect ratio of the given size, with an even width. Zero when the size is unusable.
static CGSize UnrealTargetSize(CGSize basis) {
    if (!isfinite(basis.width) || !isfinite(basis.height) || basis.width < 1 || basis.height < 1) {
        return CGSizeZero;
    }
    CGFloat width = 2 * round(targetHeight * (basis.width / basis.height) / 2);
    if (width < 2 || width > 16384) {
        return CGSizeZero;
    }
    return CGSizeMake(width, targetHeight);
}

static void UnrealCalculate(id view, SEL cmd, int width, int height) {
    ((void (*)(id, SEL, int, int))previousCalculate)(view, cmd, width, height);
    if (width <= 0 || height <= 0) {
        return;
    }
    // The view's bounds are the aspect ratio the game will draw into; off the main thread fall back to
    // the arguments, which describe the same screen
    CGSize basis = NSThread.isMainThread ? ((UIView *)view).bounds.size : CGSizeMake(width, height);
    CGSize size = UnrealTargetSize(basis);
    if (CGSizeEqualToSize(size, CGSizeZero)) {
        size = UnrealTargetSize(CGSizeMake(width, height));
    }
    if (CGSizeEqualToSize(size, CGSizeZero)) {
        return;
    }
    ((void (*)(id, SEL, CGSize))objc_msgSend)(view, sel_registerName("setViewSize:"), size);
    if (atomic_fetch_add(&calculateCount, 1) == 0) {
        os_log(UnrealLog(), "render size set to %.0fx%.0f (from %dx%d)", size.width, size.height, width, height);
    }
}

static void UnrealUpdate(id view, SEL cmd, unsigned width, unsigned height) {
    if (width && height) {
        // The incoming size has the aspect ratio of the render surface; no UIKit access, this can run off
        // the main thread
        CGSize size = UnrealTargetSize(CGSizeMake(width, height));
        if (!CGSizeEqualToSize(size, CGSizeZero)) {
            width = (unsigned)size.width;
            height = (unsigned)size.height;
            atomic_fetch_add(&updateCount, 1);
        }
    }
    ((void (*)(id, SEL, unsigned, unsigned))previousUpdate)(view, cmd, width, height);
}

/// Unreal picks its own view scale from device tables (r.MobileContentScaleFactor gave 1.5 on a 2x Mac),
/// which blurs everything. The Unreal view never goes below the screen's native scale. That value comes
/// through UIScreen, so a scale PlayTools fakes for the screen is the one respected here.
static void UnrealSetContentScale(UIView *self, SEL cmd, CGFloat scale) {
    CGFloat wanted = scale;
    if (isfinite(scale) && scale > 0 && [self isKindOfClass:unrealViewClass]
        && [self.layer isKindOfClass:CAMetalLayer.class]) {
        UIScreen *screen = self.window.screen ?: UIScreen.mainScreen;
        CGFloat native = screen.nativeScale;
        if (isfinite(native) && native > scale) {
            wanted = native;
        }
        if (wanted != scale && atomic_fetch_add(&raisedCount, 1) == 0) {
            os_log(UnrealLog(), "view scale %.2f raised to %.2f", scale, wanted);
        }
    }
    ((void (*)(id, SEL, CGFloat))previousSetScale)(self, cmd, wanted);
}

static const char *UnrealResultName(UnrealSwizzleResult result) {
    switch (result) {
        case UnrealSwizzleResultReplaced: return "installed";
        case UnrealSwizzleResultClassMissing: return "class missing";
        case UnrealSwizzleResultMethodMissing: return "method missing";
        case UnrealSwizzleResultSignatureMismatch: return "type mismatch";
        case UnrealSwizzleResultAlreadyInstalled: return "already installed";
    }
    return "unknown";
}

static BOOL UnrealInstall(void) {
    Class cls = objc_lookUpClass("FIOSView");
    if (cls == Nil || ![cls isSubclassOfClass:UIView.class]) {
        return NO;
    }
    Method setter = class_getInstanceMethod(cls, sel_registerName("setViewSize:"));
    if (setter == NULL || !UnrealSignatureMatches(setter, @encode(void), @[@(@encode(CGSize))])) {
        os_log(UnrealLog(), "FIOSView.setViewSize: not usable, render size left alone");
        return NO;
    }
    unrealViewClass = cls;
    UnrealSwizzleResult calculate = UnrealSwizzleChecked(cls, sel_registerName("CalculateContentScaleFactor:ScreenHeight:"),
        (IMP)UnrealCalculate, &previousCalculate, @encode(void), @[@(@encode(int)), @(@encode(int))]);
    if (calculate != UnrealSwizzleResultReplaced) {
        os_log(UnrealLog(), "CalculateContentScaleFactor:ScreenHeight: %{public}s, render size left alone",
               UnrealResultName(calculate));
        return NO;
    }
    UnrealSwizzleResult update = UnrealSwizzleChecked(cls, sel_registerName("UpdateRenderWidth:andHeight:"),
        (IMP)UnrealUpdate, &previousUpdate, @encode(void), @[@(@encode(unsigned)), @(@encode(unsigned))]);
    UnrealSwizzleResult scale = UnrealSwizzleChecked(UIView.class, @selector(setContentScaleFactor:),
        (IMP)UnrealSetContentScale, &previousSetScale, @encode(void), @[@(@encode(CGFloat))]);
    os_log(UnrealLog(), "target height %.0f; CalculateContentScaleFactor: %{public}s, UpdateRenderWidth: %{public}s, "
           "scale guard %{public}s", targetHeight, UnrealResultName(calculate), UnrealResultName(update),
           UnrealResultName(scale));
    return YES;
}

__attribute__((visibility("hidden")))
@interface UnrealRenderSizeLoader : NSObject
@end

@implementation UnrealRenderSizeLoader

+ (void)load {
    NSInteger height = PlaySettings.shared.unrealRenderHeight;
    if (height < 240 || height > 8192) {
        return;
    }
    targetHeight = (CGFloat)height;
    if (UnrealInstall()) {
        return;
    }
    // Not an Unreal game, or its classes are not registered yet. Look once more when the app has launched;
    // a game without FIOSView stays untouched.
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                    object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (previousCalculate == NULL) {
            UnrealInstall();
        }
    }];
}

@end
