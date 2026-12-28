//
//  PTNativeInput.m
//  PlayTools
//

#import "PTNativeInput.h"
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <stdbool.h>

static atomic_bool mouseOn = false;
static atomic_bool keyboardOn = true;
static _Atomic(float) moveScale = 1;

static atomic_uint moveCount, buttonCount, scrollCount, keyCount;
static BOOL readsMovement, readsButtons, readsScroll, readsKeyboard;

static char movedKey, valueKey, pressedKey, scrollKey, keyboardKey;

/// Whether `handler` came from the game, not from an earlier call here
static BOOL isGameHandler(id owner, const void *key, id handler) {
    if (!handler) {
        return NO;
    }
    id installed = objc_getAssociatedObject(owner, key);
    return installed != handler && installed != NSNull.null;
}

/// Remembers the wrapper as the property returns it. If the property returns a new object on each
/// read, wrappers can't be recognized, so that handler is never wrapped twice.
static void remember(id owner, const void *key, id firstRead, id secondRead) {
    id value = firstRead == secondRead ? firstRead : NSNull.null;
    objc_setAssociatedObject(owner, key, value, OBJC_ASSOCIATION_RETAIN);
}

/// Passes presses on only while the mouse belongs to the game. A release always follows its press,
/// even if the pointer was unlocked in between, so no button stays stuck.
static GCControllerButtonValueChangedHandler wrapButton(GCControllerButtonValueChangedHandler original) {
    __block BOOL sent = NO;
    return [^(GCControllerButtonInput *button, float value, BOOL pressed) {
        if (!atomic_load(&mouseOn) && !sent) {
            return;
        }
        if (pressed && !sent) {
            atomic_fetch_add(&buttonCount, 1);
        }
        sent = pressed;
        original(button, value, pressed);
    } copy];
}

static void wrapButtonHandlers(GCControllerButtonInput *button) {
    if (!button) {
        return;
    }
    GCControllerButtonValueChangedHandler pressed = button.pressedChangedHandler;
    if (isGameHandler(button, &pressedKey, pressed)) {
        readsButtons = YES;
        button.pressedChangedHandler = wrapButton(pressed);
        remember(button, &pressedKey, button.pressedChangedHandler, button.pressedChangedHandler);
    }
    GCControllerButtonValueChangedHandler value = button.valueChangedHandler;
    if (isGameHandler(button, &valueKey, value)) {
        readsButtons = YES;
        button.valueChangedHandler = wrapButton(value);
        remember(button, &valueKey, button.valueChangedHandler, button.valueChangedHandler);
    }
}

static void wrapMouse(GCMouseInput *input) {
    if (!input) {
        return;
    }
    GCMouseMoved moved = input.mouseMovedHandler;
    if (isGameHandler(input, &movedKey, moved)) {
        readsMovement = YES;
        input.mouseMovedHandler = ^(GCMouseInput *mouse, float deltaX, float deltaY) {
            if (!atomic_load(&mouseOn)) {
                return;
            }
            atomic_fetch_add(&moveCount, 1);
            float scale = atomic_load(&moveScale);
            moved(mouse, deltaX * scale, deltaY * scale);
        };
        remember(input, &movedKey, input.mouseMovedHandler, input.mouseMovedHandler);
    }

    GCControllerDirectionPad *scroll = input.scroll;
    GCControllerDirectionPadValueChangedHandler scrolled = scroll.valueChangedHandler;
    if (isGameHandler(scroll, &scrollKey, scrolled)) {
        readsScroll = YES;
        scroll.valueChangedHandler = ^(GCControllerDirectionPad *pad, float xValue, float yValue) {
            // Zero means scrolling stopped, which the game needs even after the pointer unlocks
            BOOL stopped = xValue == 0 && yValue == 0;
            if (!atomic_load(&mouseOn) && !stopped) {
                return;
            }
            if (!stopped) {
                atomic_fetch_add(&scrollCount, 1);
            }
            scrolled(pad, xValue, yValue);
        };
        remember(scroll, &scrollKey, scroll.valueChangedHandler, scroll.valueChangedHandler);
    }

    wrapButtonHandlers(input.leftButton);
    wrapButtonHandlers(input.rightButton);
    wrapButtonHandlers(input.middleButton);
    for (GCControllerButtonInput *button in input.auxiliaryButtons) {
        wrapButtonHandlers(button);
    }
}

static void wrapKeyboard(GCKeyboardInput *input) {
    if (!input) {
        return;
    }
    GCKeyboardValueChangedHandler changed = input.keyChangedHandler;
    if (!isGameHandler(input, &keyboardKey, changed)) {
        return;
    }
    readsKeyboard = YES;
    NSMutableSet<NSNumber *> *sent = [NSMutableSet set];
    input.keyChangedHandler = ^(GCKeyboardInput *keyboard, GCControllerButtonInput *key,
                                GCKeyCode keyCode, BOOL pressed) {
        @synchronized (sent) {
            if (pressed) {
                if (!atomic_load(&keyboardOn)) {
                    return;
                }
                [sent addObject:@(keyCode)];
                atomic_fetch_add(&keyCount, 1);
            } else {
                if (![sent containsObject:@(keyCode)] && !atomic_load(&keyboardOn)) {
                    return;
                }
                [sent removeObject:@(keyCode)];
            }
        }
        changed(keyboard, key, keyCode, pressed);
    };
    remember(input, &keyboardKey, input.keyChangedHandler, input.keyChangedHandler);
}

static NSString *describe(NSString *name, BOOL reads, unsigned int count) {
    return reads
        ? [NSString stringWithFormat:@"%@: game listens, %u sent\n", name, count]
        : [NSString stringWithFormat:@"%@: game doesn't listen\n", name];
}

@implementation PTNativeInput

+ (BOOL)mouseEnabled {
    return atomic_load(&mouseOn);
}

+ (void)setMouseEnabled:(BOOL)enabled {
    atomic_store(&mouseOn, enabled);
}

+ (BOOL)keyboardEnabled {
    return atomic_load(&keyboardOn);
}

+ (void)setKeyboardEnabled:(BOOL)enabled {
    atomic_store(&keyboardOn, enabled);
}

+ (float)mouseScale {
    return atomic_load(&moveScale);
}

+ (void)setMouseScale:(float)scale {
    atomic_store(&moveScale, scale);
}

+ (void)wrapHandlers {
    // A trackpad and a mouse are separate devices, and the game may listen to either
    for (GCMouse *mouse in GCMouse.mice) {
        wrapMouse(mouse.mouseInput);
    }
    wrapKeyboard(GCKeyboard.coalescedKeyboard.keyboardInput);
}

+ (NSArray<NSString *> *)status {
    return @[
        [NSString stringWithFormat:@"Mice found: %lu, keyboard found: %@\n",
         (unsigned long)GCMouse.mice.count, GCKeyboard.coalescedKeyboard ? @"yes" : @"no"],
        describe(@"Mouse movement", readsMovement, atomic_load(&moveCount)),
        describe(@"Mouse buttons", readsButtons, atomic_load(&buttonCount)),
        describe(@"Scroll", readsScroll, atomic_load(&scrollCount)),
        describe(@"Keyboard", readsKeyboard, atomic_load(&keyCount))
    ];
}

@end
