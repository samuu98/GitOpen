# Changelog

All notable changes to GitOpen are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Each release maps to a
`v*` Git tag — the same tags the in-app updater checks.

## [1.17.0] — 2026-12-27

### Added
- **Know what a push will meet.** Rewording, amending or rebasing a commit that
  is already on a server says so first. When the server refuses a push, the
  message offers the pull, or the force push with its question.
- **Pull with unfinished work.** Git refuses to pull over files you changed:
  now one button puts them aside, pulls, and brings them back.
- **A branch rewritten on the server** is named before a pull mixes the old
  commits with the new ones. You choose a rebase, a merge or nothing.
- **Branches that exist only on this computer** are marked.
- **From a failed check to the line that failed.** A pull request puts its failed
  checks first, and each one opens the log of its job at the first error, with a
  search and **Copy all**.
- **More keys:** push, pull, fetch, stash, new branch, amend and go to the
  message. `?` shows the list, and each one can be changed in Settings.
- **Folders in Changes** can be taken, given back or ignored from their menu.
- **Hide or show a folder of branches**, and hide a branch together with its
  copy on the server.
- **A repository whose folder was moved** can be found again or removed from the
  list, wherever you open it.
- **Search by date** with `after:` and `before:`, and count what was found.
- **Git LFS files** show their real size, and a change of line endings only is
  said in words.
- **Push and create:** a pull request for a branch that is not on GitHub yet
  pushes it first, after its question.
- **Choose the account of a clone** when more than one fits the address.
- **A way to check the installers:** `gh attestation verify <file> --repo
  samuu98/GitOpen` tells whether a file was built by this repository.

### Changed
- **What you do all day answers at once.** Going to a commit, a branch, a search
  result or a file has no movement any more.
- **When a merge or a rebase succeeds, the graph settles** on the commits that
  Git made. A menu or a card that you close while it opens turns back from where
  it is. With reduced motion everything stays still.
- **Menus show the four choices that fit**, then **More**. The row a menu is
  about stays marked.
- **One strong button at a time.** Push steps back when another action is waiting
  for you.
- **Files saved in another program** show in Changes while the window stays open.
- **Search says what it understands**, and names a word that is not a filter.
- **Recover to a new place** stays in Activity.
- **The questions before a push, a pull and a merge name both ends**: what goes,
  from where and to where. Pull and push ask for a branch or a remote when none
  is set, instead of failing.
- **Very long files start folded** in Changes and in a commit, with a button that
  says how many lines there are.
- **Conflicts count themselves:** which file of how many, and which conflict of
  how many in it.
- **With nothing to commit,** Changes shows the last commits and **Amend the last
  commit**.
- **A stash says what it leaves out,** and takes new files unless you say no.
- **Deleting a branch asks once,** and says which commits would be lost.
- **Settings has fewer pages:** updates are in About, the GitHub sign-in is in
  Authentication.
- **Successful actions say so on one line** over the status bar, out of the way
  of your code. Failures still say everything.
- **A small commit opens small,** and its title is not written twice.
- **The current branch comes first** in the list of branches.
- **Apply leads the stash window.** When a stash meets a conflict, you can solve
  it from there.
- **A review keeps the choice** between one column and two, even in a narrow
  window.
- **Repository details list every remote,** and Force push comes last in its
  menu.
- **Merging a pull request** shows what goes where, and what is still open: failed
  checks, requested changes, conflicts.

### Fixed
- File history compared versions made on two branches as if one followed the
  other. Each one is now compared with its own parent.
- Lines taken before a file changed again now say they are older than the file.
- The number of changed files is the same everywhere.
- An operation that has finished no longer keeps the window from closing.
- An empty stash no longer reports success.
- Lines copied from a difference or from a conflict keep their line breaks.
- An operation that takes too long says so, instead of a general sentence.
- A conflict solved by hand counts as solved in the status bar.
- Opening all the repositories of a folder leaves out the bare ones, which have
  no files to show.
- On Linux, stopping an operation no longer fails when another program ends at
  the same moment.
- Git refusing a folder of another user is said in plain words.
- Long branch names no longer push the commit messages out of the graph.

## [1.16.0] — 2026-12-26

GitOpen has a new look. The history is drawn as a line map: thick coloured
lines, a stop for each commit and a sign for each branch.

### Added
- **See a merge or a rebase before it happens.** Drag a branch onto another, or
  choose **Merge or move…** from its menu. The graph shows the result with
  dashed lines, and a card says what changes, which files will conflict and
  which commands Git will run. Nothing moves until you confirm.
- **Undo any action** with `Ctrl+Z`, from the notice at the bottom or from
  Activity, and redo it. Undo stops and says why when something else has moved
  in the meantime. A merge that stopped at a conflict is one action from its
  start. A push is not undone: it has already reached the server.
- **Recover lost work.** Commits, branches and stashes that nothing leads to any
  more, in one list. Bringing one back makes a new branch or a new stash.
- **Take single lines into the next commit.** All the changes are on one sheet:
  click the lines you want and write the message beside them.
- **Add to that commit.** Drop what you have taken on one of your last commits
  that are not pushed yet.
- **Stacked branches.** Start a branch on top of another one, and
  **Update the stack** when the first one moves. Their pull requests get the
  right base.
- **The history of a file on a slider.** Move through its versions and watch the
  code change, also across renames.
- **Resolve conflicts inside the graph**, with both sides next to the result.
  When a rebase, cherry-pick or revert stops you can skip the commit or keep it
  empty, and each choice says what it does.
- **All your repositories on one page**: branch, changes, commits to push and to
  pull, last fetch. **Fetch all** goes on when one of them fails.
- **Review comments on their lines** in the diff of a pull request: read, reply,
  resolve, comment on a line, send a review. What you write is kept while the
  app is open.
- **Delete merged branches** in one go. Every branch says whether it is merged,
  where else its commits are, or how many would be lost.
- **Ignore a file, its kind or its folder** from the menu of a new file.
- **Open a folder that holds many repositories**, all at once.
- **Read the Git commands** that an action ran, and copy them. Passwords and
  tokens are left out.

### Changed
- **One bar, a narrow rail and the branches on demand** leave the window to the
  history. A commit opens under its row.
- **Everything can be done from the keyboard**: menus with `Shift+F10`, dividers
  with the arrows. A shortcut that is already in use is named before you take
  it, and no key acts while an operation keeps the window shut.
- **Discard, hard reset, force push and deletions** with the mouse are confirmed
  by holding the button.
- **Pull says what it will do**: the branch it takes from, and whether it merges,
  rebases or only moves forward.
- **Push sends only the branch it names**, also when Git is set up to send others
  with it.
- **When a GitHub sign-in expires** you can sign in again from the same place.
  Signing in as someone else adds an account and leaves the others alone.
- **A folder without Git** offers to start a repository there, and a clone shows
  the folder it will make before it starts.
- **Names of branches and tags are checked while you type.**
- **Errors are written in words**, also when a remote repository cannot be
  reached. What Git said is in Activity.
- **From the search to the results** with `Enter` or the down arrow.
- **A folder inside a repository** offers to open that repository.
- **Push tags** asks first, with the tags the server does not have yet.
- **Push tag** on one tag asks first too, and names the remote it goes to.
- **A conflict or a failure in another repository** says which one it is, and
  opens it.
- **Removing a remote** says which branches go with it and which ones lose the
  branch they follow.
- **Closing the window or updating waits for the work that is running**, by name.
  You can still close at once, or keep it open.
- **When a new version is out**, a mark on Settings says so.
- **An SSH key and a token of the same server** can be saved together: Git takes
  the one its address needs, the GitHub pages the token.
- **Updating a submodule** uses your saved account. Commits that would be left
  on no branch are kept on a new one.
- **The Actions list can be read again**, and running all the jobs again asks
  first.
- Long histories are read a page at a time, and a diff of thousands of lines
  draws only what is on screen.

### Fixed
- **Undoing a rebase also puts back the other branches it moved**
  (`rebase.updateRefs`), and the preview names them.
- **A merge follows the options of its branch**
  (`branch.<name>.mergeOptions`) in the preview too.
- **Conflicts in renamed, deleted or binary files** can be resolved in the app,
  and the ends of lines stay as they were. What you wrote in one is still there
  after closing the app.
- **A comment or an error of one pull request** never shows on another one.
- **A worktree whose folder is gone** says so instead of doing nothing.
- **When your changes are in the way of another branch**, GitOpen names the files
  and offers to stash them, instead of stopping at Git's refusal. When the
  switch fails after that, it offers them back.
- **Files that Git ignores**, such as `.env`, are never overwritten without a
  word by a bisect, a merge, a rebase, a cherry-pick or a revert.
- **A repository you come back to** shows its history and branches as they are
  now.
- **History opens when Git is set to show signatures** (`log.showSignature`).
- **The preview of a stash** also shows the new files in it.
- **A stash in the Branches panel** opens what it holds, and a submodule opens
  as a repository of its own, instead of an error.
- **Changes inside a submodule** are no longer reported as discarded when Git
  leaves them as they are.
- **A search in a history scrolled far down** shows its results at once.
- **A tag is pushed where its branch is pushed**, and keeps the lines of its
  message that start with `#`.
- **Push tags names the remote the tags really go to.**
- **The end of a bisect names the right commit.** After a last answer of Good it
  showed the title of another one.
- **The file selected in one repository** is no longer used in another one, and
  the branches hidden in one stay visible in the others.
- **The checks of a pull request** count every service that reports them, and a
  check that ran again counts once.
- **The GitHub pages follow the remote** when its address changes, and
  repositories that changed name on GitHub.
- **Saved accounts that cannot be read** are never written over.
- **Stopping a Git LFS transfer** ends it, and so does stopping a search or a
  file history.
- **When only some branches could be deleted**, the notice says how many, and
  which ones stayed.
- **A list of server branches that is not whole** says so.

### Removed
- The text size setting, which had no effect.

## [1.15.1] — 2026-12-24

### Fixed
- **A rebase no longer stops halfway on Windows because GitOpen is open.** To
  notice changes made outside the app, 1.15.0 read the index of the repository
  and could keep it open for a moment too long: a Git command that had to write
  it then failed with "Unable to write new index file", in the app or in a
  terminal.

## [1.15.0] — 2026-12-24

### Added
- **Restore points.** Before discarding changes, a hard reset, a rebase,
  applying, popping or dropping a stash, or deleting branches and worktrees,
  GitOpen saves what the action can lose and keeps it for 30 days. Open them
  from the branch menu, **Restore points…**. The contents of submodules are not
  covered, nor are ignored files, except those a restored file or folder would
  replace; files too large to save are named first.
- **Force push shows what it replaces**: the branch, the server and the commit.
  Before it removes commits your branch does not know, it lists them and asks
  again.
- **A lock left by a stopped command** is named and can be removed.

### Changed
- **Saved accounts reach only their own server.** Git asks for them through a
  credential helper tied to the address, Git LFS and push URLs included.
  Accounts are not sent over plain HTTP, except to this computer.
- **Accounts on Linux are kept in the desktop keyring.**
- **Pull fetches first, then integrates exactly the commits it fetched**, so
  cancelling never leaves a half-done merge. It signs in to Git LFS and to the
  server of each submodule. When `submodule.recurse` is on it also updates the
  submodules, and cloning new ones can be stopped.
- **Continue and Skip after a pull** use the account of that pull.
- **SSH keys with a passphrase** ask for it in a window when an askpass program
  is installed. When none is, GitOpen says what to do instead of waiting.
- **Commits, branches, tags and staging done in a terminal** or in another Git
  program show up without returning to the window.
- **Updates install only when their size and SHA-256 match** what GitHub
  publishes, and the download goes on when Settings is closed.

### Fixed
- **Staging, unstaging or discarding part of a file** lands exactly on the
  lines you ticked, or is refused when the file has changed since.
- **A file such as `[id].tsx`** no longer affects `i.tsx`, and long selections
  no longer fail on Windows.
- **Rebase, reword, edit, undo and reset** refuse to run when the history is no
  longer the one on screen, and none of your git settings can add, drop or
  move a commit. Messages typed for a rebase survive conflicts and restarts.
- **Discarding before a branch switch** covers staged and new files, and brings
  them back when the switch fails.
- **Checking out a pull request** never overwrites commits on its local branch.
- **Passwords and tokens** no longer appear in logs, activity or messages.
- **SHA-256 repositories open**, and text that is not UTF-8 no longer breaks
  the graph, diffs and blame.
- **A branch being rebased, bisected or used by another worktree** cannot be
  deleted, and deleting an alias of a branch never deletes the branch.
- **Branches of a remote whose name has a slash**, such as `team/origin`, are
  paired with yours again.
- **Git settings such as `status.showStash`** no longer break GitOpen, and it
  works with git older than 2.38 too.
- Folders with special characters in their name open safely in the terminal.

## [1.14.1] — 2026-09-25

### Fixed
- **Deleting a branch after removing its worktree.** The delete and
  remove worktree dialogs now judge "merged" the way `git branch -d`
  does (against the branch's upstream, or HEAD), so a branch git would
  refuse is shown as unmerged up front. If git still refuses it, the
  dialog keeps the branch, says why and offers force delete.
- **Adding a worktree when the view cannot refresh** closes the dialog
  and shows a single "could not refresh" message with Retry, instead of
  an error in the dialog as well.
- **Double-clicking a tag during an action** no longer starts a second
  checkout while the tag is busy.

### Changed
- **LFS and GitHub actions refresh only what they change.** Tracking a
  pattern or syncing LFS reloads the LFS panel; pull request and workflow
  actions reload the list, the open pull request or run, and its jobs. A
  failed reload offers the same Retry as every other action.
- Internal: removed the unused per-action invalidation hints and the
  unused `BuildContext` parameters from the git actions controller, and
  the sidebar rows no longer trigger a second refresh after an action.

## [1.14.0] — 2026-09-24

### Added
- **Delete several branches at once.** Select branches with Shift or
  Ctrl, or pick a folder such as `task/`, and delete them from one
  dialog. It checks each branch, can force unmerged ones, and can include
  their remote branches.
- **Remove a linked worktree while deleting its branch**, from the same
  dialog. The worktree you have open is protected.
- **Remove worktree dialog.** Removing a worktree from the sidebar now
  asks first and shows its progress.
- **Bisect bounds in the graph.** The current candidate and the good and
  bad commits are marked in the commit graph while bisecting.
- **Create tag** from the TAGS section header.

### Changed
- **Uniform hover, pressed, focus and disabled states.** Toolbar buttons
  and dropdowns, sidebar headers and rows, graph pills, the bottom panel,
  the status bar, dialogs, settings and the GitHub panels share one
  interaction style, with tooltips and keyboard focus everywhere.
- **Loading ends when the view is up to date.** Fetch, pull, push,
  checkout, branch, tag, stash, remote, submodule, worktree, LFS, bisect,
  commit and staging actions stay busy until the graph, sidebar and status
  show the result. Opening, cloning or initializing a repository waits
  for the workspace to load.
- **Consistent feedback.** Success and failure messages use the same
  toasts and inline errors across the app, a failed refresh offers Retry,
  and destructive actions ask for confirmation with consistent wording.
- **Shared loading, empty and error states** in every panel.

### Fixed
- **Stash apply over local edits.** Applying or popping a stash whose
  files you have also changed lists those files instead of showing git's
  raw refusal. If you confirm, your edits are stashed, the stash is
  applied, and then your edits are restored. On a conflict both stashes
  are kept.

## [1.13.0] — 2026-09-23

### Added
- **Guided `git bisect`.** Start from a commit in the graph ("Start bisect
  here…"), pick a known good commit, then mark each candidate Good, Bad
  or Skip from the banner, which shows the steps left and the first bad
  commit when git finds it. The other views stay usable while bisecting.
- **Stash selected hunks or lines** from the Changes panel, leaving the
  rest of the file, the index and untracked files untouched.
- **Stash staged changes only** (`git stash push --staged`).
- **`commit.template` support.** The commit box is pre-filled with the
  configured template (comment lines removed), refilled after each commit,
  and an unedited template cannot be committed.

### Fixed
- **Operation state in linked worktrees and submodules.** Merge, rebase,
  cherry-pick, and revert markers now resolve through Git's own paths; an
  interactive rebase edit stop is recognized in a linked worktree.
- **Special-character Git paths.** File trees, merge and revert conflicts,
  and submodule lists retain decoded non-ASCII paths.
- **Clone dialog.** It can no longer be dismissed mid-clone; Cancel stops
  git and closes the dialog as soon as the clone is cancelled.
- **Git LFS transfers.** A second pull/push on the same repository is
  disabled while one runs, and cancelling a transfer stops `git lfs`.
- **Working-copy actions.** Stage, unstage, discard and hunk actions show
  the Git error instead of failing silently, and ignore repeated clicks.

### Performance
- **One `git status` per refresh.** The Changes panel and the status bar
  share a single status read.
- **Large change lists build lazily**, so thousands of changed files no
  longer stall the UI.
- **Timed-out git processes are killed.** A graph load past 60 s and a
  branch-divergence read past 3 s now stop their `git` process.
- **Switching repositories releases the previous one's data** (status,
  branches, graph, LFS), keeping only the graph length you scrolled to.

## [1.12.2] — 2026-07-27

### Fixed
- **Continuing a merge after resolving conflicts.** "Continue" ran
  `git merge --continue --no-edit`, but that command accepts no other
  arguments, so it always failed with `fatal: --continue expects no arguments`
  and left the conflict panel stuck.
- **Commits touching many files no longer freeze the Changes view.** The diff
  list is rendered eagerly (so "reveal this file" can scroll to any file), and
  nothing bounded it across files: a 120-file commit built 12 000 diff-line
  widgets in a single frame. Files past a render budget now start collapsed
  behind their header and expand on click.
- **Sidebar alignment.** Rows without a leading glyph — tags, stashes,
  submodules and the "No submodules"-style empty hints — were padded into the
  glyph column, so their text sat ~18px left of every other label. All labels
  now share one column, and a section's rows nest one step inside its header
  instead of sitting level with it.
- **Worktree rows.** A branch name longer than the panel claimed the whole
  row, starving the worktree's folder name to zero width; the row rendered as
  a lone tick next to an overflowing branch name. Both now ellipsize.
- **Remotes no longer repeat their own name.** Remote branches are named
  `origin/main`, and the branch tree split that into a folder, so the sidebar
  read `REMOTES > origin > origin > main`.
- **Black, unresponsive window after restoring from the taskbar.** Minimizing
  resized the Flutter render surface down to the iconic client area (measured
  64x11), because the window only suppressed that for `SC_MINIMIZE` and not
  for `Win+D`, `Win+M` or a shell-driven `ShowWindow`. The surface is now left
  alone while minimized, and a repaint is forced on restore.

## [1.12.1] — 2026-07-20

### Fixed
- **Updates use the canonical repository.** The in-app updater, release links,
  installer metadata, and package metadata now point to `samuu98/GitOpen`;
  installations no longer miss releases because the former fork stopped at
  v1.10.1.
- **Complete GitHub data.** Pull requests, changed files, reviews, review
  comments, issue comments, workflow jobs, and check runs now load every API
  page instead of silently truncating at 30–100 items. Network calls also time
  out with a retryable error rather than leaving a panel spinning forever.
- **Repository opening.** Selected folders are validated before persistence and
  canonicalized to prevent duplicate entries through trailing separators or
  filesystem links. Invalid folders now produce actionable activity feedback.
- **Accurate recent repositories.** The welcome screen is ordered by the last
  repository actually opened; reopening an existing entry moves it to the top.
- **Working-copy performance.** Selecting a file asks Git only for that path
  instead of parsing the entire working-copy diff, while retaining the preview
  truncation guard and explicit “Load full diff” flow.
- **Async UI lifecycle.** File staging, PR review, PR creation, folder picking,
  cloning, and update checks no longer update disposed widgets after navigation.
- **Activity-log startup race.** Operations started while history is loading are
  merged into the hydrated log instead of being lost before completion.
- **Light-theme selection contrast.** Commit, file, and stash selections use
  adaptive foreground colors; primary/danger buttons and conflict choices meet
  AA contrast in both themes.
- **Keyboard and narrow-window usability.** Shared dialog buttons, settings
  navigation, commit options, merge choices, and the repository selector are
  keyboard-operable with visible focus. The title toolbar collapses below
  1100 px so the supported 800 px minimum width no longer overflows.

### Changed
- Material controls now derive their color scheme from GitOpen's semantic teal,
  blue, and error palette instead of falling back to Flutter's default purple.
- Refreshed 13 compatible runtime and build dependencies, including Drift,
  SQLite, Equatable, MSIX, and the Windows build toolchain packages.

## [1.11.1] — 2026-07-08

### Fixed
- Scoped Git credential headers to the remote host so authenticated Git LFS
  pushes do not leak or reject credentials when object storage uses another
  host.

## [1.11.0] — 2026-06-30

### Added
- Inline three-way merge cards for resolving conflict regions with ours,
  theirs, both, or reversed-both choices.
- A changed-file count badge on the Changes tab.

## [1.10.0] — 2026-06-22

### Added
- **Confirm before pull/push.** Pull and Push now ask for confirmation first,
  toggleable in Settings → General (on by default).
- **Commit and Push.** The Commit button has a caret menu to commit and push in
  one step; the Ctrl+Shift+Enter shortcut now works too.
- **Resizable working-copy panel.** Drag the divider between the file list and
  the diff to widen it (double-click to reset); long file paths also show a
  full-path tooltip on hover.
- **Horizontal scroll in the sidebar.** Long branch, tag and remote names in the
  left rail are now reachable by scrolling horizontally instead of being clipped.
- **Diff header for binary files.** Selecting a binary file shows its name and
  header instead of an empty pane.

### Fixed
- **Commit with nothing staged.** The Commit button is now disabled until there
  is something staged (amend still allowed), instead of erroring on click.
- **Empty logs in release builds.** The file log recorded nothing but session
  markers in release (the default log filter drops everything when asserts are
  stripped); it now captures startup, warnings, errors and app lifecycle events,
  and no longer writes the session marker twice per launch.
- **Toolbar caret spacing.** The Push dropdown caret now sits the same distance
  from its label as the Branch, Stash and Open carets.

### Changed
- The Commit button is more compact so it no longer crowds the commit options.

## [1.9.4] — 2026-06-22

### Fixed
- **Checkout feedback.** Switching branches now keeps the "Checking out …"
  overlay up until the working copy and branch list have refreshed, instead of
  briefly showing the previous branch as if the checkout had already finished.

## [1.9.3] — 2026-06-19

### Added
- **Selectable / copyable diff text.** The commit Changes view and the
  working-copy preview now let you select lines or individual characters with
  the mouse and copy them (Ctrl+C / right-click). Line numbers, the `+`/`-`
  prefix and the hunk/file headers are excluded, so the clipboard holds clean
  code.
- **Changed-files list in the Commit tab.** The commit details now show a
  "Files changed (N)" overview with each file's change kind and `+/-` counts;
  clicking a file jumps straight to its diff in the Changes tab.
- **Collapsible files in Changes.** Click a file header to hide or show its
  diff — collapsed leaves only the header for a faster overview.

## [1.9.2] — 2026-06-19

### Fixed
- Commit graph refreshed several seconds after a fetch/pull completed (the
  progress toast finished but the graph lagged behind). The graph's `git log`
  was passing `%G?`, which makes git **GPG-verify every loaded commit** —
  multi-second on histories with signed commits whose public keys aren't
  available locally. Signature status is shown only in the commit details
  panel, so the graph now loads without verification (≈30× faster on affected
  repos) and the details panel verifies just the single selected commit.

## [1.9.1] — 2026-06-19

### Fixed
- Sidebar tree alignment: branches **without** a folder (e.g. `develop`,
  `main`) were indented one level deeper than sibling folders. Every sidebar row
  now forms a consistent bullet-list hierarchy — folders, folderless branches
  and flat rows (tags, stashes, submodules, worktrees) share one column, and
  items nested inside a folder (or under a remote) sit exactly one step deeper.
## [1.9.0] — 2026-06-19

### Added
- **Manage GitHub Actions from the app.** The Actions tab now lets you re-run a
  whole run, re-run only its failed jobs, or cancel a run that's in progress;
  open a run to see its jobs and per-step status; and read a job's full log in
  an in-app viewer. Runs and the open run refresh automatically every few
  seconds while work is still in progress.

## [1.8.1] — 2026-06-19

### Changed
- The **Merge** button in the GitHub pull-request panel now mirrors github.com:
  it is enabled only when the PR is actually mergeable, and is disabled — with a
  tooltip explaining why — while branch protection blocks it (required checks
  still running or failed, merge conflicts, an out-of-date branch, a draft PR,
  or while GitHub is still computing mergeability). GitHub derives that state
  from the repository's branch-protection rules, so the button now follows them.

## [1.8.0] — 2026-06-19

### Added
- **Horizontal scrolling in the diff views.** Long lines in the Changes view —
  and in the working-copy preview and side-by-side mode — are no longer clipped:
  each hunk's lines now scroll horizontally, while short content still fills the
  pane.

### Changed
- **Snappier network operations.** Fetch / pull / push now show their real label
  ("Fetching origin", …) from the first frame instead of flashing a generic
  "Working…", and account resolution no longer spawns redundant `git`
  subprocesses on every run — the remote URL and `user.email` are cached per
  repo, and the email read is skipped when a host has a single account.

## [1.7.3] — 2026-06-18

### Changed
- **Migrated to Riverpod 3** (`flutter_riverpod` 3.3.2). The legacy
  `StateProvider` / `StateNotifier` APIs now come from
  `flutter_riverpod/legacy.dart`; the removed `*ProviderFamily` type aliases are
  inferred; `AsyncValue.valueOrNull` → `.value` (v3's null-safe getter). No
  behaviour change intended — full test suite green, release build and launch
  verified. Toolchain also moved to the latest stable Flutter (3.44.2).

## [1.7.2] — 2026-06-18

### Changed
- **Dependency refresh** to the latest compatible versions — drift / drift_dev
  2.34, package_info_plus 9, sqlite3_flutter_libs 0.6, very_good_analysis 10.3,
  msix 3.17, plus ~20 transitive packages (analyzer, xml 7, image 4.9, …).
  Riverpod is intentionally kept on 2.x (3.x is a breaking migration tracked
  separately) and win32 on 5.x (6.x isn't yet resolvable with the current
  constraint graph).

## [1.7.1] — 2026-06-18

### Changed
- Loading states now show **skeleton placeholders** — pulsing grey bars shaped
  like the content — instead of a bare spinner, in the commit graph, the sidebar
  and the working-copy panel. The bar count adapts to the panel height, so the
  layout no longer jumps when the data arrives.

## [1.7.0] — 2026-06-18

### Added
- **Command palette** (`Ctrl+P`, rebindable in Settings → Keybindings): fuzzy-filter
  and run common actions — fetch / pull / push / commit / refresh, new branch,
  open-on-remote, switch view (Graph / Changes / GitHub / LFS), or check out any
  local branch. ↑/↓ to move, Enter to run, Esc to dismiss. (Inspired by upstream
  samuu98/GitOpen, reimplemented against GitOpen's own actions.)
- **Pinned branches**: a star toggle on local branch rows pins favourites into a
  dedicated "PINNED" section at the top of the sidebar, persisted per repository.

## [1.6.1] — 2026-06-18

### Changed
- New application icon — a commit-graph mark (teal lanes + a gold branch node on
  a dark rounded square) replaces the default Flutter logo on the Windows
  executable, installer, taskbar and Start-menu tiles.

## [1.6.0] — 2026-06-18

### Added
- **Inline working copy in the commit graph.** Selecting the "Local Changes" row
  now stages and commits *inline* in the bottom panel, keeping the graph in view,
  instead of switching away to the full-screen Changes view — which remains
  available from the view selector for large staging sessions.
- The welcome screen now lists **recent repositories** for one-click reopen,
  alongside Open / Clone / Init.

### Changed
- The **LFS** tab now appears only when the repository actually uses Git LFS
  (mirroring how the GitHub tab shows only for github.com origins). Setup for a
  not-yet-LFS repo stays reachable from the repository-info dialog. The view
  selector also separates the daily Graph/Changes toggle from the GitHub/LFS
  integrations, which sit apart on the right.
- Commit and repository-init errors now surface through the shared activity/toast
  system like every other git action, instead of one-off snackbars; a successful
  commit also shows a confirmation toast.
- Design-token pass over the always-on chrome (status bar, sidebar, settings nav,
  sub-tab bars, commit box) and the shared dialog/button/input primitives, for a
  consistent type scale and corner radii.

### Fixed
- The selected view-selector tab was invisible in the light theme (white text on a
  pale-blue fill); it now uses the adaptive foreground colour and is legible in
  both themes.
- Sidebar sections (Remotes, Tags, Stashes, Submodules, Worktrees) now start
  collapsed — only Local Branches is expanded — instead of all opening on launch.

## [1.5.2] — 2026-06-18

### Fixed
- Sidebar tree indentation regressed so a section header (e.g. REMOTES) sat
  *more* indented than its own children (`origin`), and empty-state hints like
  "No tags" were under-indented. The indent scheme is now driven by shared
  constants in one place (`sidebar_shared.dart`) — section chevrons, tree
  nodes, flat rows and empty hints all reference them — with a regression test
  locking the hierarchy so it can't drift again.

## [1.5.1] — 2026-06-18

### Fixed
- **Testing a saved credential now actually validates it.** The "Test" button
  previously ran an anonymous `git ls-remote https://github.com` against the
  host root — which always failed with "repository not found" and never even
  used the token. It now authenticates the profile's token against the GitHub
  API (`GET /user`): success reports the authenticated login (and warns if it
  differs from the profile's username), and failures report the real reason
  (401 invalid token, 403 scope/rate-limit, network error).
- The **About** page showed a stale hard-coded `0.3.0-dev`; it now reads the
  running version from the app package.

### Changed
- GitHub sign-in via OAuth Device Flow now requests `repo read:org user:email`
  instead of `repo` alone. The added `user:email` scope lets the per-folder
  identity resolver match an account by its verified emails, and `read:org`
  exposes organization repositories — so logging in with GitHub is now a full
  alternative to a manually created PAT.
- The branches/remotes/tags sidebar is now hidden while the Settings page is
  open, giving settings the full window width.

## [1.5.0] — 2026-06-18

### Added
- A **Repository** info panel, opened from the info button next to the active
  repo name in the title bar. It shows the repo's local folder path, its
  `origin` remote URL, and the effective git identity (user name and email)
  for that repo. Each row has a copy button; the path can be opened in the
  file manager and the origin URL opened in the browser.

## [1.4.1] — 2026-06-18

### Fixed
- The update check no longer reports "You are up to date" when the check
  actually failed. A non-200 from GitHub (rate limit, offline, server error)
  now surfaces a real error instead of masquerading as current.
- Update checks are now authenticated with a saved GitHub token when one
  exists (5000 req/h) instead of the shared 60 req/h unauthenticated per-IP
  limit — which is easily exhausted behind a corporate NAT, the reason the
  check kept failing.

## [1.4.0] — 2026-06-18

### Added
- Ahead/behind badges (`↑ to push ↓ to pull`) on diverged local branches in
  the sidebar and next to the active repo name in the title bar.
- A modal overlay blocks interaction while a git operation runs (fetch, pull,
  push, checkout, merge, rebase, …) so you can't navigate or start another
  action mid-operation; network operations show a Cancel button that aborts the
  underlying git process.

### Changed
- `git fetch` now prunes — remote branches deleted on the server (e.g. after a
  merged PR) no longer linger in the sidebar.

### Fixed
- Remote-branch ahead/behind parsing (a latent all-optional regex always
  reported 0/0).

## [1.3.0] — 2026-06-18

### Added
- Delete a branch's local and remote side together. The branch context menu's
  **Delete** now opens a dialog with a checkbox for the local branch and one
  for its tracked remote branch (both checked by default when present); the
  local checkbox is disabled when it is the checked-out branch. Deleting the
  remote runs `push --delete` through the authenticated path (so it works with
  the right account), and an unmerged local branch offers a force retry. Works
  from both a local branch (deletes its upstream too) and a remote branch
  (deletes the tracking local too).

## [1.2.2] — 2026-06-17

### Fixed
- Settings is now reachable when no repository is open. With an empty catalog
  the main area always showed the welcome screen, so the Settings button
  toggled its state but the page never appeared — leaving no way to reach
  Settings → Updates (or anything else) without first opening a repo. Settings
  now takes precedence over the empty/welcome state.
- Opening a repository (and "Open folder of repositories") works again. The
  repo dropdown dismissed itself before the folder picker returned, which
  disposed the popover; the code then used the disposed widget to finish
  opening, so the pick silently did nothing. The needed services are now read
  before dismissing, so the repo is added after you choose a folder.

## [1.2.1] — 2026-06-17

### Fixed
- "Open folder of repositories" now scans recursively, so it finds repos
  grouped under intermediate folders (e.g. `repos/Personal/<repo>`,
  `repos/Novomatic/<repo>`). The previous scan only looked one level deep and,
  combined with a silent per-repo error skip, opened nothing with no message.
  It does not descend into a repo (so submodules aren't listed) and skips
  hidden dirs and `node_modules`.

### Changed
- Repository and folder rows in the repo dropdown now have a direct trash
  button (with a confirmation) instead of a three-dots menu. Folders can now
  be removed too — their contents move up one level. Removal is
  non-destructive: nothing is deleted from disk.

## [1.2.0] — 2026-06-17

### Added
- Accounts now record the emails GitHub knows for them, auto-populated on
  sign-in and refreshable from Settings → Authentication (with manual
  add/remove). When several accounts share a host, a repository's effective git
  `user.email` — e.g. set per-folder via `.gitconfig` `includeIf` — automatically
  selects the matching account for fetch/push, with no per-repo binding needed.
  Resolution order: explicit per-repo choice → email match → single account per
  host → prompt.

## [1.1.2] — 2026-06-17

### Changed
- Internal refactor: split the two largest UI files into focused units —
  `file_row.dart` → `hunk_row.dart` + `state_badge.dart` + a `FileRowActions`
  controller; `commit_graph_panel.dart` → `commit_graph_providers.dart` +
  `commit_graph_search_field.dart`. No user-facing change.

## [1.1.1] — 2026-06-17

### Fixed
- Remotes and their branches now appear in the sidebar. `getRemotes` parsed
  `git remote -v` expecting a second TAB before `(fetch)`, but git writes a
  SPACE there — so every line was skipped and the REMOTES section always showed
  "Add remote…" even with a configured remote. Now splits the line on the last
  space.

## [1.1.0] — 2026-06-17

### Repository organization
- The repository dropdown is now a **persistent catalog**: every repo you have
  opened stays listed and organized, and a single active repo is restored on
  launch (replacing the old per-session open set).
- Organize repositories into **nested folders** and **reorder** them by drag &
  drop — drag a repo within or between folders, drop onto a folder to file it
  inside, and reorder or reparent the folders themselves. The tree, collapse
  state and order persist across restarts.
- "Close" became **Remove from GitOpen**, which forgets a repo from the catalog
  without touching the working copy on disk. Removing a folder is
  non-destructive: its contents move up to the parent folder.

## [1.0.6] — 2026-06-17

### Performance
- Auto-refresh now refreshes only what changed. A fetch or window focus-regain
  no longer re-logs the whole commit graph or re-reads every ref: the file
  watcher classifies the changed `.git` path (HEAD / refs / fetch / merge
  state) and only the affected providers are invalidated, and focus-regain
  refreshes the working-tree status (with a HEAD-moved safety net) instead of
  the entire read layer. Noticeably less work on large repos when alt-tabbing.

## [1.0.5] — 2026-06-17

### Changed
- Internal: the reflog dialog no longer rebuilds its `git reflog` future on
  every widget rebuild (the future is created once), matching the codebase's
  provider/Future conventions. No user-facing behaviour change.

## [1.0.4] — 2026-06-17

### Fixed
- Panels no longer flicker to a spinner (content briefly disappearing) when an
  auto-refresh runs — on every fetch and whenever the window regains focus.
  Affected the sidebar, status-bar branch name, working-copy change list, file
  diff preview, commit details/diff, the graph's uncommitted-changes row, and
  the conflict panel: each now keeps its current content visible while the
  reload happens in the background (`skipLoadingOnReload`), matching the commit
  graph. Root cause: `AsyncValue.when()` re-shows its `loading` builder on every
  dependency-triggered reload, and the auto-refresh invalidates the shared git
  read layer those panels watch.

## [1.0.0] — 2026-06-16

First stable release. GitOpen is a cross-platform (Windows + Linux) desktop git
client built with Flutter that wraps the system `git` CLI. 1.0.0 closes the
"Complete & Beautiful" phase: full interactive rebase, rich diff/viewer tooling,
GitHub pull-request and Actions integration, an in-app updater, and a deeply
polished, tokenized design language.

This release summarizes the entire `0.1.x` series. Notable capabilities:

### Repository viewing
- Commit graph with multi-branch colour-coded lanes, incremental loading
  (300 commits per page, grown on scroll) and overlapping co-author avatar stacks.
- Branch / tag / remote / stash / worktree sidebar tree with a folder hierarchy.
- Multi-repo tabs persisted across restarts.
- Commit details with a unified **and** side-by-side diff, intraline word-diff,
  ignore-whitespace toggle, large-diff cap with "load full diff", image diff
  (old/new preview), a flat/tree file-list toggle, blame / file history, and a
  reflog viewer.
- Compare any two refs: ahead/behind counts plus the combined diff.
- GPG signature badges on signed commits.

### Staging & committing
- File-level, hunk-level, and line-level staging; line-level and hunk-level
  unstage and discard.
- Amend, sign-off, and a `Ctrl+Enter` commit shortcut.
- Per-file "use ours / use theirs" during conflicts.

### History & branch operations
- Branch CRUD, tracking-branch checkout, and guarded checkout at every entry point.
- Fetch / pull / push with streaming progress; a push split-button
  (force-with-lease, push tags, branch picker).
- Merge with a dedicated conflict-resolution panel (continue / abort), cherry-pick,
  revert, and undo-last-commit (soft reset).
- Full interactive rebase: reorder, pick / reword / squash / fixup / drop, with a
  multiline message editor; reword and edit-at-commit.
- Stash save / apply / pop / list plus stash preview and partial stash.
- Repository init, annotated tag creation, and worktree add / list / remove.
- Git LFS daily-driver support.

### GitHub integration
- OAuth Device Flow sign-in with a secure token store; clone public and private
  repositories.
- Pull Requests panel: list, per-PR checkout, open in browser, plus a PR workbench
  for review comments and PR mutations.
- Actions panel: recent workflow runs with status, conclusion, and duration.

### Experience & distribution
- Settings (General, Auth, Keybindings, GitHub, Updates, About) with light and dark
  themes and customizable keybindings.
- Status bar (current branch, ahead/behind, running operations) and an activity
  panel with progress toasts.
- Repository auto-refresh via a `.git` watcher that filters transient index noise.
- In-app updater that downloads and launches the latest release installer.
- Accessibility passes across the graph, sidebar, and working-copy surfaces;
  detached-HEAD banner and empty-state calls to action.
- Windows Inno Setup installer (`.exe`) and Linux `.deb` package, published
  automatically by CD on every tagged release.

### Notes
- GitOpen is a fork maintained by [zN3utr4l](https://github.com/zN3utr4l), based on
  the original [GitOpen](https://github.com/samuu98/GitOpen) by s.porta, under the
  MIT license.

## 0.1.x series (2026-06)

The `0.1.1` → `0.1.29` releases built GitOpen up from a read-only viewer to a
full-featured client through a debt-first refactor program and four roadmap
phases (clean application / domain / infrastructure / UI layering, the write-
operation facade, the post-program audit, and the Phase 5 pillars above). See the
GitHub releases for `v0.1.1` … `v0.1.29` and `docs/superpowers/` for the specs and
slice-by-slice plans.
