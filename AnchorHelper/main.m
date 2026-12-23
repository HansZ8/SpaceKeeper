#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import "CGSPrivate.h"

// A separate accessory process gives activation exactly one candidate window.
static void pump(double seconds) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 1;
        NSNumber *target = @(strtoull(argv[1], NULL, 10));
        if (!target.unsignedLongLongValue) return 1;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        void *lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (!lib) return 2;
        void (*move)(int, NSArray *, uint64_t) = dlsym(lib, "SLSMoveWindowsToManagedSpace");
        if (!move) return 2;

        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 4, 4)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        window.alphaValue = 0.001;
        window.opaque = NO;
        window.backgroundColor = NSColor.clearColor;
        window.hasShadow = NO;
        window.ignoresMouseEvents = YES;
        window.animationBehavior = NSWindowAnimationBehaviorNone;
        window.releasedWhenClosed = NO;
        [window orderFrontRegardless];
        pump(.05);
        NSArray *windows = @[@(window.windowNumber)];
        CGSConnectionID cid = CGSMainConnectionID();
        move(cid, windows, target.unsignedLongLongValue);
        for (int i = 0; i < 15; i++) {
            pump(.04);
            NSArray *spaces = CFBridgingRelease(CGSCopySpacesForWindows(cid, 7, (__bridge CFArrayRef)windows));
            if (spaces.count != 1 || ![spaces.firstObject isEqual:target]) continue;
            pid_t previous = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
            [NSApp activateIgnoringOtherApps:YES];
            [window makeKeyAndOrderFront:nil];
            pump(.75);
            NSArray *displays = CFBridgingRelease(CGSCopyManagedDisplaySpaces(cid));
            NSArray *visible = [displays valueForKeyPath:@"Current Space.ManagedSpaceID"];
            pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
            if (![visible containsObject:target]) return 4;
            if (front != previous && front != getpid()) return 0;
            // Hand focus to a visible window on the destination before exiting.
            NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, 0));
            for (NSDictionary *info in list) {
                int pid = [info[(id)kCGWindowOwnerPID] intValue];
                int layer = [info[(id)kCGWindowLayer] intValue];
                if (pid == getpid() || pid == getppid()) continue;
                BOOL desktop = layer == CGWindowLevelForKey(kCGDesktopIconWindowLevelKey);
                if (layer != 0 && !desktop) continue;
                NSNumber *wid = info[(id)kCGWindowNumber];
                NSArray *membership = CFBridgingRelease(CGSCopySpacesForWindows(cid, 7, (__bridge CFArrayRef)@[wid]));
                if (!desktop && (membership.count != 1 || ![membership containsObject:target])) continue;
                int result = SKFocusWindow(pid, wid.unsignedIntValue);
                if (!result) break;
            }
            pump(.25);
            [window close];
            return 0;
        }
        [window close];
        return 3;
    }
}
