# Siri, Shortcuts and Apple Watch

## What it does

| Say | What happens |
|---|---|
| “Message Maya Chen with OpenChat”, “Send a message with OpenChat” | Asks who (if needed) and what, repeats both, and sends only after you confirm |
| “Read my OpenChat messages” | Reads unread messages. They stay unread |
| “Reply in OpenChat” | Replies to the one conversation you just heard, without asking which person. The confirmation still names them. If you heard several, it asks |

Every phrase needs the app name, and a phrase cannot carry free text, so Siri asks for the words in a second turn. That is an Apple rule for App Shortcuts. A single sentence such as “Tell Maya I'm late in OpenChat” needs SiriKit messaging or the newer Messages app schema, which Apple does not offer on watchOS.

## Rules

- A name that fits several people is always asked about. The email address tells them apart. Groups with one name are told apart by their members.
- Names that may sound the same, such as Ann Lee and Anne Lee, count as one name, so the app asks and says the detail. The comparison is rough on purpose (consonants in order, English spelling): it asks too often rather than too rarely. It knows nothing about how Siri really hears a name.
- Every confirmed message has its own line with its words and its own outcome. A refusal or a doubt stays until the message is sent, or the person removes it. A “Sent” line goes when the next message starts.
- The Watch's Send buttons and the iPhone's chat screen send one message at a time. Meanwhile Send is off and says why, and newer words stay in the field. 
- Every confirmed message that is not known to be sent is also in a file (words, person, id, time, state), so it is still there after the system stops the app, with its true state: refused, or in doubt if the app was stopped during the send. Nothing is ever sent from that file without a new yes. The file is encrypted while the device is locked and left out of backups. An entry goes when the message is sent, when the person removes it, and at sign-out. The Watch learns about a sign-out on the iPhone the next time it asks for the people. Words still being typed are in memory only. So are the words of a send by Siri on the iPhone.
- On the Watch, one row of fixed height above the people says the newest result, and opens all of them. Nothing is added above the people, and they keep their order while the list is on the screen: new people come last, and the newest order comes when the list is out of sight or the app was left. Only a person who is no longer in OpenChat leaves a gap that the others close.
- A conversation that is open on the Watch keeps the name, email and account it was opened with, so losing the people list changes nobody. The iPhone still checks the account.
- Each confirmed send reserves one message id before it leaves. If the answer is lost, the app looks for that id before one resend with the same id. If it still cannot tell, it says the message may already have been sent.
- The people list can fail while a hands-free yes is on its way. That is no doubt: the app says the message still waits for the iPhone, and a clear answer settles it.
- After an unknown outcome the doubt is shown, with no age limit, through restarts and account switches, until OpenChat shows the message, accepts that id, or the person taps **I checked. Clear this** (behind the row above the people on the Watch, or under Siri and Watch on the iPhone). For seven days the same words to the same person count as that message. After that they are a new one, and the line says so. A later failure (locked, offline, unreachable, signed out, refused) settles nothing, and says that an earlier message may already have been sent.
- A failure speaks only for its own request (“This request was not sent”), because a device cannot know what another one tried.
- Only one try runs at a time for the same words to the same person. A second one waits and gets the same result. “Sent” clears the id. One exception: if the person was told after that try that a repeat is safe, the same words count as the same message for one more hour. The hands-free card says until when, and clearing it ends that at once. A people list that fails promises nothing and holds nothing back.
- At most 200 messages can be unsettled within seven days. None is dropped to make room: at the limit, new words are refused until some are cleared.
- So the same words to the same person mean the same message until that is settled. The app then says OpenChat has it once, and saying it again sends a real second copy.
- The Watch's Send button and hands-free sending share this record. **Open gap:** the iPhone and the Watch keep separate ones, so words with an unknown outcome on one device and repeated on the other can arrive twice.
- If the record cannot be read, nothing is sent.
- The record of ids holds digests, not the words.
- The device you are speaking to must be unlocked. On the Watch, OpenChat can read and send only while the iPhone is unlocked too, unless **Allow Watch use while iPhone is locked** is turned on in the iPhone's Siri and Watch menu. It is off by default. This is OpenChat's rule: Open Recordings lets the Watch check and stop a recording on a locked iPhone on purpose.

## How the Watch works

The Watch holds no token. It asks the iPhone app over WatchConnectivity, one request at a time, with nothing queued (hands-free sending, below, is the exception). That link only works while the Watch app is in front, so each Watch action opens the app. The opened app hides the system's own questions and results, so the app asks who, reads the draft aloud, shows Send, and shows the outcome.

The Watch saves the last list of names in protected storage so that a name can be matched before the app opens. The list is checked again before anything is sent.

The app loads the people once each time it comes to the front without them, and never on a timer. A failed try leaves no list. A list older than a minute, when the app comes back to it, says when it is from. The question about notifications comes only with hands-free on, and only after the people are on the screen: while it is open, the Watch has no link to the iPhone.

## Hands-free sending from the Watch (test, off by default)

Say “Send hands free with OpenChat” or “Message Maya Chen hands free with OpenChat”. Siri asks who and what, repeats both, and waits for a yes, without opening the app. The Watch then queues the approval for the iPhone and says “Queued on your iPhone… It isn't sent yet.” Ask “Did my OpenChat message send?” for the answer. It names every refusal that has not been cleared, not only the last message. The iPhone also posts a notification, if it is allowed to.

Turn it on in the iPhone app under **Siri and Watch → Hands-free (test)**, then allow people one by one. Groups are not offered.

- **No credential leaves the iPhone.** The Watch keeps the allowed names and email addresses in a file that can only be read while the Watch is unlocked. It keeps the words of a queued message until it is known to be sent, or the person clears it, left out of backups. The words also sit in the system's transfer queue until they are delivered.
- **A yes** covers one approval, account, conversation, spoken name and exact text, and lasts five minutes. No, no answer, or an error queues nothing.
- **The iPhone decides again:** switch on, unlocked (or locked use allowed), same account signed in, person still allowed, name unchanged, more than ten seconds left. It checks before and after it fetches the live list.
- **One attempt.** The approval is written to a ledger before any work. A repeat delivery is never sent again. If the server's answer is lost, the iPhone looks for the message and otherwise says it can't tell. It never resends by itself. Saying the same words again makes a new approval with the same message id, so there is still one copy. An unreadable ledger sends nothing.
- **A refusal looks first.** Expired, used, switched off, locked, signed out or another account: before it answers, the iPhone looks for the message id, because the Watch's Send button may have sent the same words. It reads only to compare ids, also while locked, and shows nothing. This route never says “Nothing was sent”. It says the iPhone did not send it and, unless it found the message, to check OpenChat before sending again.
- **The Watch has the last word.** It knows whether another try settled the id, and corrects the iPhone's answer. An answer to an older try never clears the id at once. An answer that changes later is announced again.
- **A result is told once.** The iPhone posts a notification and tells the Watch whether it could. If it could not, the Watch posts its own in place of its warning.
- **Silence is reported.** If no result reaches the Watch, it posts a notification just after five minutes saying the iPhone hasn't answered. If the Watch may not show notifications, it says so right after the yes and asks the person to open OpenChat later. The iPhone's settings say the same about its own notices. Sending does not depend on either permission. In the simulator the two devices shared one answer: “Don't Allow” on the Watch also refused on the iPhone, which then never asked. An expired approval that arrives later is not sent, and the iPhone says so.
- **While the iPhone is locked it sends nothing by default**, which rules out most pocket use. That is the open product decision: see the lock setting above.

Why the ordinary Watch actions open the app and this one doesn't: `isReachable` on the Watch needs the app in front, while [`transferUserInfo`](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferuserinfo(_:)) is queued and "continues even if the app is suspended". [`requestConfirmation`](https://developer.apple.com/documentation/appintents/appintent/requestconfirmation(conditions:actionname:dialog:)) (watchOS 11) returns only on a yes and throws on cancel.

### What a real iPhone and Watch must show

Apple says the Simulator "doesn't support the transferUserInfo(_:) method", and here it accepted a transfer and never delivered it. Unit tests therefore hand the same payload to the iPhone's delegate. Before this switch can be on by default, a physical pair with synthetic accounts must show:

1. Siri takes the name, words and yes by voice alone, with the wrist down and both apps force-quit, and the transfer survives the action ending.
2. The iPhone app is started in the background and sends within five minutes, app suspended and app terminated by the system. Record the delay over at least 20 sends. Force-quitting may prevent it.
3. iPhone in airplane mode past five minutes, then back: nothing is sent, the iPhone says so, and the Watch warned earlier.
4. Locked iPhone: refused by default, sent when locked use is allowed. After a restart and before the first unlock: nothing is sent.
5. Sign-out, account switch, and removing the person after the yes: nothing is sent.
6. Exactly one server message after repeat deliveries, a crash around the send, and a lost answer.
7. Results reach the wrist, including with notifications denied on either device.
8. “No”, silence and an unclear answer all queue nothing. A shared name is asked about by voice.

The server does not know the deadline. The iPhone stops ten seconds early, but only a deadline checked by the server would make it exact.

## Test

`scripts/core-tests.sh` runs the voice rules on a Mac without a simulator. `OneCopyTests` mixes hands-free, the Send button, lost and late answers, expiry, restarts, locks and account changes at random, and expects one copy. Set `ONE_COPY_RUNS` for more sequences.

`scripts/fixture-server.py 8743` runs a synthetic OpenChat. Launch the simulator app with `--fixture-url http://localhost:8743` (Debug simulator builds only), then run the `OpenChatNative` scheme on the iPhone and `OpenChatWatch` on its paired Watch. Run `HandsFreeSetupTests` on the iPhone before the Watch's hands-free tests. Pass `$(scripts/build-stamp.sh)` to `xcodebuild` to stamp both apps with one UTC build time.

The simulator cannot prove real speech recognition, the microphone, AirPods, a locked device, or the link between a physical Watch and iPhone.
