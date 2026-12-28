# Simple UI for Tern

A simpler view for [Tern](https://github.com/stencil-hq/tern): buttons with names, projects, files in tabs and no technical details in sight. It is for people who want to chat with an assistant, not run a terminal.

![Chats from several projects in one list, and one with two files open in tabs, in the Windows 11 theme](docs/screenshot.webp)

## What changes

- **A sidebar with names:** New chat, Projects, Files, Carly, Settings and Notifications, with two icons at the top to search and to hide it. Hidden, it comes out when the pointer rests on the window's edge.
- **Your chats in one list:** those of every project, each with its project's name under it, the last used first, in a list that scrolls, with **See all** under it. The button beside **Chats** groups them by project instead, where the last 3 projects you used stay open.
- **A menu in each chat:** the **…** beside the model has what one does most: stop it doing something again, so that the assistant writes itself a rule (`/omfg`), go back, copy, rename, ask something aside and see how much is left. **More** has the rest. **Tips** is a list of all one can do and how, with the keys and the symbols and words omp understands in a message (`->`, `ultrathink`, `workflowz`…), searched by typing; choosing one does it, asking first what for. Choosing one does it at once, and one that needs something from you asks for it. There are no commands to learn: omp's own list of them, which came up on typing `/`, is out of the way. A new chat shows what a key does instead of omp's technical tips. This part is an omp extension that the plugin keeps in `~/.omp/agent/extensions/simple-ui.ts`; delete that file if you remove the plugin. Chats already open get it when opened again.
- **A page of projects:** a card for each, with a search. Inside, its chats, its instructions, its rules and its files. A rule is written once, for that project, for every project in the same folder or for all chats, and can step in when the assistant writes certain words. Those made with `/omfg` are there too. Rules can also go in a named group, such as Research, that any project can use; each one chooses whether it only uses the group or can also change its rules. New ones are folders in `Documents/Projects`.
- **Closed projects come back:** reopen one with the chats it had, open one of them or start another. Every folder with chats is there, however long ago you closed them.
- **A real file browser:** Files opens Tern's own, with icons, columns, previews and back and forward, beside the chat. Pressing it again closes it.
- **Files in tabs:** they open beside the chat in Tern's own viewer, one tab per file. The × at the end closes them all at once.
- **Nothing moves on its own:** when an assistant opens a file, you go on typing in the chat you are in, even if the file is another chat's. A file takes the keyboard only when you press inside it, and the message box stays as it is. Tern's keys and menus that split, float, park, zoom or move panes do nothing here, and a terminal or a web page opens in a tab of its own.
- **No technical details:** the assistant's steps, tokens, git and the advanced pages of Settings are hidden.
- **Less memory:** chats you haven't used or looked at for an hour, or the time you choose, go to sleep, and typing in one wakes it. When the computer runs low, a **Free up memory** button appears.
- **Usage limits with your saved resets:** for any provider that reports them, such as Claude or Codex: what you've used, when it renews in your own time zone, and a button to use a saved reset, which asks first. Each provider has its own widget: choose which to show in **Edit widgets**.
- **Themes:** Windows 11, Claude and dsh, each in dark and light.

It speaks English and Spanish, following Tern's language, and so does the **inference** mark that assistants put beside what they haven't checked.

## Install

```sh
tern plugin install https://github.com/I0-oX/tern-simple-ui
```

Then press `Ctrl+Shift+P` in Tern and choose **Use the simple view**. This changes some of Tern's settings: the layout, tabs at the side, new blocks being chats, and letting chats sleep.

### Themes

Themes are copied separately:

```sh
mkdir -p ~/.config/tern/themes
cp "$(tern plugin dir)"/simple-ui/themes/*.css ~/.config/tern/themes/
```

On Windows, in PowerShell:

```powershell
New-Item -ItemType Directory -Force "$env:APPDATA\Tern\themes"
Copy-Item "$(tern plugin dir)\simple-ui\themes\*.css" "$env:APPDATA\Tern\themes"
```

Pick one in **Settings → Appearance**, where they come first in the list.

## Options

Find them by name with `Ctrl+Shift+P`:

| Option | What it does |
| --- | --- |
| Use the simple view | Places the buttons and sets Tern up |
| Show or hide technical options | Brings back what this view hides |
| How to show the chats | All together, or under their projects |
| Fold or keep open the projects you don't use | On by default, when they are grouped by project |
| Put idle chats to sleep on their own… | After an hour by default; choose another time, or never |
| Free up memory | Puts the chats you haven't used in the last 5 minutes to sleep now |
| Close old chats now… | Closes, once, the chats without messages for longer than you choose, and says first how many there are |
| Close idle chats on their own… | Closes the chats without messages for the days you choose, with the files open beside them. Off by default. A chat sharing its tab with a terminal or unsaved changes stays |

## Before you use it

- Tested with Tern 1.0.4 on Linux. Windows is supported but hasn't been tried on a real one yet: if something fails, please open an issue. The low-memory warning works on both, but not on macOS.
- Sleeping chats rely on Tern's hibernation, which is experimental. The chat you're looking at never sleeps or closes on its own, nor do chats that are working, have programs running or have no messages yet.

## Uninstall

```sh
tern plugin remove simple-ui
```

The settings changed by the simple view stay as they are; you can change them in Settings. Its usage limits leave the bar with it: to get Tern's own back, add its usage widgets from **Edit widgets**.

## License

[MIT](LICENSE)
