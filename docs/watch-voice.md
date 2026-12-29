# Siri, Shortcuts and Apple Watch

## What it does

| Say | What happens |
|---|---|
| “Message Maya Chen with OpenChat”, “Send a message with OpenChat” | Asks who (if needed) and what, repeats both, and sends only after you confirm |
| “Read my OpenChat messages” | Reads unread messages. They stay unread |
| “Reply in OpenChat” | Replies to the conversation you just heard, with the same confirmation |

Every phrase needs the app name, and a phrase cannot carry free text, so Siri asks for the words in a second turn. That is an Apple rule for App Shortcuts. A single sentence such as “Tell Maya I'm late in OpenChat” needs SiriKit messaging or the newer Messages app schema, which Apple does not offer on watchOS.

## Rules

- A name that fits several people is always asked about. The email address tells them apart.
- Each confirmed send reserves one message id before it leaves. If the answer is lost, the app looks for that id before one resend with the same id. If it still cannot tell, it says so.
- Only message ids and digests are kept, never the words.
- The device you are speaking to must be unlocked. On the Watch, the iPhone must be unlocked too, unless **Allow while iPhone is locked** is turned on in the iPhone's Siri and Watch menu. It is off by default.

## How the Watch works

The Watch holds no token. It asks the iPhone app over WatchConnectivity, one request at a time, with nothing queued. That link only works while the Watch app is in front, so each Watch action opens the app. The opened app hides the system's own questions and results, so the app asks who, reads the draft aloud, shows Send, and shows the outcome.

The Watch saves the last list of names in protected storage so that a name can be matched before the app opens. The list is checked again before anything is sent.

## Test

`scripts/fixture-server.py 8743` runs a synthetic OpenChat. Launch the simulator app with `--fixture-url http://localhost:8743` (Debug simulator builds only), then run the `OpenChatNative` scheme on the iPhone and `OpenChatWatch` on its paired Watch. Pass `$(scripts/build-stamp.sh)` to `xcodebuild` to stamp both apps with one UTC build time.

The simulator cannot prove real speech recognition, the microphone, AirPods, a locked device, or the link between a physical Watch and iPhone.
