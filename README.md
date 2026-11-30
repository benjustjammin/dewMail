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
