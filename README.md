# Dew Mail

A small, calm email app for Gmail and Google Workspace, on the Mac and iPhone. It's built around the things I actually
do with email: keep the important ones in view, see who's opened what I sent, and get through the rest quickly.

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
- **Mac and iPhone,** including the iPhone Duo folded and open, kept in sync through iCloud.

![Every open and click on a tracked email, with roughly what device](docs/screenshots/mac-tracking.png)

<p align="center">
  <img src="docs/screenshots/duo-inbox.png" alt="Dew Mail on the iPhone Duo, open: the inbox with the mailboxes in the side column" width="49%">
  <img src="docs/screenshots/duo-conversation.png" alt="Dew Mail on the iPhone Duo, open: a conversation beside the inbox" width="49%">
</p>

The read tracking runs on a tiny server you host yourself (`Server/`): a few lines of Python and SQLite behind your own
domain. Nothing about your email goes through anyone else.

## Download (Mac)

Get **DewMail.dmg** from the [latest release](https://github.com/benjustjammin/dewMail/releases/latest), open it and
drag Dew Mail into Applications. It's signed and notarised by Apple, so it opens normally. After that it updates itself.

Needs macOS 15.4 or later on an Apple silicon Mac.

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

### Windows (in progress)

`Windows/DewMail` is a WinUI 3 (.NET 10) version with the same design, for Gmail. It needs the .NET 10 SDK, and
Windows 10 2004 or later (Windows 11 recommended).

Signing in needs a Google OAuth client of type **Desktop app** (the Mac's iOS client can't redirect back to a desktop
app). Create one in the same Google Cloud project, then copy `Windows/DewMail/oauth.example.json` to `oauth.json`
and fill in its ID and secret (or drop in the JSON file Google gives you). It isn't committed to git.

```
cd Windows/DewMail
dotnet build -p:Platform=x64
bin/x64/Debug/net10.0-windows10.0.22621.0/DewMail.exe            # add --sample for sample mail only
```

To release it: `pwsh Windows/release.ps1 "what's new"` builds and packs the next version with Velopack into
`Windows/Releases` (`DewMailApp-win-Setup.exe` installs it for you, no admin needed). Add `-Publish` (with a
`GITHUB_TOKEN`) to upload it to GitHub as a pre-release tagged `win-<version>`, so the Mac's download link never points
at it. Installed copies check for a new version daily, download it quietly and use it the next time they open
(Settings → Account → Check for Updates does it now). `Windows/install.ps1` is the older by-hand install, kept for quick
local builds.

What works so far: Google sign-in; the inbox, Starred, Sent, Archive, Spam, the Bin, labels and search with its
filters; designed HTML emails shown safely (no scripts, trackers blocked, pictures on request, dark mode); quotes
trimmed; attachments (open, download, Save As); invitations (Accept / Maybe / Decline) and one-click unsubscribe;
conversations in their own window; archive, star, read and delete with undo; offline changes; the Mac's single-key
shortcuts (Ctrl+/ lists them); read tracking with notifications; and writing: new emails, Reply, Reply All and
Forward (replies at the bottom of the conversation), formatting, your "Send mail as" addresses and Gmail signatures,
name suggestions, attachments, drafts saved to Gmail as you type, Track and Notify (each person tracked separately
on group emails), Send with undo, and Send Later. Also new-mail notifications (with Archive, Mark as Read, Delete and Reply right in the
notification), the unread count on the taskbar icon, a Settings window (Ctrl+,) with signatures you can write and edit,
and a divider you can drag (double-click it for automatic). Not yet: a proper installer with updates.

Read tracking on Windows: set the server and key in Settings → Read tracking. The Mac keeps which emails are
tracked in iCloud, so Windows finds them itself by looking for the tracking image in your recent sent emails (once
each). Emails tracked per person show only the opens of the person whose copy Gmail kept in Sent.
