// Tests only, never linked into Cherry. A test run must not touch the owner's
// Mac: no window is ever put on screen (so none takes the keyboard), none goes
// full screen (that swaps Spaces) and the process never becomes active. There
// is no switch to turn this off. Windows are also born transparent, in case
// AppKit shows one by a way of its own.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "CherryTestQuiet.h"

static _Bool quiet = 0;

_Bool CherryTestsAreQuiet(void) { return quiet; }

static IMP replace(Class cls, SEL sel, id block) {
    return method_setImplementation(class_getInstanceMethod(cls, sel), imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void CherryQuietInstall(void) {
    quiet = 1;
    Class window = [NSWindow class];

    static IMP setAlpha;
    setAlpha = replace(window, @selector(setAlphaValue:), ^(NSWindow *self, CGFloat alpha) {
        ((void (*)(id, SEL, CGFloat))setAlpha)(self, @selector(setAlphaValue:), 0);
    });
    SEL init = @selector(initWithContentRect:styleMask:backing:defer:);
    static IMP born;
    born = replace(window, init, ^NSWindow *(__unsafe_unretained NSWindow *self, NSRect rect,
                                             NSWindowStyleMask style, NSBackingStoreType backing, BOOL defer) {
        NSWindow *made = ((id (*)(id, SEL, NSRect, NSWindowStyleMask, NSBackingStoreType, BOOL))born)(
            self, init, rect, style, backing, defer);
        ((void (*)(id, SEL, CGFloat))setAlpha)(made, @selector(setAlphaValue:), 0);
        made.ignoresMouseEvents = YES;
        made.animationBehavior = NSWindowAnimationBehaviorNone;
        return made;
    });

    replace(window, @selector(orderWindow:relativeTo:), ^(id self, NSWindowOrderingMode mode, NSInteger other) {});
    replace(window, @selector(orderFront:), ^(id self, id sender) {});
    replace(window, @selector(orderBack:), ^(id self, id sender) {});
    replace(window, @selector(makeKeyAndOrderFront:), ^(id self, id sender) {});
    replace(window, @selector(orderFrontRegardless), ^(id self) {});
    replace(window, @selector(toggleFullScreen:), ^(id self, id sender) {});
    static IMP policy;
    policy = replace([NSApplication class], @selector(setActivationPolicy:), ^BOOL(id self, NSApplicationActivationPolicy asked) {
        return ((BOOL (*)(id, SEL, NSApplicationActivationPolicy))policy)(
            self, @selector(setActivationPolicy:), NSApplicationActivationPolicyProhibited);
    });
    replace([NSApplication class], @selector(activateIgnoringOtherApps:), ^(id self, BOOL flag) {});
    replace([NSApplication class], @selector(activate), ^(id self) {});
}
