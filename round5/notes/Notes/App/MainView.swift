import NotesKit
import SwiftUI

struct MainView: View {
    @State private var screen: ChatScreen?
    @State private var problem: String?

    var body: some View {
        TabView {
            Tab("Notes", systemImage: "note.text") { NotesView() }
            Tab("Assistant", systemImage: "bubble.left.and.text.bubble.right") {
                if let screen {
                    ChatView(screen: screen)
                } else if let problem {
                    ContentUnavailableView("The assistant can't start", systemImage: "exclamationmark.triangle", description: Text(problem))
                } else {
                    ProgressView()
                }
            }
        }
        .task {
            guard screen == nil else { return }
            do {
                let opened = ChatScreen(try openAssistant(), keepingAwake: keepAwake)
                screen = opened
                // Shows the chat again, and goes on with an answer that was cut off.
                await opened.open()
            } catch {
                problem = "\(error)"
            }
        }
    }
}
