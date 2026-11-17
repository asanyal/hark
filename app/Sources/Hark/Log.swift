import os

/// Unified logging. Watch it live with:
///   ./build.sh --logs
/// or, without rebuilding:
///   /usr/bin/log stream --style compact --level debug --predicate 'subsystem == "com.atins.hark"'
/// (use the full path: zsh has an unrelated `log` builtin)
///
/// Note: interpolated values are hidden as <private> in the system log unless
/// marked `privacy: .public`, so everything useful for debugging is marked public.
enum Log {
    static let subsystem = "com.atins.hark"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let speech = Logger(subsystem: subsystem, category: "speech")
    static let send = Logger(subsystem: subsystem, category: "send")
    static let listener = Logger(subsystem: subsystem, category: "listener")
}
