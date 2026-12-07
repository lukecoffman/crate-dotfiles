# Crate VM dotfiles

Desktop and writing configuration for the Arch Linux ARM guest in Crate. Files are laid out relative to `$HOME`. They are generated from the Mac dotfiles by `prepare-workstation.py` in the Crate-VM workspace, so edit the generator rather than these files.

| Path | Contents |
| --- | --- |
| `.config/i3`, `.config/rofi`, `.config/zathura`, `.Xresources`, `.local/share/applications` | AeroSpace-style i3, Rofi launcher, Catppuccin Mocha theme, Writing launcher |
| `.config/nvim` | Neovim LaTeX setup adapted from the Mac |
| `.local/share/nvim/atomic-writing` | Atomic Writing plugin and CLI |
| `smoke.tex` | Disposable VimTeX test document |

## Get it onto the guest

```sh
git clone https://github.com/lukecoffman/crate-dotfiles ~/crate-dotfiles
```

Update later with `git -C ~/crate-dotfiles pull`.

## Apply

Apply the desktop first. Back up and compare each live file before replacing it, and keep any guest-specific startup lines from the live i3 config. Run `i3 -C -c <candidate>` before reloading. If the launcher fails, `Alt+Shift+;` then `t` opens xterm.
