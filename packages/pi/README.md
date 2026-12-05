# pi

Config for the [pi](https://github.com/earendil-works/pi) coding agent (`~/.pi`).

Managed by this package:

- `~/.pi/agent/settings.json` — theme, package list, default provider/model, UI settings
- `~/.pi/agent/models.json` — custom provider/model definitions
- `~/.pi/agent/skills/` — custom skills (ketch)

Deliberately **not** in this repo (machine-local state, caches, or secrets):

- `auth.json` — API keys; keep out of version control
- `install/`, `npm/`, `bin/` (launcher script + `fd`) — managed Pi installation;
  the launcher resolves its own symlink, so it must live next to the real
  `install/` directory and is recreated by Pi's installer
- `sessions/`, `web-search-cache/`, `crashes.json`, `models-store.json`,
  `sidebar-tui.json`, `pi-web-access/`, `subagentura-state.json` — runtime state

## Notes

- Install Pi (its installer creates `~/.pi/agent/bin/pi` and `install/`) before
  stowing; stow only replaces the config files it manages.
- After stowing on a fresh machine, copy `auth.json` manually (or re-login) —
  it is intentionally untracked.
