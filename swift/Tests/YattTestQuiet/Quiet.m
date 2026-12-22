// Tests only, never linked into Cherry. Tests need real, ordered windows, but
// nobody has to see them: every window is born transparent and click-through,
// stays transparent whatever alpha is asked of it, and the test process never
// takes the focus. The getter is left alone: AppKit reads it to give the window
// server its alpha, so `window.alphaValue` reads 0 in tests (views are as usual).
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "YattTestQuiet.h"

static _Bool quiet = 0;

_Bool YattTestsAreQuiet(void) { return quiet; }

static IMP replace(Class cls, SEL sel, id block) {
    return method_setImplementation(class_getInstanceMethod(cls, sel), imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void YattQuietInstall(void) {
    if (getenv("CHERRY_TESTS_ONSCREEN")) return;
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

    replace([NSApplication class], @selector(activateIgnoringOtherApps:), ^(id self, BOOL flag) {});
    replace([NSApplication class], @selector(activate), ^(id self) {});
}
