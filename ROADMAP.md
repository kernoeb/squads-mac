# What is missing

Where SquadsMac stands against `squads-cli`, which does the work, and against
`squads-app`, the Android client that got there first.

The app calls fifteen CLI commands today: `chats list`, `chats messages`,
`chats send`, `chats reply`, `chats read`, `chats receipts`, `chats react`,
`chats reactions`, `chats download-file`, `chats download-image`, `emoji list`,
`emoji image`, `users me`, `users photo`, and the long-lived `watch`.

## Possible today

The CLI already does these. Only the window is missing.

| Feature | Command | Note |
|---|---|---|
| Teams channels | `teams list`, `teams channels`, `teams messages`, `teams post`, `teams reply`, `teams react` | A whole screen in squads-app |
| Send attachments | `chats send --attachments` | Files can be downloaded but not sent |
| Start a chat | `chats create`, `chats send --to` | You can only talk in chats that already exist |
| Search | `search`, `chats list --search` | squads-app has a search screen |
| Mentions | `chats mentions`, `feed --mentions-only` | Nothing says you were mentioned |
| Mail and calendar | `mail`, `calendar` | squads-app has both. Whether this app should is a decision, not a gap |

## Needs the CLI first

- **Sending typing indicators.** Neither project can send a `Control/Typing`
  message, so nobody sees you composing. Both parse it on the way in.
- **Editing and deleting your own messages.** No command for either.

## The largest hole

Teams channels is the largest hole against squads-app, but it is a second way to
navigate the whole app, so it is a day rather than an hour.
