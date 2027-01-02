# Voice

Read [USING_SWARM.md](../../USING_SWARM.md) and [chats.md](chats.md) first. Voice is another way into a chat: the same agent,
the same lines, and the screen shows what was said.

```sh
swift run swarm-cli new Kitchen --app --voice
```

```swift
import SwarmApple

@State private var voice = LiveVoice(world.chat("kitchen", with: listHelper), yesBySpeech: [addToList])

VoiceButton(voice)        // Starts and ends it, and shows what it hears, says and asks.
```

Speech is recognised and spoken on the device. With `OnDevice()` as the model, nothing leaves it. The app needs
`NSMicrophoneUsageDescription`.

## What it does by itself

- Speaks each sentence as soon as it is written. Write in the agent's prompt that answers are spoken, and have to be short.
- Stops when the person talks. The model then knows only what they heard of the answer.
- Ignores its own voice, when the microphone hears it. What is in `words.commands`, such as "next" or "go back", always counts as the person's.
- Says "Let me check." when an answer takes longer than two seconds.
- **Changes**: a spoken yes counts only for the tools in `yesBySpeech`, and only as the exact word. All others need a tap on
  the question, which `VoiceButton` shows. Never list a change that costs money or can't be undone.

For commands that always have to work, sort `message.text` in an ordinary function and `switch` over it. Only what is left goes to a model.

`VoiceChat.Words` holds what it says and understands by itself, for another language:

```swift
var words = VoiceChat.Words()
words.checking = "Ich schaue nach."
words.yes = ["ja", "ja bitte", "mach das"]
LiveVoice(chat, words: words, locale: Locale(identifier: "de-DE"))
```

`try await voice.say("The pasta is ready.")` says something by itself, such as when a timer ends, as soon as nobody is talking.
`voice.hear("next")` is for a button that does the same as a spoken word.
Only answers from `reply` can be interrupted while they are written. What an `ask` returns is spoken once it is whole.

## With other ears and another voice

`VoiceChat(chat, ears:, mouth:)` takes anything that hears and speaks. `Ears.listen()` gives `.began`, `.part(soFar)` and
`.all(text)`. `Mouth.say(text)` returns what was said of it, which is less after `stop()`. `AppleEars` and `AppleMouth`
have settings for the voice, its speed, and the pause that ends a sentence. `LiveVoice` takes both too.

`try await AppleEars.words(in: file)` writes down a recording, such as a voice memo, on the device and without a permission.

## Test it

```swift
let person = VoiceStandIn()                            // from SwarmTesting. No sound.
let voice = VoiceChat(world.chat("kitchen", with: listHelper), ears: person, mouth: person, yesBySpeech: [addToList])
let talking = Task { for try await _ in voice.start() {} }
defer { talking.cancel() }

person.says("We need milk")
try await person.waits(for: "Shall I do this?")
person.says("Yes")
try await person.waits(for: "Milk is on the list.")
```

Say something while it speaks to interrupt it, and use `person.hearsItself()` for a loud room. How long people wait for the
first sound is in `LiveVoice.waits`. That, the microphone and the echo can only be judged on a real iPhone.
