# NeoVim Hackatime

This plugin records the time you spend coding in NeoVim and sends it to [Hackatime](https://hackatime.hackclub.com), Hack Club's coding time tracker. It starts by itself and works in the background while you move around, edit and save files.

You need NeoVim 0.10 or newer, on Windows, macOS or Linux. Run `nvim --version` to see which one you have.

If you use NeoVim inside VS Code, with the vscode-neovim extension, use the [Hackatime extension for VS Code](https://marketplace.visualstudio.com/items?itemName=hackatime.hackatime-time-tracker). This plugin records nothing there.

## Install

### 1. Remove the old plugin

If you use `wakatime/vim-wakatime`, delete it from your plugin list and restart NeoVim. This plugin records nothing while the old one is loaded.

### 2. Get your API key set up

Go to https://hackatime.hackclub.com/setup and follow the steps. They save your key in a file called `.wakatime.cfg` in your home folder.

You can skip this step if another plugin on this computer, such as the old one, already sent your time to Hackatime. If it sent your time to WakaTime instead, do follow the steps, because Hackatime needs its own key.

The setup replaces the whole `.wakatime.cfg` file. If you added lines to it yourself, such as `disabled = true` or `sync_ai_disabled = true`, add them again afterwards. Otherwise recording and reading AI chat logs are back on.

### 3. Add the plugin

Both ways below need `git` on your computer.

With [lazy.nvim](https://github.com/folke/lazy.nvim), add this to your plugin list:

```lua
{ "hackclub/neovim-hackatime", lazy = false }
```

If each of your plugins has its own file, the line is `return { "hackclub/neovim-hackatime", lazy = false }`.

With `vim.pack`, the plugin manager built into NeoVim 0.12 and newer, add this to your `init.lua`:

```lua
vim.pack.add({ "https://github.com/hackclub/neovim-hackatime" })
```

Then restart NeoVim. The first time, `vim.pack` asks whether to install the plugin. Say yes.

Reading AI chat logs is on by default. [AI chat logs](#ai-chat-logs) says what that means and how to turn it off.

### The uploader

The plugin sends your time through a small program called `hackatime-cli`. The first time NeoVim starts with the plugin, it downloads that program from [Hack Club's GitHub releases](https://github.com/hackclub/hackatime-cli/releases), checks it against the checksum listed there (a fingerprint of the file), and puts it in the `.wakatime` folder in your home folder. It looks for updates when NeoVim starts, at most once every 4 hours.

- Windows 10 and 11 already have the tools this needs.
- Linux and macOS need `curl` and `unzip`. `wget` works in place of `curl`, except the small BusyBox version that Alpine Linux comes with. `bsdtar` works in place of `unzip`. Checking the file takes `sha256sum` or `shasum`, and most systems have one of them.

If `hackatime-cli` is already on your PATH (the folders your system searches for programs), the plugin uses that copy and leaves updating it to you. If there is no `hackatime-cli` but you have `wakatime-cli`, it uses that as a backup.

## Check that it works

Keep working on a file for a few minutes, then run these in NeoVim:

- `:HackatimeToday` shows your coding time today.
- `:HackatimeInfo` shows the versions, whether your API key was found, when the last upload was, and the reason if nothing is being recorded. It doesn't show the key itself.

The uploader sends your time at most every 2 minutes, and only while you're active. In between, it keeps new time on your computer, even when `:HackatimeInfo` shows that the last upload went well. What is left when you stop goes out the next time you use NeoVim.

## Updating

When a new version is out, the plugin shows a short message with the command to run. You see it once per version, and `:HackatimeInfo` keeps showing it until you update.

With lazy.nvim:

```vim
:Lazy update neovim-hackatime
```

With `vim.pack`, run this, then type `:w` to confirm:

```vim
:lua vim.pack.update({ "neovim-hackatime" })
```

With another plugin manager, use its own update command. For vim-plug that is `:PlugUpdate neovim-hackatime`.

If the Hackatime setup installed the plugin for you, go through https://hackatime.hackclub.com/setup again. It replaces your `.wakatime.cfg`, see [step 2](#2-get-your-api-key-set-up).

Then restart NeoVim. If you locked the plugin to one version in your plugin list, change that first.

To find out about new versions, the plugin reads its newest version number from GitHub about once a day. It sends nothing about you or your code. Set `check_updates = false` in [Settings](#settings) to turn this off.

Version 1.0.0 can't show the message yet, so update that one yourself.

## Settings

You only need `setup` if you want to change something. These are the defaults:

```lua
require("hackatime").setup({
  cli = "hackatime",
  cli_path = nil,
  ai_transcripts = true,
  check_updates = true,
})
```

| Setting | What it does |
|---|---|
| `cli` | Which uploader to look for first. Set it to `"wakatime"` to use a `wakatime-cli` you installed yourself. The plugin doesn't download that one. |
| `cli_path` | The full path to an uploader, if you want to pick the exact file. On Windows it has to end in `.exe`. The plugin doesn't download or update anything when this is set. |
| `ai_transcripts` | Whether the uploader may read AI chat logs. See [AI chat logs](#ai-chat-logs). |
| `check_updates` | Whether to look for new versions of the plugin and tell you about them. See [Updating](#updating). |

With lazy.nvim, put your settings in `opts` and leave out the `setup` call:

```lua
{
  "hackclub/neovim-hackatime",
  lazy = false,
  main = "hackatime",
  opts = { ai_transcripts = false },
}
```

With `vim.pack`, call `setup` on a line after `vim.pack.add`.

The plugin also follows these lines in `.wakatime.cfg`, under `[settings]`:

| Line | What it does |
|---|---|
| `disabled = true` | Stops recording. |
| `status_bar_enabled = false` | Makes the status line text below empty. |
| `debug = true` | Helps to find problems. The plugin writes `hackatime.log`, in the folder that `:echo stdpath("log")` shows. The uploader writes more detail to its own log, `wakatime.log`, in the `.wakatime` folder. Turn it off when you're done, because of what [error reports](#error-reports) can then include. |

## Today's time in your status line

`require("hackatime").status()` returns today's time as text. It is empty until the first answer arrives. To add it to NeoVim's own status line:

```lua
vim.o.statusline = "%f %m%=%{v:lua.require'hackatime'.status()} "
```

If you use a status line plugin such as lualine, add this function to one of its sections:

```lua
function() return require("hackatime").status() end
```

## What is sent

- the file's full path, its project, git branch and language, and how many folders deep the project is
- the names of the libraries the file imports
- the time, your line and cursor position, and how many lines the file has
- how many lines were added, removed or changed, by you or by AI
- whether you saved, and whether you were debugging, building or coding with AI
- your computer's name, system and time zone, and the versions of NeoVim, the plugin and the uploader
- your API key, so Hackatime knows the time is yours
- details about AI use, listed under [AI chat logs](#ai-chat-logs)

The uploader has its own settings for hiding things such as file names, branch names and imports. They go in `.wakatime.cfg` too and are listed in the [uploader's guide](https://github.com/hackclub/hackatime-cli/blob/develop/USAGE.md).

If you want your time to count for a Hack Club program, leave `hide_file_names` and `hide_project_names` off. Programs don't accept hidden names. Hackatime's [privacy page](https://hackatime.hackclub.com/docs/configuration/privacy) says more about these settings.

### Error reports

If the uploader crashes, or finds that the time it saved on your computer is damaged, it sends an error report to Hackatime. The report can include file paths and part of the uploader's log.

With `debug = true`, that log can contain pieces of your AI chats, including code from them. Those pieces can go along with the report.

## What is never sent

- which keys you press (the plugin only remembers when the last key press was)
- the text you type or paste
- what is in your files (the uploader opens them on your computer to work out the language and imports)

The one exception is `debug = true`: [error reports](#error-reports) can then include pieces of AI chats, with any text or code in them.

## AI chat logs

This is on by default. AI coding tools such as Claude Code and Codex keep logs of your chats on your computer. When the uploader sends your time, it reads those logs to find out when AI worked on your files, and marks that time as AI coding.

Your own time in the same project can be marked as AI coding too, if you were only reading or moving around while an AI tool was working.

It covers AI tools you use outside NeoVim as well, in any project. On Windows, that includes tools inside WSL (Linux running inside Windows) while WSL is running.

AI activity from before you installed the plugin is normally not sent. But if you ran the Hackatime setup earlier, or another Hackatime or WakaTime plugin already had the uploader reading these logs, it starts from that point.

From the logs it sends:

- which files the AI read or changed and when, how many lines changed, and the project, git branch, language and imports of those files
- for chats, even ones that touched no files: the tool, the chat's ID, the time, how long your prompts were, and the project name and git branch of the folder the chat ran in
- the AI model and how many tokens were used (tokens are the pieces of text AI models count)
- for some tools, your subscription plan, which for Claude Code comes from its settings file

The text of your prompts is not part of this.

There are two ways to turn it off:

- In NeoVim only: set `ai_transcripts = false`, as shown in [Settings](#settings).
- In every editor that uses this uploader: add this line to `.wakatime.cfg`, under `[settings]`:

  ```ini
  sync_ai_disabled = true
  ```

When it is off, the uploader doesn't send the time this plugin marked as AI coding either.

If you turn it off and later on again, the uploader carries on from where it stopped, so AI activity from the time in between is sent too.

An old `wakatime-cli` may ignore `ai_transcripts = false` and still read the logs. Update it, or use `hackatime-cli`.

## Help

Start with `:HackatimeInfo`. It covers most problems.

- New time isn't showing: keep working for a few minutes, then run `:HackatimeToday` again. [Check that it works](#check-that-it-works) explains why.
- No API key was found, or it was rejected: go through https://hackatime.hackclub.com/setup again. It replaces your `.wakatime.cfg`, see [step 2](#2-get-your-api-key-set-up). Time recorded in the meantime is kept on your computer and goes out with a later upload.
- You were offline: your time is kept the same way and sent once you're back online. The very first start does need internet, because the uploader has to be downloaded before it can keep anything.
- Nothing is recorded: check that `wakatime/vim-wakatime` is gone from your plugins and that `.wakatime.cfg` doesn't say `disabled = true`. Only real files count, so a new buffer needs a name first (`:w name.txt`).
- The uploader could not be installed: check your internet connection and the tools listed under [The uploader](#the-uploader). The plugin tries again about every 10 minutes while NeoVim is open.
- The uploader is there but can't be started or run: something on your computer may be blocking it, such as antivirus or a rule set by your school. If you have a copy of `hackatime-cli` in a folder where programs may run, set `cli_path` to it, as shown in [Settings](#settings).

Still stuck? [Open an issue](https://github.com/hackclub/neovim-hackatime/issues) and paste what `:HackatimeInfo` says. It can include folder paths, so take your name out of them if you'd rather not share it.

## License

[MIT](LICENSE)
