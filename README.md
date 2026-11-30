# Redact - share messages as an image, with spoilers (iOS)

Select messages in any chat and tap the new button in the selection bar: the messages open as a picture drawn by
Telegram's own renderer. Tap a word, a photo or a person to hide it under Telegram's spoiler, pick a chat theme, and
share it: the image goes to any chat, or to Photos, already split into pages that are easy to read on a phone.

[![Selecting messages, hiding a person, word and photo spoilers with Undo, the night chat theme, the "saved" toast, the image in Saved Messages](Media/preview.jpg)](Media/redact.mp4)

▶︎ [Media/redact.mp4](Media/redact.mp4) - the feature in the iOS Simulator (2160×2160, 60 fps, 30 s, with sound).

Pure UIKit and Telegram's own components, no new dependencies, no server changes.
12 files, +3697: one new module, `Redact`, two new files in the chat controller, a local demo mode in TelegramCore,
and hooks in 5 existing files. Builds with the project's own Bazel setup (`-c dbg`, `sim_arm64`).

## How it works

- **The button.** In selection mode a new button sits in the bottom bar beside Delete, Share and Forward. Up to 100
  messages can be taken at once (in chat order); albums, stickers, round videos, replies, forwards and reactions come
  along as they are.
- **The sheet.** A floating glass card in Telegram's iOS 26 style rises from the bottom: the preview springs in, then
  the theme cards slide in one after another. Its glass buttons sink under the finger and spring back.
- **The preview.** The messages are drawn by Telegram's chat renderer (bubbles, avatars, date header, reactions
  without the reactors' photos), on the chat's real wallpaper. Messages from a one-to-one chat are drawn the way a
  group shows them, so the image says who wrote what: the sender's name on the first bubble of a run, their photo
  beside the last, as Telegram does. The text of a message is never changed: hiding is done
  only with Telegram's spoiler entity, so the picture looks exactly like the chat.
- **Spoilers.** Tap a word to put it under a spoiler, tap again to take it off; drag sideways across words to brush
  many at once. Tap a photo or a video for Telegram's native media spoiler; stickers and round videos are blurred
  under dust. A soft ring answers every tap. "Spoiler Links & Numbers" covers links, phone numbers, e-mails and
  usernames in one go. Hold a message to leave it out of the image.
- **People.** Tap a person's photo or name in the preview to hide just that person: they become "Person 1",
  "Person 2"… with Telegram's coloured initial, numbered among the hidden people only. "Hide Everyone" and a switch per
  person do the same from the list. Names can't be typed in, so nobody can be made to look like someone else.
- **Undo.** Every change can be taken back: a glass Undo pill pops out of the preview's corner after the first edit,
  its arrow spins as it steps back, and it shrinks away when there is nothing left to undo. A brush stroke is one step;
  going straight back to where you were takes the step away instead of adding one; Show Time and Show Profile Photos
  are display settings, not edits, so they are never steps.
- **Hold the eye** in the header to see the original for a moment.
- **Chat themes.** "This Chat" (the chat's own wallpaper), Telegram's built-in themes, and Telegram's chat themes
  (🏠 💎 🌷 🎄 🐥 …) as tall cards with their emoji, which hops when picked. The moon button turns every card into its
  night variant. The preview cross-fades to the new theme, and the wallpaper is drawn at full resolution, not scaled
  from a thumbnail.
- **Pages.** A long selection is cut, at message boundaries, into pages of about one phone screen each; dashed
  "Image 2 of 4" lines show where. The subtitle and the button count them as they change ("Share 4 Images" rolls like a
  counter).
- **Sharing.** Share opens Telegram's share sheet at once (it only needs the count). Send closes both sheets straight
  away and leaves selection mode; the pages are then drawn, encoded as progressive JPEGs on all cores, and sent as
  albums of up to 10 photos (Telegram's album limit), followed by a toast like Forward's: "4 images saved to Saved
  Messages." / "sent to Alex" / "sent to 3 chats". "Save 4 Images" in the sheet puts them in Photos instead.

## Repository

| Path | What |
|---|---|
| `submodules/` | The changed and new files, at their paths in Telegram-iOS. Copy over the repository. |
| `redact.patch` | The same change as one patch. |
| `Media/redact.mp4` | Demo. |
| `Media/preview.jpg` | Stills from the demo. |

Where the code lives:

| File | What |
|---|---|
| `TelegramUI/Components/Redact/` | **New module.** |
| `…/RedactModel.swift` | The editor: words and their spoilers, hidden people and pseudonyms, left-out messages, options, undo snapshots. |
| `…/RedactPreview.swift` | The interface between the sheet and the renderer, and the theme cards. |
| `…/RedactScreen.swift` | The glass sheet, its gestures, rows, theme strip, Undo and the animations. |
| `TelegramUI/Sources/Chat/RedactChatPreview.swift` | **New.** Draws the messages with Telegram's chat renderer, splits them into pages and renders each page. |
| `TelegramUI/Sources/Chat/ChatControllerRedact.swift` | **New.** Opens the sheet from the selection, loads the chat themes, shares, encodes and sends the albums, the toasts. |
| `TelegramCore/Sources/RedactDemo.swift` | **New.** A local photo for the share sheet, and the offline demo mode. |
| `ChatMessageSelectionInputPanelNode.swift` | The button in the selection bar. |
| `ChatPanelInterfaceInteraction.swift`, `ChatControllerLoadDisplayNode.swift` | The callback from the selection bar. |
| `ApplicationContext.swift` | Starts the demo mode. |
| `TelegramUI/BUILD` | The new module and its dependencies. |

## Apply

Applies cleanly to [TelegramMessenger/Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) `master`
(`24638bc69bd083981b178dd1e7f921eebbf7fc46`):

```sh
git apply redact.patch
```

or copy `submodules/` over the repository. Then build as described in the Telegram-iOS README, with your own API id.

**Demo mode.** A build without an API id, or one started with the launch argument `-RedactDemo YES`, opens a local
account with a fictional group chat ("Lisbon trip"), stored only on the device, so Redact can be tried without logging
in. Nothing is sent to Telegram's servers in this mode.

## Notes and limits

- The video was recorded in the iOS Simulator on a real account: a one-to-one chat, sent to Saved Messages and opened
  there. The status bar was set to 9:41, and the take was cut, framed and given its camera moves for the video. The
  touch markers, the music and the click sounds were added in the edit (the music is generated for this video); everything
  on the phone is the app running this code.
- The image is made on the device and sent as ordinary photos, so nothing new is needed on the server or on the other
  side.
- Pages are JPEG-encoded progressively: Telegram's clients load a photo progressively, and a baseline JPEG showed only
  its top with a grey band below in the chat.
- Only English strings are used (written in the code); other languages show English.
- Checked in the simulator: word spoilers by tap and by brush, media spoilers, hiding one person and everyone, Undo,
  holding a message out, the eye, built-in and chat themes in day and night, 15 messages split into 5 pages, sending
  to Saved Messages (albums arrive whole, no grey bands), the toast, leaving selection mode, the demo mode. Not checked
  on a device or in a release build.

## License

An unofficial change to [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS), not affiliated with Telegram,
published openly so that it can be used under the terms of the original project.
