// lidawake-lock — lock the screen immediately, the way Ctrl-Cmd-Q does.
//
// Uses SACLockScreenImmediate from login.framework. This locks outright rather
// than relying on "require password after display sleep", so the lid-close lock
// holds no matter how the Lock Screen preferences are set.
import Foundation

typealias LockScreenFn = @convention(c) () -> Int32

let frameworkPath =
    "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"

guard let handle = dlopen(frameworkPath, RTLD_LAZY),
      let symbol = dlsym(handle, "SACLockScreenImmediate")
else {
    FileHandle.standardError.write(
        Data("lidawake-lock: SACLockScreenImmediate unavailable\n".utf8))
    exit(1)
}

exit(unsafeBitCast(symbol, to: LockScreenFn.self)() == 0 ? 0 : 1)
