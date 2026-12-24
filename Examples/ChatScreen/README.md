# ChatScreen

A chat screen for iOS and macOS, made with Swarm and SwiftUI.

- `ChatModel` runs the agent and has no user interface, so the tests run without a
  model and on Linux.
- `ChatView` shows the messages, a Stop button, and "Try again" when a reply fails.
- `OnDeviceChatView` uses Apple's on-device model. When the model isn't available, it
  says what the user can do.

## Use it in an app

1. In Xcode 27 or later, create an app for iOS 26 or macOS 26 or later.
2. Add this folder as a local package, and add the `ChatScreen` library to the app.
3. Show the chat:

```swift
import ChatScreen
import SwiftUI

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            OnDeviceChatView(chatID: "main")
        }
    }
}
```

To use another model, create a `ChatModel` with your own `Agent` and show it in a
`ChatView`.

## When the app goes to the background

iOS suspends an app shortly after it leaves the screen, and a reply can't go on while
the app is suspended. `ChatView` stops the reply at that moment and offers "Try again".
If a tool had already run in that turn, the agent still knows its result.

Messages are kept with `FileSession`, one file per chat, so the chat is back after a
restart.

## Run the tests

```bash
swift test --package-path Examples/ChatScreen
```
