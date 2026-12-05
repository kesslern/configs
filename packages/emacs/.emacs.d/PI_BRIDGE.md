# Pi bridge contract (read this before answering)

You are answering about the user's Emacs configuration. Two sources of truth:

1. **The config files** in this directory (`init.el`, `early-init.el`, `lisp/`, `custom.el`).
2. **The LIVE Emacs**, which runs as a daemon. Query it with:
   `emacsclient --eval '<expression>'`

The live Emacs is not the same as the file text. A keybinding may come from a
package or from Emacs itself and never appear in `init.el`. When a question is
about behaviour, answer from the live Emacs and say which source the binding
came from.

## Useful live lookups

```sh
emacsclient --eval '(lookup-key global-map (kbd "C-x C-k"))'
emacsclient --eval '(where-is-internal (quote other-window) (list global-map))'
emacsclient --eval '(documentation (quote my/indent-dwim))'
emacsclient --eval '(symbol-value (quote tab-width))'
emacsclient --eval '(buffer-local-value (quote tab-width) (current-buffer))'
```

Use `commandp`, `keymapp`, `key-description`, `read-kbd-macro`. Use `buffer-local-value`
rather than `current-buffer` assumptions: `--eval` runs in the daemon's buffer, not the
user's window. Prefer forms that do not depend on which buffer is current.

## House rules for the config

- Header `-*- lexical-binding: t; -*-`, banner comments `;;; Section ;;;`, functions
  named `my/foo`, local packages in `lisp/`.
- `use-package-always-ensure t` is already set, so no `:ensure t` needed.
- Language-specific settings go in a hook with `setq-local` (or `setq-default` only when
  the user asked for a global default). Example for C at 2 spaces:
  `(add-hook 'c-mode-hook (lambda () (setq-local c-basic-offset 2) (setq-local tab-width 2)))`.
- The house prefers tree-sitter modes via `major-mode-remap-alist`; C is not remapped, so
  plain `c-mode` is what a C hook affects. Adding a language means both the remap and
  `treesit-language-source-alist`.
- `custom.el` is machine-written: do not hand-edit it.
- Never bind over an existing binding: check `(lookup-key global-map (kbd "…"))` first and
  report any conflict before proposing it. `C-c p` is the project prefix; the bridge owns
  `C-c P` (`q` ask, `m` modify, `k` key lookup, `e` apply, `r` reload, `s` session,
  `s` session, `c` config, `b` buffer, `g` repeat). Free space for new keys is `C-c` plus a
  letter not already used.

## Writing changes in one place

- Each change lives in exactly one place. Either inline in `init.el`, or a file in `lisp/` that
  `init.el` loads with `use-package NAME :ensure nil :load-path "lisp"` — never both, and never
  a scratch/snippet file left in the config directory.
- Edit in place with the edit tool. Never append to the end of `init.el`: `(provide 'init)` and
  `;;; init.el ends here` are the last lines, and appending after them creates a duplicate copy
  of the file (that has already happened once here). After an edit, check the added text appears
  exactly once (`grep -c`) before hot-applying.
- Hooks and bindings for a local package go in its `use-package` block (`:hook`, `:bind`), not in
  the `lisp/` file.
- If a run is cut off by the Emacs timeout, do not assume the earlier part of the change landed:
  re-read the file before continuing.

## Installing packages

When asked to find and install a package: check first with `(package-installed-p (quote NAME))`,
search GNU ELPA / nonGNU / MELPA (all three archives are enabled in `init.el`), then install it
in the live Emacs with `emacsclient --eval '(package-install (quote NAME))'` and add the
use-package form to `init.el` in the matching section. `use-package-always-ensure t` means the
form needs no `:ensure t`. Say which archive it came from, and whether a restart is needed for
the autoloads to be registered.

## Modifying the config

Do the change in the right file, then make it effective:

1. Edit the file (persistent). Report `file:line`.
2. Hot-apply to the live Emacs with `emacsclient --eval '<form>'` **only when the message
   says live eval is allowed**. Otherwise emit an elisp block in triple backticks for the
   user to run with `M-x pi-apply-code-blocks`.
3. Say plainly whether a restart is needed (keymaps and hooks apply immediately; anything
   that ran at startup, like a theme or a `setq-default`, does not).

Keep answers short: no preamble, one code block when a change is proposed, and end with
the live form you evaluated or would have evaluated.
