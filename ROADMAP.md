# What is missing

Where SquadsMac stands against `squads-cli`, which does the work, and against
`squads-app`, the Android client that got there first.

The app calls twelve CLI commands today: `chats list`, `chats messages`,
`chats send`, `chats read`, `chats react`, `chats reactions`,
`chats download-file`, `chats download-image`, `emoji list`, `emoji image`,
`users me`, `users photo`, and the long-lived `watch`.

## Possible today

The CLI already does these. Only the window is missing.

| Feature | Command | Note |
|---|---|---|
| Reply with a quote | `chats reply` | squads-app quotes the message in a blockquote. There is no reply here at all |
| Teams channels | `teams list`, `teams channels`, `teams messages`, `teams post`, `teams reply`, `teams react` | A whole screen in squads-app |
| Send attachments | `chats send --attachments` | Files can be downloaded but not sent |
| Start a chat | `chats create`, `chats send --to` | You can only talk in chats that already exist |
| Search | `search`, `chats list --search` | squads-app has a search screen |
| Mentions | `chats mentions`, `feed --mentions-only` | Nothing says you were mentioned |
| Presence | Already on the push stream | The events arrive and are dropped in `Conversation.apply`. A dot beside a name is nearly free |
| Mail and calendar | `mail`, `calendar` | squads-app has both. Whether this app should is a decision, not a gap |

## Needs the CLI first

- **Sending typing indicators.** Neither project can send a `Control/Typing`
  message, so nobody sees you composing. Both parse it on the way in.
- **Editing and deleting your own messages.** No command for either.
- **Notifications.** The push stream already carries what is needed, so this is
  window work, but it needs a rule for what is worth interrupting someone over.

## Suggested order

1. **Presence.** The data already arrives and is thrown away. Smallest change,
   visible at once.
2. **Reply.** `chats reply` exists, and this is what you miss within a minute of
   real use.
3. **Notifications.** What makes it an app you leave running rather than one you
   open.

Teams channels is the largest hole against squads-app, but it is a second way to
navigate the whole app, so it is a day rather than an hour.
