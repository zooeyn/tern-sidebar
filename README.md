# tern-sidebar

A [Tern](https://stencil.so/tern) plugin that replaces Tern's list of tabs in the sidebar with its own, grouped by session.

- Three moving dots, and a light passing over the name: working
- Moon: the chat is asleep. Tern stops chats you haven't used for a while to save memory, and they wake when you type. A blue dot goes first; the card then still says "Asleep".
- Blue dot: something finished there that you haven't looked at, or you marked it unread. It shows once the chat stops working.
- Orange dot: an agent is waiting on you
- Pencil: you typed a message there and haven't sent it. It is hidden in the tab you are in, and while you hover (the card says "Unsent draft"). A sleeping chat keeps the pencil it had. Only Tern's own chats have it, not `claude` in a plain terminal.
- Pull request icon: the PR this chat is about, in Linear's icons and colors (draft, open, closed, merged). A red dot on it means a check failed or changes were requested, a yellow one that checks are running, a green one that it is approved and can be merged. It opens up to its number under the pointer. Click it to open the PR. With several PRs a small number at its corner says how many, it opens up to "4 PRs", and a click lists them. See [Pull requests and tickets](#pull-requests-and-tickets).
- Linear logo: the chat's ticket. It opens up to the ticket's number under the pointer. Click it to open the PR's diff in Tern or the ticket in your browser; without a PR it goes straight to the ticket. Several tickets show and open the same way as several PRs.
- The drawer under the list: the tickets, pull requests, links and files of the chat in front. See [The drawer](#the-drawer).
- A tab's color goes on its name, blue dot and working dots
- The arrows above the list, or ⌃⌥[ and ⌃⌥], go back and forward through the tabs you were on, like a browser. Closed tabs are skipped. The history starts over when Tern or the plugin restarts.
- The gear next to them opens the settings: whether a click on a link opens a split or your browser, whether PR links go to Linear's diff instead of GitHub (off at first; the right-click menus still have both), and which groups the drawer has, or none at all. Also in the command palette, as **Sidebar settings**.
- Click a row to go to its tab, or a session's name to fold it. A session's name stays at the top while you scroll through its tabs, and going to a tab that is out of view scrolls to it. A folded session keeps its dot if something inside is unread.
- A chat split beside a browser destination (the Agent Crossing village, say) gets its own row, indented under the tab's, with its own name, state and drawer. Clicking it focuses that split. A chat that would repeat the tab's name, or sits beside a file or viewer the chat opened, folds into the tab's single row, which shows the chat. A plain one-chat tab stays one row.
- Drag a tab to reorder it, or into another session. Dropping it on a session's name puts it first there.
- Drag a split onto a tab to join it, or onto a session's name to give it its own tab there.
- Middle-click a tab to close it.
- Hover a session for **+** (new tab), or a tab for **×** (close) and a card with its full name, folder, shortcut, CPU and RAM. For a running Claude chat, that is the folder Claude is really in, even if Tern has it wrong.
- Right-click a tab: mark unread, copy a link to the chat (as Tern's own: opening it brings the chat forward while it is still open), rename, color (picked by dot), move, new tab, lock session, close.
- Right-click a session: new tab, rename, set folder, lock, collapse. With a folder set, new tabs in that session (⌘T or **+**) always start there. Without one they start in the current tab's folder, as in Tern.

Closing asks first when a program is running (not for an idle shell or chat), and a locked session's tabs can't be closed from here.

## Install

```sh
tern plugin link ~/Documents/git/tern-sidebar
```

After an edit: `tern plugin reload tern-sidebar`. To turn it off and get Tern's list back: `tern plugin unlink tern-sidebar`.

CPU and RAM cover the tab's programs and everything they started. 100% CPU is one full core. They are measured only while you hover.

## Pull requests and tickets

A chat is linked to a PR and a ticket by the first of these that fits, and keeps its link until a better one turns up:

1. What you set with right-click > **Link PR or ticket…**: a PR link or number, or a ticket like `SW-1234`. Empty goes back to automatic, and `none` means no link.
2. The branch of the worktree it is in, or a ticket in the worktree's folder name (`ironsite-sw5841`).
3. The branch it switched the main checkout to. Only the chat that was working at that moment gets it. If two were, neither does.
4. A ticket in the chat's name.

GitHub is asked about all linked PRs in one request, once a minute and when you hover. A new one is asked about right away, and stacks are followed one PR at a time, only for the chat in front. It uses the [GitHub CLI](https://cli.github.com), so `gh auth login` has to be done once. Linear is never asked: the ticket is only a link, and its title comes from the comment Linear's bot leaves on the PR, so a ticket without a PR shows just its number. Its workspace and the ticket prefix are at the top of `links.luau`.

### Several in one chat

The link above is the chat's main one. `chats.py` adds the others the chat worked on, from the files Claude Code keeps in `~/.claude`:

- PRs that Claude Code itself recorded for the chat
- the tickets of those PRs, and tickets that Claude created, changed or commented on

A PR or ticket that was only mentioned isn't counted; it is under **Mentioned** in the drawer. In a list, a click opens the item the way the settings say, and its submenu has the other ways. `none` in **Link PR or ticket…** hides these too.

It runs every 5 seconds while a chat works, else once a minute, and reads only what is new. What it found is kept in `~/Library/Caches/tern-sidebar`, which is safe to delete. A sleeping chat's file is looked up in Tern's own `daemon.state`; that isn't a documented format, so a Tern update could break it for chats that haven't been awake since the plugin was installed.

A tab with several chats shows the links of the one in front.

### The drawer

The drawer under the list follows the tab you are in. Click its top edge to close or open it, or a group's name to fold that group; both are remembered, for all chats.

- **Tickets** and **Pull requests**: what the chat worked on, the same ones its icons show
- **PR stack**: when a PR of the chat is based on another PR's branch, or has others based on its own, the whole stack is here, drawn like Linear's: the last to merge on top, side branches a step to the right. The dot has the PR's state: gray for a draft, green open, purple merged, red closed. The chat's own PRs are bright. Titles leave out their "feat(server):", and the full one is under the pointer, with checks and review. A PR that GitHub moved to `main` when the one under it merged stays in the stack, but is only found from its own side, so a chat with just the lower PR may not show it.
- **Links**: other links Claude gave, newest first. Links in code blocks, and the ones you sent, are left out.
- **Files**: documents, images, spreadsheets and the like that Claude wrote, or named and that were created during the chat, and pages it published on claude.ai. Newest first. Code, Claude's memory and settings, scratch files it never named, files you named first, and deleted ones are left out.
- **Mentioned**, folded at first: tickets and PRs that came up in what you or Claude wrote. A PR given only as a number, like "PR #123", is taken to be in the chat's own repo. At most 20 of each.

If a split of the tab already has it, that one comes to the front instead of a second one opening. An item under the pointer has two buttons: a split next to the chat, and your browser. A click on the rest of it does the one from the settings, your browser at first. Right-click it for a PR's diff. A file opens in the app for its kind instead of the browser (a zip or apk is shown in Finder), and its right-click menu has **Show in Finder**.

Clicking the PR icon opens your browser, or a split if the settings say so. Right-click > **PR #123** or **SW-1234** lets you choose between your browser and Tern, a split next to the chat: PRs in Tern's own GitHub view, tickets and diffs in Tern's browser, which needs its own sign-in to Linear. The diff is in the ticket's menu, or in the PR's if there is no ticket.

## Following Claude into a worktree

When a Claude chat switches to another git worktree, Tern doesn't notice: it keeps showing the old folder, and its Git view (⌥⌘G) opens the old checkout. `claude/tern-worktree.py` is a Claude Code hook that tells Tern about the move. It is separate from the plugin, and works without it.

1. Link it into Claude's hooks folder:

   ```sh
   mkdir -p ~/.claude/hooks
   ln -s ~/Documents/git/tern-sidebar/claude/tern-worktree.py ~/.claude/hooks/tern-worktree.py
   ```

2. Add this to `~/.claude/settings.json`, merging it with any `hooks` already there:

   ```json
   {
     "hooks": {
       "PostToolUse": [
         {
           "matcher": "EnterWorktree|ExitWorktree",
           "hooks": [
             { "type": "command", "command": "python3 -I ~/.claude/hooks/tern-worktree.py", "timeout": 10 }
           ]
         }
       ]
     }
   }
   ```

3. Claude only switches when it uses its EnterWorktree tool, not after a plain `git worktree add`. To make it do that, add a rule to `~/.claude/CLAUDE.md`:

   ```md
   - When I ask for a worktree, create it next to the main checkout as `../<repo>-<ticket or short name>` with `git worktree add`, then switch this session into it with the EnterWorktree tool, passing its `path`.
   - If I don't mention a worktree, work in the current checkout.
   ```

Then start a new chat. Claude asks before it enters a worktree outside the repo's `.claude/worktrees/`.

## Files

| File | What it does |
| --- | --- |
| `chats.py` | Finds the PRs, tickets, links and files of each chat, in Claude Code's files |
| `window.luau` | Reads tabs, panes and agents once a second, keeps unread marks and folds, acts on clicks |
| `links.luau` | Works out each chat's PR and ticket, and asks GitHub about the PRs |
| `settings.luau`, `settings.css` | The settings window |
| `side.luau` | Draws the rows and the right-click menus |
| `side.css` | How it looks |
| `claude/tern-worktree.py` | The Claude Code hook above |
| `frame.css` | Hides Tern's list and filter box, and fills the sidebar with the panel |

Errors show as toasts in Tern and in `~/Library/Logs/Tern/tern.log`.
