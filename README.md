# Letterbox

A fast Gmail client for the Mac, built around the keyboard and an empty inbox. It's written in Swift with no third-party packages.

This is a personal project, shared as is. It changes, sends and deletes real mail. Try it with made-up mail first (below), and expect no support.

## What it does

- Shows several Gmail accounts in one inbox, as a full-width list or a split view
- Archives, deletes, labels, pins and sets aside with one key, and undoes any of those
- Writes, replies and forwards, with your Gmail signatures and send-from addresses
- Shows every unsent draft in one place, whoever wrote it
- Blocks remote pictures until you allow a sender
- Gives AI agents a command, `letterbox`, that can read mail and write drafts but can't send or schedule any
- Optional: Send Later, through a small server you run yourself
- Optional: one-line summaries of long threads, through your own Claude Code

There are no notifications, and it works with Gmail only.

## What you need

- An Apple silicon Mac with macOS 26 or later
- Apple's Command Line Tools: `xcode-select --install`
- A Google client of your own, which is free (step 1 below)

## Try it with made-up mail

```bash
scripts/build.sh play
```

This opens "Letterbox Test", which has invented mailboxes and no way to reach Gmail.

## Set it up

### 1. Make a Google client

Google makes each app that reads mail identify itself. This project doesn't share a client, so you make one:

1. Create a project at [console.cloud.google.com](https://console.cloud.google.com) and enable the Gmail API.
2. Set up the OAuth consent screen. Choose External, and add your own addresses as test users.
3. Create an OAuth client of the type "Desktop app" and download its JSON file.

While the consent screen is in "Testing", Google ends each sign-in after seven days. Moving it to "In production" stops that. Google then warns you that the app isn't verified, which is expected for a client only you use.

### 2. Write your settings

```bash
mkdir -p ~/Library/Application\ Support/letterbox
cp config.example.json ~/Library/Application\ Support/letterbox/config.json
```

Save the Google file as `google-client.json` in the same folder, then edit `config.json`:

| Setting | Meaning |
|---|---|
| `accounts` | Each address, a short name for it, and the path of its Google client file |
| `ownAddresses` | Other addresses of yours, so mail from them counts as your own |
| `user` | What agents and summaries call you |
| `labels` | The Gmail labels your agents use for status. The first gets a place in the sidebar |
| `summaries` | Whether summaries start switched on. They send long threads to Anthropic |
| `sendLater`, `serverName` | The address of your Send Later server, and what the app calls it |
| `linkPage` | A web page of yours that passes links on to the app. Most people don't need it |

Leave out any you don't use.

### 3. Build and install

```bash
MAIL_SIGN_IDENTITY=- scripts/build.sh install
```

This puts the app in `~/Applications` and the `letterbox` command in `~/.local/bin`. The `-` signs it for this Mac only, so macOS may ask about Keychain access again after each build. With one Apple Development certificate in your Keychain, leave `MAIL_SIGN_IDENTITY` out and it won't.

If your shell can't find `letterbox`, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc` and open a new Terminal window.

Open the app and sign in under Settings > Accounts.

## Send Later

Gmail's API can't schedule mail, so a machine that stays on has to send it. `server/send_later.py` does that. It needs Python 3.9 or later and Linux with systemd. This part is for people who are comfortable running a server: there is no installer.

1. Write `~/.local/share/letterbox-send-later/config.json` on the server. `client` is the Google file from step 1. `token` is a JSON file with a `refresh_token` for that client and account, with the `gmail.modify` scope. This project has no tool that makes the token file.

   ```json
   {"port": 5481, "accounts": {"you@example.com": {"client": "~/google-client.json", "token": "~/google-token.json"}}}
   ```

2. Copy `server/send_later.py` to `~/.local/lib/letterbox-send-later/`, and `server/letterbox-send-later.service` to `~/.config/systemd/user/`. Then run `systemctl --user enable --now letterbox-send-later`, and `loginctl enable-linger` so it keeps running after you log out and after a restart.
3. The service listens only on the server itself. Put HTTPS in front of it, on a private network such as Tailscale and not on the open internet: `tailscale serve --bg --https=5444 http://127.0.0.1:5481`
4. Set `sendLater` in the app's `config.json` to that HTTPS address.

The app proves who it is by sending the server your Gmail access token, so point it only at a server you control. Cancel anything scheduled before you take `sendLater` out of the settings; the server would still send it.

## Where your data goes

- Mail is stored unencrypted in `~/Library/Application Support/letterbox/mail.sqlite`, readable by your macOS account. Turn on FileVault.
- Sign-ins are in the Keychain.
- The app talks to Google, to senders whose pictures you load, and to your Send Later server if you set one.
- If you run a Send Later server, it holds the token file, which gives full use of that mailbox, and the whole text of each scheduled message until it's sent or cancelled. A message that couldn't go stays there. Subjects and recipients stay for 60 days after a message is finished. Keep that machine and its backups private.
- Summaries, if you switch them on, send the text of long threads to Anthropic.

## Tests

```bash
scripts/build.sh unit                 # storage, sync, parsing and sending, against a fake Gmail
scripts/build.sh demo shots           # the real window with made-up mail; pictures land in shots/
python3 server/test_send_later.py     # the Send Later server
python3 scripts/test_mac_mail.py      # the command that agents use
```

The comments and tests call the person using the app Alex. How it works is in [docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md).

## Credits and licence

The code is under the [MIT licence](LICENSE). The Done sound is "Cinematic Woosh SFX-010" by AudioPapkin, in the [public domain](https://freesound.org/people/AudioPapkin/sounds/648729/). The Send sound and the icon were made for this app.

This project isn't connected to Google, Apple or Anthropic.
