import InterviewMateUI

/// Pure AppKit `@main` entry point — NO SwiftUI `WindowGroup` so no default
/// unguarded macOS window can ever be created or leaked to screen sharing.
@main
@MainActor
enum InterviewMateEntryPoint {
    static func main() {
        InterviewMateLauncher.run()
    }
}
