// MusicStuff 2 — shared helpers used by every part of the tweak.
#pragma once
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <notify.h>

#define MS_VERSION          @"2.2.4"
#define MS_PREFS_CHANGED    "com.musicstuff.prefs/changed"
#define MS_RESTART_MUSIC    "com.musicstuff/restart-music"     // SpringBoard kills Music and opens it again
#define MS_MUSIC_BUNDLE     @"com.apple.Music"

// ---------------------------------------------------------------------------------------------
// Hooking with the Objective-C runtime (no Substrate / Logos needed).
//
//   HOOK_DEF(void, UIView_layout)  { ORIG(UIView_layout); ... }
//   MSHook(UIView.class, @selector(layoutSubviews), (IMP)hook_UIView_layout, (IMP *)&orig_UIView_layout);
// ---------------------------------------------------------------------------------------------
static inline BOOL MSHook(Class cls, SEL sel, IMP replacement, IMP *original) {
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    // Method only inherited: add an override on this class so the superclass stays untouched.
    if (class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
        *original = method_getImplementation(m);
    } else {
        *original = method_setImplementation(m, replacement);
    }
    return YES;
}
static inline BOOL MSHookClass(Class cls, SEL sel, IMP replacement, IMP *original) {
    return cls ? MSHook(object_getClass(cls), sel, replacement, original) : NO;
}

// ---------------------------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------------------------
static inline BOOL MSHas(NSString *s, NSArray<NSString *> *needles) {
    if (!s.length) return NO;
    for (NSString *n in needles) if ([s rangeOfString:n].location != NSNotFound) return YES;
    return NO;
}
static inline NSString *MSClassName(id obj) { return obj ? NSStringFromClass([obj class]).lowercaseString : @""; }
static inline NSString *MSAXLabel(UIView *v) {
    return [NSString stringWithFormat:@"%@ %@", v.accessibilityLabel ?: @"", v.accessibilityIdentifier ?: @""].lowercaseString;
}
static inline void MSAfter(double seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}
static inline BOOL MSIsProcess(NSString *bundleID) { return [NSBundle.mainBundle.bundleIdentifier isEqualToString:bundleID]; }

// Depth-first walk over a view tree with a hard cap, so a huge hierarchy can't stall the main thread.
static inline void MSWalk(UIView *root, NSUInteger cap, BOOL (^visit)(UIView *v)) {
    if (!root) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSUInteger n = 0;
    while (stack.count && n++ < cap) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (!visit(v)) continue;          // return NO to skip this view's children
        [stack addObjectsFromArray:v.subviews];
    }
}

// Views MusicStuff wants hidden stay hidden, even when the app animates them back in.
extern const void *kMSForceHiddenKey;
static inline void MSForceHide(UIView *v, BOOL hide) {
    if (hide) {
        objc_setAssociatedObject(v, kMSForceHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        v.hidden = YES;
    } else if (objc_getAssociatedObject(v, kMSForceHiddenKey)) {
        objc_setAssociatedObject(v, kMSForceHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        v.hidden = NO;
    }
}
static inline BOOL MSIsForceHidden(UIView *v) { return objc_getAssociatedObject(v, kMSForceHiddenKey) != nil; }

// Rootless (Dopamine) vs rootful path.
static inline NSString *MSJBPath(NSString *path) {
    static BOOL rootless;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ rootless = access("/var/jb", F_OK) == 0; });
    return rootless ? [@"/var/jb" stringByAppendingString:path] : path;
}

