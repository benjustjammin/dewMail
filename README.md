# Dew Mail

A small, calm email app for Gmail and Google Workspace, on the Mac, iPhone and Windows. It's built around the things I
actually do with email: keep the important ones in view, see who's opened what I sent, and get through the rest quickly.

![Dew Mail on the Mac: the inbox with a conversation open beside it](docs/screenshots/mac-conversation.png)

## What it does

- **Read tracking, per email.** Turn on Track when you write, and a little drop shows how it's doing: grey when it's
  been delivered, blue when it's opened, an arrow when a link's been clicked. Hover or tap the drop for every open, when
  it happened and roughly what device. Optional notifications when someone opens it.
- **Starred at the top** of the inbox, so the important ones don't scroll away. Sent emails can sit in the inbox too,
  Newton-style, so you can see the last thing you sent and whether it's been read.
- **Clean conversations.** Each reply shows once, with the quoted history tucked behind •••. Oldest or newest first.
- **Proper writing.** Bold, italics, lists and links; your Gmail signatures (and your own); attachments; all your
  "Send mail as" addresses. Drafts save to Gmail as you type, so they're on every device.
- **Send later, and undo.** Schedule an email for tomorrow morning and whichever of your devices is on sends it. Sent or
  deleted something by mistake? There are a few seconds to undo it before Gmail is told.
- **Search** with everything Gmail's search understands (`from:`, `has:attachment`, dates), and notifications for new
  mail as well as opens.
- **Private by default.** Emails never run code, trackers in the emails you receive are blocked, and pictures can wait
  until you ask for them.
- **Mac, iPhone and Windows,** including the iPhone Duo folded and open. Your tracked emails are shared between them
  through your tracking server, so they all show the same opens and clicks.

![Every open and click on a tracked email, with roughly what device](docs/screenshots/mac-tracking.png)

<p align="center">
  <img src="docs/screenshots/duo-inbox.png" alt="Dew Mail on the iPhone Duo, open: the inbox with the mailboxes in the side column" width="49%">
  <img src="docs/screenshots/duo-conversation.png" alt="Dew Mail on the iPhone Duo, open: a conversation beside the inbox" width="49%">
</p>

![Dew Mail on Windows: the same inbox and conversation, in the same look](docs/screenshots/windows-conversation.png)

The read tracking runs on a tiny server you host yourself (`Server/`): a few lines of Python and SQLite behind your own
domain. Nothing about your email goes through anyone else.

## Download (Mac)

Get **DewMail.dmg** from the [latest release](https://github.com/benjustjammin/dewMail/releases/latest), open it and
drag Dew Mail into Applications. It's signed and notarised by Apple, so it opens normally. After that it updates itself.

Needs macOS 15.4 or later on an Apple silicon Mac.

## Download (Windows)

Get **DewMailApp-win-Setup.exe** from the newest
[Windows release](https://github.com/benjustjammin/dewMail/releases?q=win-&expanded=true) (tagged `win-`) and run it:
it installs Dew Mail for you, with no admin needed, and adds it to the Start menu. After that it updates itself. It isn't
code-signed yet, so the first time Windows SmartScreen asks: choose **More info → Run anyway**.

Needs Windows 10 (version 2004) or later on an x64 PC; Windows 11 recommended.

## Building it yourself

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```
brew install xcodegen
xcodegen generate
open DewMail.xcodeproj
```

Signing in to Gmail needs a Google OAuth client of your own (an iOS-type client; its ID goes in
`Shared/Model/GoogleAuth.swift`). For the tracking server, copy `Server/.env.example` to `Server/.env`, set a hostname
and a long random key, and `docker compose up -d` it behind Traefik.

Releases are made with `Tools/release-mac.sh "what's new"`.

### Windows

`Windows/DewMail` is the Windows app: WinUI 3 on .NET 10, in the same design, ported from the Mac's code. Building it
needs the .NET 10 SDK.

Signing in needs a Google OAuth client of type **Desktop app** (the Mac's iOS client can't redirect back to a desktop
app). Create one in the same Google Cloud project, then copy `Windows/DewMail/oauth.example.json` to `oauth.json`
and fill in its ID and secret (or drop in the JSON file Google gives you). It isn't committed to git.

```
cd Windows/DewMail
dotnet build -p:Platform=x64
bin/x64/Debug/net10.0-windows10.0.22621.0/DewMail.exe            # add --sample for sample mail only
```

Releases are made with `pwsh Windows/release.ps1 "what's new" -Publish` (with a `GITHUB_TOKEN`): it builds and packs
the next version with [Velopack](https://velopack.io) and uploads it as a GitHub pre-release tagged `win-<version>`, so
the Mac's download link (the latest release) is never a Windows one. Installed copies check for a new version each time they open (and daily while open),
download it quietly and use it the next time they open (Settings → Account → Check for Updates does it now). Without
`-Publish` it only packs, into `Windows/Releases`. `Windows/install.ps1` is a by-hand install for quick local builds.

Set the tracking server and its key in Settings → Account, and add more accounts there (other Google accounts, iCloud
with an app-specific password, or any IMAP/SMTP mailbox); Windows keeps its own list in `%LOCALAPPDATA%\DewMail` and the
passwords in Credential Manager, so accounts are added on each PC (`--sample` shows two made-up ones). It does what the Mac does, apart from picking several emails
at once, applying labels and swipes (still to come), and what Windows has no equivalent for (Handoff, Spotlight,
Contacts).
