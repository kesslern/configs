;;; project-sidebar.el --- Project files sidebar -*- lexical-binding: t; -*-

;;; Commentary:
;; Read-only side window listing the files in the current project, marking the
;; ones that have an open buffer.  Bound to C-c p i; RET visits the file on the
;; line at point, `g' re-reads the file list, `q' closes the window.  Hooks and
;; the binding live in init.el.
;;
;; The sidebar window is shown with the `no-delete-other-windows' window
;; parameter (`my-project-sidebar-protect-window'), so C-x 1 in another window
;; leaves it in place.  C-x 1 while the sidebar itself is selected still errors:
;; a side window cannot become the only window.
;;
;; Every entry starts with a four-column gutter so the names stay aligned:
;; `*' for an unsaved buffer (`my-project-sidebar-modified-marker'), a space,
;; `o' for a file with an open buffer (`my-project-sidebar-open-marker'), and a
;; space.  Set either marker to "" to blank that column.

;;; Code:

(require 'project)
(require 'seq)

(defcustom my-project-sidebar-buffer "*project-sidebar*"
  "Buffer name for the read-only project files sidebar."
  :type 'string
  :group 'project)

(defcustom my-project-sidebar-width 34
  "Width in columns of the project files sidebar."
  :type 'integer
  :group 'project)

(defcustom my-project-sidebar-show-all-files t
  "List every file in the project, not only the buffers that are open.
With nil the sidebar lists open buffers visiting project files."
  :type 'boolean
  :group 'project)

(defcustom my-project-sidebar-max-files 1000
  "Maximum number of files to list in the sidebar.  0 means no limit."
  :type 'integer
  :group 'project)

(defcustom my-project-sidebar-protect-window t
  "Keep the sidebar window when another window is made the only window.
Sets the `no-delete-other-windows' window parameter on the sidebar window, which
`delete-other-windows' (C-x 1) honors.  With nil, C-x 1 closes the sidebar."
  :type 'boolean
  :group 'project)

(defcustom my-project-sidebar-modified-marker "*"
  "First gutter column, used for buffers that are modified but not saved.
Set to \"\" to leave that column blank."
  :type 'string
  :group 'project)

(defcustom my-project-sidebar-open-marker "o"
  "Second gutter column, used for files that have an open buffer.
Set to \"\" to leave that column blank."
  :type 'string
  :group 'project)

(defun my-project-sidebar-window-parameters ()
  "Return the display-buffer alist used to show the sidebar.
This function installs `window-side' and `window-slot' itself, so any other
window parameter must be passed through a `window-parameters' entry in the
alist, which is what keeps the window across `delete-other-windows'."
  (let ((params (list (cons 'side 'left)
                      (cons 'slot 0)
                      (cons 'window-width my-project-sidebar-width))))
    (when my-project-sidebar-protect-window
      (push (cons 'window-parameters (list (cons 'no-delete-other-windows t))) params))
    params))

(defvar-local my-project-sidebar-project nil
  "Project object the sidebar is currently showing.")

(defvar-local my-project-sidebar-files nil
  "Cached sorted relative paths shown by the sidebar.")

(defface my-project-sidebar-header
  '((t :inherit (bold font-lock-variable-name-face)))
  "Face for the project root line in the project sidebar."
  :group 'project)

(defface my-project-sidebar-count
  '((t :inherit font-lock-comment-face))
  "Face for the count line in the project sidebar."
  :group 'project)

(defface my-project-sidebar-directory
  '((t :inherit font-lock-comment-face))
  "Face for the directory part of a path in the project sidebar."
  :group 'project)

(defface my-project-sidebar-file
  '((t :inherit font-lock-string-face))
  "Face for the file name part of a path in the project sidebar."
  :group 'project)

(defface my-project-sidebar-open
  '((t :inherit (bold font-lock-string-face)))
  "Face for a file that has an open buffer in the project sidebar."
  :group 'project)

(defface my-project-sidebar-modified
  '((t :inherit font-lock-warning-face))
  "Face for the `*' marker on unsaved buffers in the project sidebar."
  :group 'project)

(defun my/project-open-files (root)
  "Return an alist (BUFFER-NAME . RELATIVE-PATH) of buffers under ROOT."
  (let (items)
    (dolist (b (buffer-list))
      (let ((file (buffer-file-name b)))
        (when (and file (file-in-directory-p file root))
          (push (cons (buffer-name b) (file-relative-name file root)) items))))
    (sort items (lambda (a b) (string< (cdr a) (cdr b))))))

(defun my-project-sidebar-project-files (project)
  "Return sorted paths relative to the project root, or nil if none can be found."
  (let (files)
    (condition-case nil
        (setq files (project-files project))
      (error nil))
    (when files
      (let ((root (project-root project)))
        (sort (mapcar (lambda (f) (file-relative-name f root)) files)
              (lambda (a b) (string< a b)))))))

(defun my-project-sidebar-render (project)
  "Redraw the sidebar buffer for PROJECT."
  (let* ((root (project-root project))
         (open (my/project-open-files root))
         (files (cond ((and my-project-sidebar-show-all-files my-project-sidebar-files)
                       my-project-sidebar-files)
                      (my-project-sidebar-show-all-files
                       (my-project-sidebar-project-files project))
                      (t (mapcar (lambda (item) (cdr item)) open))))
         (limit (and (> my-project-sidebar-max-files 0)
                     (> (length files) my-project-sidebar-max-files)))
         (inhibit-read-only t))
    (setq my-project-sidebar-project project)
    (when my-project-sidebar-show-all-files
      (setq my-project-sidebar-files files))
    (erase-buffer)
    (insert (propertize root 'face 'my-project-sidebar-header) "\n")
    (insert (propertize
             (format "%d file%s, %d open\n\n"
                     (length files) (if (cdr files) "s" "") (length open))
             'face 'my-project-sidebar-count))
    (dolist (path (if limit (seq-take files my-project-sidebar-max-files) files))
      (let* ((dir (file-name-directory path))
             (base (file-name-nondirectory path))
             (abs (expand-file-name path root))
             (buffer (get-file-buffer abs))
             (start (point)))
        (insert (propertize (if (and buffer (buffer-modified-p buffer))
                                my-project-sidebar-modified-marker
                              " ")
                            'face 'my-project-sidebar-modified))
        (insert " ")
        (insert (propertize (if buffer my-project-sidebar-open-marker " ")
                            'face 'my-project-sidebar-open))
        (insert " ")
        (when dir
          (insert (propertize dir 'face 'my-project-sidebar-directory)))
        (insert (propertize base 'face (if buffer
                                           'my-project-sidebar-open
                                         'my-project-sidebar-file)))
        (insert "\n")
        (put-text-property start (point) 'my-project-sidebar-file abs)))
    (when limit
      (insert (propertize
               (format "... %d more not listed (raise my-project-sidebar-max-files)\n"
                       (- (length files) my-project-sidebar-max-files))
               'face 'my-project-sidebar-count)))))

(defun my-project-sidebar-refresh (&optional re-read)
  "Redraw the sidebar for its recorded project.  RE-READ re-reads the file list."
  (interactive)
  (when my-project-sidebar-project
    (when re-read
      (setq my-project-sidebar-files nil))
    (my-project-sidebar-render my-project-sidebar-project)))

(defun my-project-sidebar-reread ()
  "Re-read the file list and redraw the sidebar."
  (interactive)
  (my-project-sidebar-refresh t))

(defun my-project-sidebar-target-window ()
  "Return the first non-side window, or nil if there is none."
  (let ((target nil))
    (dolist (w (window-list))
      (when (and (not target) (not (window-parameter w 'window-side)) (not (eq w (selected-window))))
        (setq target w)))
    target))

(defun my-project-sidebar-select ()
  "Show the file on the line at point in the window beside the sidebar."
  (interactive)
  (let ((file (get-text-property (line-beginning-position) 'my-project-sidebar-file)))
    (unless file
      (user-error "No file on this line"))
    (let ((target (my-project-sidebar-target-window)))
      (if target
          (with-selected-window target (find-file file))
        (find-file file)))))

(define-derived-mode my-project-sidebar-mode special-mode "project"
  "Read-only major mode for the project files sidebar."
  (setq truncate-lines t)
  (keymap-set my-project-sidebar-mode-map "RET" #'my-project-sidebar-select)
  (keymap-set my-project-sidebar-mode-map "g" #'my-project-sidebar-reread))

(defvar my-project-sidebar--refreshing nil
  "Guard against re-entrant refresh while the sidebar is being redrawn.")

(defun my-project-sidebar-maybe-refresh (&rest _)
  "Redraw the sidebar if it exists.  Hooked, so extra args are ignored."
  (unless my-project-sidebar--refreshing
    (let ((buf (get-buffer my-project-sidebar-buffer)))
      (when buf
        (setq my-project-sidebar--refreshing t)
        (unwind-protect
            (with-current-buffer buf
              (my-project-sidebar-refresh))
          (setq my-project-sidebar--refreshing nil))))))

(defun my/project-sidebar (project)
  "Open or refresh the project files sidebar on the left edge.
RET visits the file on the line at point, `g' re-reads the list, `q' closes."
  (interactive (list (project-current t)))
  (let ((buf (get-buffer-create my-project-sidebar-buffer)))
    (unless project
      (user-error "No project for the current buffer"))
    (with-current-buffer buf
      (my-project-sidebar-mode)
      (setq default-directory (project-root project))
      (my-project-sidebar-render project))
    (display-buffer-in-side-window buf (my-project-sidebar-window-parameters))))

(defun my-project-sidebar-install-hooks ()
  "Register the sidebar hooks, guarded so a repeated load does not duplicate them.
Hooks are added here rather than in an init.el `:hook' block because use-package
autoloads the hooked symbol, and `require' creates a buffer, which fires
`buffer-list-update-hook' during the load and re-enters the autoload
(`Recursive load').  Defining them in this file means the hooks only run after
the file is loaded."
  (unless (member 'my-project-sidebar-maybe-refresh buffer-list-update-hook)
    (add-hook 'buffer-list-update-hook 'my-project-sidebar-maybe-refresh))
  (unless (member 'my-project-sidebar-maybe-refresh find-file-hook)
    (add-hook 'find-file-hook 'my-project-sidebar-maybe-refresh))
  (unless (member 'my-project-sidebar-maybe-refresh kill-buffer-hook)
    (add-hook 'kill-buffer-hook 'my-project-sidebar-maybe-refresh)))

(my-project-sidebar-install-hooks)

(provide 'project-sidebar)

;;; project-sidebar.el ends here
