# How it works

"Alex" here and in the code's comments is the person using the app.

## Layout

```text
Sources/MailCore/    Sign-in, sync, storage, search, reading and building messages. No interface code
Sources/MailApp/     The window, list, thread view, editor, settings, motion and sounds
Resources/           The pages that show mail (thread) and edit it (compose)
server/              The optional Send Later service
Tests/               Unit tests and app tests, against a fake Gmail and a fake server
scripts/             Build, sign and test
```

The interface is AppKit, with SwiftUI for Settings. Mail is shown in WKWebView and stored in SQLite with its FTS5 text search. Everything talks to Gmail's REST API. `Config.swift` holds all that depends on whose app it is.

Every user action is a command with an ID. The menu, buttons and shortcut run the same command, so a key can change without touching the feature.

## Changes to mail

Done, pin, label and Trash each write two things in one database step: the new state on screen, and a queued change for Gmail. A worker sends those in order and retries. Queued changes survive a restart.

Archive names the exact messages Alex could see, not the whole thread. A reply that arrived a second earlier would otherwise be archived unseen.

## Sending

Gmail has no way to say "send this only if nobody changed it". A draft keeps its ID while the message in it is replaced. The message ID does change with each version, so everything here acts on that:

- Send belongs to the version on screen. If the draft has changed at Gmail, the app stops and shows the new version.
- It sends the reviewed message itself as a new message in the thread. Once Gmail confirms, it moves that version of the draft to Trash.
- If Gmail doesn't answer, the message waits in the Outbox. The app never sends it again by itself.
- Each message that goes carries `X-Letterbox-Draft`, a hash of the version it came from, and `X-Letterbox-Line`, which stays the same through every edit. Another Mac, or the server, looks for these in the thread before it sends. That's how one message doesn't go twice.
- Two sends in the same second from two places can still both go. Gmail has nothing that would prevent it.

## Send Later

The app gives the finished message to the server with the draft version it came from. The server moves a job to "sending" on its disk before it asks Gmail, so a cancel and a send can't both win. It sends again only if Gmail certainly never took the message. A message more than an hour late is held for Alex to decide.

## Showing mail safely

Every message is treated as hostile.

- Scripts in mail are off, and the HTML is cleaned by the engine that displays it.
- The web view can't reach the network. If Alex loads pictures, the app fetches them itself, over HTTPS and without cookies. It refuses local names and numeric addresses, but it doesn't check where a public name leads.
- "Always for this sender" and Unsubscribe work only when Gmail confirmed the sender's domain.
- Links open in the browser after a click, and only `http` and `https`.

## The agent command

`letterbox` talks to the open app through a socket that only the same macOS user can open. Each answer is one line of JSON. Text from other people's mail is kept apart under `untrusted`, so an agent can tell it from instructions. No command sends or schedules mail. `letterbox --help` lists them all.

## Motion and sound

Nothing Alex does with a key or a click waits for an animation. Only things that turn up by themselves move, for 0.18 seconds or less, and macOS's Reduce Motion setting stops them travelling. A sound plays only once its outcome is known, except Done, which answers the key itself.
