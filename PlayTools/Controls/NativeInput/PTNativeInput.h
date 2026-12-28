//
//  PTNativeInput.h
//  PlayTools
//
//  Sits between GameController and the game's own mouse and keyboard handlers, so the game gets
//  real input only when it should.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface PTNativeInput : NSObject

/// The pointer is locked: mouse input goes to the game. Otherwise the mouse only makes touches.
@property (class, atomic) BOOL mouseEnabled;
/// Off while a text field is being edited
@property (class, atomic) BOOL keyboardEnabled;
/// Multiplies mouse movement
@property (class, atomic) float mouseScale;

/// Wraps handlers the game has set since the last call. Cheap when nothing changed.
/// Call on the main thread.
+ (void)wrapHandlers;

/// What the game listens to and how much it was sent, one line per input
+ (NSArray<NSString *> *)status;

@end

NS_ASSUME_NONNULL_END
