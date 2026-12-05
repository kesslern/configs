;;; pi.el --- Ask the Pi harness about your Emacs config, and let it self-modify -*- lexical-binding: t; -*-

;;; Commentary:
;; Bridges this Emacs to the Pi dev harness.
;;
;; Two facts make the bridge work:
;;   1. `pi --print' is a non-interactive one-shot, so Emacs can spawn it and
;;      pass the question as an argument.
;;   2. init.el calls `server-start', so Emacs runs as a daemon and Pi can call
;;      back in with `emacsclient --eval'.  Pi can therefore answer about the
;;      LIVE Emacs (real keymaps, live variable values), not just the text of
;;      init.el, and it can hot-apply its own edits.
;;
;; Commands:
;;   M-x pi-ask                ask a question (prefix arg = modify mode)
;;   M-x pi-ask-modify         ask for a change: Pi edits files and hot-applies
;;   M-x pi-ask-region         ask about the active region
;;   M-x pi-ask-last           repeat the last question
;;   M-x pi-what-does-key-do   keybinding answer from the live Emacs, no tokens
;;   M-x pi-apply-code-blocks  evaluate the elisp blocks in the last answer
;;   M-x pi-reload-config      re-load init.el into the running Emacs
;;   M-x pi-config             open init.el
;;   M-x pi-reset-session      start a fresh Pi conversation
;;   M-x pi-term               run the interactive Pi REPL in a terminal buffer
;;
;; Prefix: C-c P (q ask, m modify, k key lookup, e apply, r reload, s session,
;; c config, b show buffer, g repeat last, t terminal).

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'seq)

(defgroup pi nil
  "Integration with the Pi dev harness."
  :group 'tools)

(defcustom pi/executable "pi"
  "Pi executable; an absolute path overrides the search."
  :type 'string
  :group 'pi)

(defun pi/resolve-executable ()
  "Find pi. An Emacs daemon often does not have it on PATH."
  (if (and (file-name-absolute-p pi/executable) (file-executable-p pi/executable))
      pi/executable
    (or (executable-find pi/executable)
        (let ((candidates (list
                           (expand-file-name "~/.pi/agent/bin/pi")
                           (let ((root (getenv "PI_MANAGED_INSTALL_ROOT")))
                             (and root
                                  (let ((ver (pi/current-managed-version root)))
                                    (and ver
                                         (expand-file-name
                                          (format "releases/%s/node_modules/.bin/pi" ver) root)))))
                           (expand-file-name "~/.local/bin/pi"))))
          (seq-find #'file-executable-p candidates)))))

(defun pi/current-managed-version (root)
  "Read the managed Pi version recorded under ROOT."
  (when-let* ((file (expand-file-name "current-version" root)))
    (when (file-readable-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (string-trim (buffer-string))))))

(defcustom pi/emacsclient "emacsclient"
  "emacsclient executable Pi uses to inspect and modify the live Emacs."
  :type 'string
  :group 'pi)

(defcustom pi/config-dir user-emacs-directory
  "Emacs configuration directory Pi works in: the one holding init.el.
init.el sets this to the git-tracked config dir, resolved through the
~/.emacs.d symlink."
  :type 'directory
  :group 'pi)

(defcustom pi/response-buffer "*Pi*"
  "Buffer Pi writes its answers to."
  :type 'string
  :group 'pi)

(defcustom pi/model nil
  "Model as provider/id. nil uses Pi's default."
  :type '(choice (const :tag "Pi default" nil) string)
  :group 'pi)

(defcustom pi/thinking "minimal"
  "Thinking level: off, minimal, low, medium, high, xhigh, max."
  :type 'string
  :group 'pi)

(defcustom pi/session-id "emacs-bridge"
  "Pi session id. Follow-up questions keep memory of earlier answers.
nil falls back to Pi's most recent session for the config directory."
  :type '(choice (const :tag "Use most recent session" nil) string)
  :group 'pi)

(defcustom pi/timeout-seconds 180
  "Kill the Pi process after this many seconds for query runs. 0 means no timeout."
  :type 'integer
  :group 'pi)

(defcustom pi/timeout-seconds-modify 600
  "Kill the Pi process after this many seconds for modify runs. 0 means no timeout.
Modify runs can make several tool calls, so they get a longer budget."
  :type 'integer
  :group 'pi)

(defun pi/timeout-for (mode)
  "Return the timeout in seconds to use for MODE (0 means no timeout)."
  (if (eq mode 'modify) pi/timeout-seconds-modify pi/timeout-seconds))

(defcustom pi/tools-query "read,bash"
  "Tools for read-only questions. bash is what lets Pi run emacsclient."
  :type 'string
  :group 'pi)

(defcustom pi/tools-modify "read,edit,write,bash"
  "Tools when Pi is allowed to change your config."
  :type 'string
  :group 'pi)

(defcustom pi/allow-live-eval 'confirm
  "Whether Pi may evaluate code in the live Emacs via emacsclient.
confirm asks once per modify run (default); always never asks; never means Pi
may only read state and edit files, and must hand you the forms to evaluate
yourself with `pi-apply-code-blocks'."
  :type '(choice (const :tag "Ask before each run" confirm)
                 (const :tag "Always allow" always)
                 (const :tag "Never allow" never))
  :group 'pi)

(defcustom pi/include-region t
  "Automatically send the active region as context when one is selected."
  :type 'boolean
  :group 'pi)

(defcustom pi/prompt-file nil
  "File appended to Pi's system prompt: house rules plus the bridge contract.
nil means PI_BRIDGE.md in `pi/config-dir'.  Pi also discovers AGENTS.md in the
config directory on its own."
  :type '(choice (const :tag "Auto: PI_BRIDGE.md in config dir" nil) file)
  :group 'pi)

(defun pi/prompt-file-path ()
  "Resolve the bridge contract file, honoring a nil (auto) `pi/prompt-file'."
  (let ((file (or pi/prompt-file (expand-file-name "PI_BRIDGE.md" pi/config-dir))))
    (and (file-exists-p file) file)))
(defvar pi-prefix-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "q") #'pi-ask)
    (define-key map (kbd "m") #'pi-ask-modify)
    (define-key map (kbd "k") #'pi-what-does-key-do)
    (define-key map (kbd "e") #'pi-apply-code-blocks)
    (define-key map (kbd "r") #'pi-reload-config)
    (define-key map (kbd "s") #'pi-reset-session)
    (define-key map (kbd "c") #'pi-config)
    (define-key map (kbd "b") #'pi-show-response-buffer)
    (define-key map (kbd "g") #'pi-ask-last)
    (define-key map (kbd "t") #'pi-term)
    map)
  "Prefix keymap for Pi commands. Bound to C-c P in init.el.")

;; An autoloaded keymap resolves through the symbol's function cell, so a plain
;; defvar is not enough for `:bind' to work before the file is loaded (Emacs
;; reports "Autoloading file ... failed to define function pi-prefix-map").
;; fset'ing the keymap to the symbol name makes the lazy path work too.
(fset 'pi-prefix-map pi-prefix-map)

;; ---------------------------------------------------------------------------
;;; Live Emacs introspection (ground truth, no tokens spent)
;; ---------------------------------------------------------------------------

(defun pi/describe-key (key &optional keymap)
  "Describe what KEY does in the live keymap, not in the file text.
KEY is a string such as \"C-x C-k\". Returns a string."
  (let* ((k (read-kbd-macro key))
         (map (or keymap global-map))
         (binding (lookup-key map k)))
    (cond
      ((keymapp binding)
       (format "%s opens a prefix keymap (%s); press another key to see what follows."
               (key-description k) (pi/keymap-name binding)))
      ((or (null binding) (integerp binding))
       (format "%s is unbound in the live %s.%s"
               (key-description k)
               (pi/keymap-name map)
               (if (integerp binding)
                   " A prefix of that sequence is defined, so it is an incomplete prefix."
                 "")))
      ((commandp binding)
       (format "%s runs `%s'\n\n%s"
               (key-description k)
               (pi/command-name binding)
               (string-trim (or (documentation binding) "no docstring"))))
      (t
       (format "%s is bound to a non-command: %S" (key-description k) binding)))))

(defun pi/keymap-name (map)
  "Best-effort name for keymap MAP."
  (cond
    ((symbolp map) (symbol-name map))
    ((and (listp map) (eq (car map) 'keymap) (consp (cdr map)))
     (or (and (symbolp (cadr map)) (symbol-name (cadr map))) "anonymous keymap"))
    (t "anonymous keymap")))

(defun pi/command-name (binding)
  "Name of command BINDING, handling lambdas."
  (if (symbolp binding) (symbol-name binding) "an anonymous command"))

(defun pi/live-snapshot ()
  "Snapshot of the live values most likely to matter to a config question."
  (let ((vars '(tab-width indent-tabs-mode c-basic-offset standard-indent
                indent-line-function require-final-newline completion-styles)))
    (mapcar (lambda (v) (format "%s = %S" v (symbol-value v))) vars)))

;; ---------------------------------------------------------------------------
;;; Running Pi
;; ---------------------------------------------------------------------------

(defvar pi/last-question nil
  "Last question sent to Pi, for `pi-ask-last'.")

(defvar pi/last-mode 'query
  "Mode of the last Pi run.")

(defun pi/build-prompt (question mode)
  "Build the question payload for QUESTION in MODE (query or modify)."
  (concat
   (when (and pi/include-region (use-region-p))
     (format "Context - selected text in `%s' (%s):\n%s\n\n"
             (buffer-name)
             (or (buffer-file-name) "no file")
             (buffer-substring-no-properties (region-beginning) (region-end))))
   (pcase mode
     ('modify
      (concat "This is a MODIFY request. Make the persistent change in the right "
              "config file and report file:line. "
              (if (eq pi/allow-live-eval 'never)
                  "Do not evaluate anything in the live Emacs: put the forms in an elisp "
                  "code block so the user can run them with M-x pi-apply-code-blocks.\n\n"
                "Then hot-apply them to the live Emacs with emacsclient --eval so the change "
                "takes effect now, and report the exact form you evaluated.\n\n")))
     ('query
      "This is a QUESTION. Answer from the live Emacs and the config files. Do not "
      "edit anything.\n\n"))
   question))

(defun pi/build-command (mode question)
  "Build the pi argv list for MODE and QUESTION."
  (append (list (or (pi/resolve-executable) pi/executable) "--print")
          (when pi/model (list "--model" pi/model))
          (when pi/thinking (list "--thinking" pi/thinking))
          (when pi/session-id (list "--session-id" pi/session-id))
          (when-let* ((prompt (pi/prompt-file-path)))
            (list "--append-system-prompt" prompt))
          (list "--no-skills" "--no-prompt-templates" "--no-themes")
          (list "--tools" (if (eq mode 'modify) pi/tools-modify pi/tools-query))
          (list "--" (pi/build-prompt question mode))))

(defun pi/check-permission (mode)
  "Return t when a MODE run is allowed, asking the user when required."
  (cond
    ((eq mode 'query) t)
    ((memq pi/allow-live-eval '(always never)) t)
    (t (y-or-n-p "Let Pi edit config files and evaluate code in the live Emacs? "))))

;;;###autoload
(defun pi-ask (question &optional mode)
  "Ask Pi QUESTION about the Emacs setup.
With a prefix arg Pi is allowed to make changes."
  (interactive
   (list (read-string "Pi question: ")
         (if current-prefix-arg 'modify 'query)))
  (unless (pi/resolve-executable)
    (user-error "Pi executable %S not found (set pi/executable)" pi/executable))
  (unless (pi/check-permission mode)
    (user-error "Run cancelled"))
  (pi/run question mode))

;;;###autoload
(defun pi-ask-modify (question)
  "Ask Pi to change the Emacs config, then hot-apply the change."
  (interactive (list (read-string "Pi, change the config to: ")))
  (pi-ask question 'modify))

;;;###autoload
(defun pi-ask-region (question)
  "Ask Pi about the active region."
  (interactive (list (read-string "Pi question about the region: ")))
  (unless (use-region-p)
    (user-error "No region selected"))
  (pi-ask question (if current-prefix-arg 'modify 'query)))

;;;###autoload
(defun pi-ask-last ()
  "Repeat the last question to Pi."
  (interactive)
  (unless pi/last-question
    (user-error "No previous Pi question"))
  (pi-ask pi/last-question pi/last-mode))

(defun pi/run (question mode)
  "Run Pi asynchronously for QUESTION in MODE, writing the answer to the buffer."
  (let* ((buf (get-buffer-create pi/response-buffer))
         (cmd (pi/build-command mode question))
         (timeout (pi/timeout-for mode))
         (proc nil))
    (setq pi/last-question question
          pi/last-mode mode)
    (with-current-buffer buf
      (pi-response-mode)
      (setq default-directory pi/config-dir)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize "Pi\n" 'face 'font-lock-keyword-face))
        (insert (propertize
                 (format "cwd: %s\nmodel: %s\nsession: %s\ntools: %s\nlive eval: %s\ntimeout: %ds\n\nQ: %s\n\n"
                         pi/config-dir
                         (or pi/model "(pi default)")
                         (or pi/session-id "(most recent)")
                         (if (eq mode 'modify) pi/tools-modify pi/tools-query)
                         (if (eq mode 'modify) (symbol-name pi/allow-live-eval) "n/a")
                         timeout
                         question)
                 'face 'font-lock-comment-face)))
      (setq proc (make-process
                  :name "pi"
                  :buffer buf
                  :command cmd
                  :sentinel (lambda (proc event) (pi/handle-exit proc event))))
      (when (> timeout 0)
        (run-at-time timeout nil
                     (lambda ()
                       (when (process-live-p proc)
                         (process-put proc 'timed-out t)
                         (kill-process proc)
                         (message "Pi timed out after %ds" timeout)))))
      (unless noninteractive
        (display-buffer buf '(display-buffer-in-side-window
                              . ((side . bottom) (slot . 0) (window-height . 0.45)))))
      (message "Pi thinking..."))
    proc))

(defun pi/handle-exit (proc event)
  "Process sentinel: tidy up the Pi answer. EVENT is the event string."
  (unless (process-get proc 'handled)
    (process-put proc 'handled t)
    (let ((buf (process-buffer proc))
          (code (and (fboundp 'process-exit-status) (process-exit-status proc))))
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (let ((inhibit-read-only t))
            (save-excursion
              (goto-char (point-max))
              (insert (propertize
                       (format "\n\n[exit %s, %s]" (or code "?") (string-trim event))
                       'face (if (or (null code) (zerop code))
                                 'font-lock-comment-face
                               'font-lock-warning-face)))
              (when (process-get proc 'timed-out)
                (insert (propertize
                         (format "\n\nTimed out after %ds, so this run was cut off before it finished. Check whether it actually wrote anything to the config before the kill." (pi/timeout-for pi/last-mode))
                         'face 'font-lock-warning-face))))))
        (when (and code (not (zerop code))) (beep))
        (message "Pi: %s" (if (and code (not (zerop code)))
                              (format "failed (exit %s)" code)
                            "done"))))))

;; ---------------------------------------------------------------------------
;;; Applying elisp Pi wrote
;; ---------------------------------------------------------------------------

(defun pi-read-forms (code)
  "Read every top-level form in CODE (a string) as a list of forms."
  (with-temp-buffer
    (insert code)
    (goto-char (point-min))
    (let ((forms nil))
      (while (< (point) (point-max))
        (push (read (current-buffer)) forms))
      (nreverse forms))))

(defun pi-code-blocks (buf)
  "Return the elisp code blocks in buffer BUF as strings."
  (with-current-buffer buf
    (save-excursion
      (let (blocks)
        (goto-char (point-min))
        (while (re-search-forward "^```\\(?:elisp\\|emacs-lisp\\|lisp\\)$" nil t)
          (let ((start (point)))
            (if (re-search-forward "^```\\(?:elisp\\|emacs-lisp\\|lisp\\|text\\)?$" nil t)
                (let ((code (string-trim (buffer-substring-no-properties
                                          start (match-beginning 0)))))
                  (unless (string-empty-p code) (push code blocks)))
              (error "Unterminated code block"))))
        (nreverse blocks)))))

;;;###autoload
(defun pi-apply-code-blocks (&optional no-confirm)
  "Evaluate every elisp code block in the Pi answer buffer.
This is how a change takes effect in the running Emacs without a restart."
  (interactive)
  (let ((buf (get-buffer pi/response-buffer)))
    (unless buf (user-error "No Pi answer to apply"))
    (let ((blocks (pi-code-blocks buf)))
      (unless blocks (user-error "No elisp code blocks in the Pi answer"))
      (unless (or no-confirm (eq pi/allow-live-eval 'always))
        (unless (y-or-n-p (format "Evaluate %d elisp block(s) in the live Emacs? "
                                  (length blocks)))
          (user-error "Cancelled")))
      (let ((count 0))
        (dolist (block blocks)
          (dolist (form (pi-read-forms block))
            (eval form)
            (cl-incf count)))
        (message "Evaluated %d form(s)" count)))))

;; ---------------------------------------------------------------------------
;;; Local fast paths
;; ---------------------------------------------------------------------------

;;;###autoload
(defun pi-what-does-key-do (key)
  "Answer what KEY does from the live Emacs, without spending tokens."
  (interactive (list (read-string "Which key? (e.g. C-x C-k): ")))
  (let ((answer (pi/describe-key key)))
    (with-current-buffer (get-buffer-create pi/response-buffer)
      (pi-response-mode)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize "Pi (local lookup, no tokens)\n" 'face 'font-lock-keyword-face))
        (insert answer "\n\n")
        (insert (propertize
                 (concat "This is the LIVE lookup. The file text only shows what your "
                         "own config binds, so a package binding may not appear in "
                         "init.el. Ask Pi for the history, or use which-key for the "
                         "full prefix map.\n\nLive values:\n"
                         (mapconcat #'identity (pi/live-snapshot) "\n"))
                 'face 'font-lock-comment-face))))
    (unless noninteractive
      (display-buffer pi/response-buffer
                      '(display-buffer-in-side-window
                        . ((side . bottom) (slot . 0) (window-height . 0.35)))))
    (message "%s" answer)))

;;;###autoload
(defun pi-config ()
  "Open init.el."
  (interactive)
  (find-file (expand-file-name "init.el" pi/config-dir)))

;;;###autoload
(defun pi-reload-config ()
  "Re-load init.el into the running Emacs.
Prefer `pi-apply-code-blocks' for a single change."
  (interactive)
  (unless (y-or-n-p "Reload init.el into the running Emacs? ")
    (user-error "Cancelled"))
  (load (expand-file-name "init.el" pi/config-dir) nil 'nomessage)
  (message "Config reloaded"))

;;;###autoload
(defun pi-show-response-buffer ()
  "Show the Pi answer buffer."
  (interactive)
  (display-buffer pi/response-buffer))

;;;###autoload
(defun pi-clear-response ()
  "Clear the Pi answer buffer."
  (interactive)
  (with-current-buffer (get-buffer-create pi/response-buffer)
    (pi-response-mode)
    (let ((inhibit-read-only t)) (erase-buffer))))

;;;###autoload
(defun pi-reset-session ()
  "Start a fresh Pi conversation for this config directory."
  (interactive)
  (let ((id (read-string "New Pi session id: " pi/session-id)))
    (setq pi/session-id id)
    (message "Pi session is now %s (earlier answers are no longer in context)" id)))

;;;###autoload
(defun pi-term ()
  "Run the interactive Pi harness in a terminal buffer, in the config dir.
Prefers vterm when installed (full TTY, so Pi's fullscreen TUI works); falls
back to built-in Term mode, where Pi's regular TUI mode is used. Same session
id as the bridge, so memory is shared."
  (interactive)
  (let ((cmd (or (pi/resolve-executable) pi/executable))
        (default-directory pi/config-dir)
        (switches (append (when pi/session-id
                            (list "--session-id" pi/session-id))
                          (when-let* ((prompt (pi/prompt-file-path)))
                            (list "--append-system-prompt" prompt))
                          (when (and (not (featurep 'vterm)) (not (fboundp 'vterm)))
                            (list "--tui-mode" "regular")))))
    (unless (file-executable-p cmd)
      (user-error "Pi executable %S not found" pi/executable))
    (if (fboundp 'vterm)
        (vterm (mapconcat #'identity (cons cmd switches) " "))
      (require 'term)
      (switch-to-buffer (make-term "pi" cmd nil switches)))))

;; ---------------------------------------------------------------------------
;;; Answer buffer
;; ---------------------------------------------------------------------------

(defvar pi-response-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-e") #'pi-apply-code-blocks)
    (define-key map (kbd "C-c C-q") #'pi-ask)
    (define-key map (kbd "g") #'pi-ask)
    map)
  "Local map for the Pi answer buffer.")

(define-derived-mode pi-response-mode special-mode "Pi"
  "Read-only mode for the Pi answer buffer."
  :keymap pi-response-mode-map
  (visual-line-mode 1))

(provide 'pi)

;;; pi.el ends here
