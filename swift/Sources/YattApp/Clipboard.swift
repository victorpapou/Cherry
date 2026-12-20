import AppKit

/// The clipboard the app's own copy and paste use. The system's, except in
/// tests, which filled the owner's clipboard history with «a» and «sub».
enum Clipboard {
    nonisolated(unsafe) static var board = NSPasteboard.general
}
