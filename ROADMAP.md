# What is missing

Where SquadsMac stands against `squads-cli`, which does the work, and against
`squads-app`, the Android client that got there first.

The app calls 26 CLI commands today: `chats list`, `chats messages`,
`chats send`, `chats reply`, `chats read`, `chats receipts`, `chats react`,
`chats reactions`, `chats edit`, `chats delete`, `chats download-file`,
`chats download-image`,
`emoji list`, `emoji image`, `users me`, `users photo`, `users presence --set`,
`users presence --users`, `auth login`, `calendar list`, `teams channels`,
`mail folders`, `mail list`, `mail mark`, `mail attachments`, and the
long-lived `watch`.

## Possible today

The CLI already does these. Only the window is missing.

| Feature | Command | Note |
|---|---|---|
| Channel actions | `teams post`, `teams reply`, `teams react` | Channels are read-only: no posting, replying or reacting |
| Start a chat | `chats create`, `chats send --to` | You can only talk in chats that already exist |
| Search | `search`, `chats list --search` | squads-app has a search screen |
| Mentions | `chats mentions`, `feed --mentions-only` | A mention raises a banner as it lands. There is nowhere to see the ones you missed |
| Mail actions | `mail reply`, `mail forward`, `mail move`, `mail delete`, `mail download`, `mail search` | Mail is read only, as in squads-app. Replying goes through Outlook on the web |
| Calendar actions | `calendar rsvp`, `calendar join`, `calendar show` | The calendar is read-only: no answering, joining or details. A badge for unanswered invitations waits on this: without a way to answer, it was noise |

## Needs the CLI first

- **Files in a reply.** `chats reply` takes images but no file, so the window
  sends the files in a second message.
- **Sending typing indicators.** Neither project can send a `Control/Typing`
  message, so nobody sees you composing. Both parse it on the way in.
- **Some images inside an email.** A mail body points at its inline images by
  `cid:`, and `mail attachments` gives their bytes but not the `contentId`
  that would match them. The window matches by file name, or takes the only
  image when there is one; two unnamed images are left blank rather than
  guessed. Adding `content_id` to the CLI's `MailAttachment` would settle it.
- **More than 10 mail folders.** `mail folders` reads one page of Graph's
  answer, which holds 10. A mailbox with more never shows the rest in the menu.
- **The inbox in any language.** The CLI gives no folder id for the inbox, so
  the window finds it by its name in 7 languages. A Swedish or Japanese inbox
  is listed as an ordinary folder, and is not split into Focused and Other.
- **Focused Inbox turned off.** The CLI does not say whether it is on. When an
  organisation turns it off, the window still splits the inbox, and mail Graph
  classes as Other is missing from the default list and from the badge.

## The largest hole

Channels are read only. Posting, replying and reacting in a channel is the
largest gap against squads-app, and the CLI already does all three.
