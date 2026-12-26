# GitOpen "La linea": design and feature spec

Approved by the user on 22 Dec 2026: direction "La linea" plus two additions (lines that fly into the commit, time cursor on a file), redrawn icon, eleven features, English site with a playable first screen. The approved reference is the proposals page (`proposte/index.html`, `mock.css`, `mock.js`): where this text and the mockup differ, the mockup wins. The agreed design is the minimum; richer is welcome when it does not change direction, reduce clarity or slow the app.

**Idea.** The graph is the app. Branches are metro lines, commits are stops, names are road signs. You act on the line: drag a branch onto another and see the result, drawn dashed with the expected conflicts, before anything happens. Details and conflicts open inside the line.

## 1. Tokens

Type: **Overpass** (400, 600, 700, 800) for the interface, **Overpass Mono** (400, 600) for code, shas and commands; both OFL, bundled in `assets/fonts/`, licence shown in the About section. No other family. Ligatures off in code. Overpass sits high in its box: signs, buttons and badges add 1 px top padding so the text is optically centred.

Scale (px): 11.5 badge, 12 foot and meta, 12.5 code and sign, 13 interface, 14 commit message, 16 to 17 panel title, 22 page title. Weights 400 text, 600 emphasis, 700 signs and titles.

| Role | Light | Dark |
|---|---|---|
| surface (graph, content) | #FFFFFF | #1D2223 |
| chrome (bars, rail, open panel) | #EDF1F0 | #262D2E |
| control | #DDE4E2 | #343D3E |
| hairline | #D3DBD9 | #384243 |
| text 1, 2, 3 | #14211F #4C5D5A #74837F | #EAF0EE #A9B6B3 #80908C |
| action | #0A7E68, text #FFFFFF | #55D6BE, text #10201D |
| selection | #D5EFE8 | #25433F |
| added: ground, sign | #DCF3E8 #08694F | #1D3B33 #7FE0B8 |
| removed: ground, sign | #FBE3DF #A8321F | #472A28 #FFA294 |
| warning: ground, text | #FBECC9 #9A5A00 | #443718 #FFD07A |
| line 0 to 4 | #0A7E68 #2C62C9 #C4482B #A3417F #8A6A00 | #55D6BE #7FA9FF #FF8D6E #E58CC4 #E0C46F |

Lines 5 to 7 extend the set in the same key and must stay distinguishable from their neighbours for colour-blind users. Text 3 is for large or non-essential text only; anything a user must read uses text 1 or 2 (AA 4.5:1). Map these onto the existing `AppPalette`, `AppSpacing`, `AppRadii`, `AppTypography`, `AppMotion`; no second token system. No hard-coded colour, size or duration in widgets.

Shape: 3 to 4 px on signs and controls, 5 to 6 on panels and dialogs, circles only for stops, avatars and counters. No pills. One shadow, only on things that float (preview card, menu, toast, dragged sign).

Row height 42, stops radius 6.5 with a 3.5 stroke, HEAD radius 9 with a 5 stroke, lines 4 thick, lanes 42 apart. A "Compact" density in Settings gives 28 px rows, lanes 24, lines 3 (default stays 42).

## 2. Motion

Curve `cubic(.2,.8,.2,1)` everywhere. Feedback 120 ms, panels and cards 200 ms, line rearrangement 460 ms ease-out-quart, line flying into the commit 380 ms `cubic(.3,.7,.2,1)`. Every animation follows a real change of the repository or a gesture, can be interrupted by the next action (it restarts from the current position, never from the start), never delays input, never shifts unrelated layout.

Reduced motion (`MediaQuery.disableAnimations`, also a setting) replaces movement with an immediate state change; nothing becomes unreachable.

The moments, in order of importance:
1. **The branch moves.** Lift a sign, drag, target sign highlights, future drawn dashed, on confirm the stops slide to their new place and dashes become solid.
2. **The commit opens inside the line.** Rows below slide down, lines stretch through the gap.
3. **Lines enter the commit.** A picked line flies from the sheet into the commit box.
4. **The time cursor.** Dragging it transforms the code of a file between versions.
5. **Work in progress on the mark.** The icon's branch draws itself at start-up and while an operation runs; it is the app's only progress spinner in the bar.
6. New commits arriving from a fetch enter from the top of their line; a push fills the hollow server sign.

## 3. Frame

Bar 40 px: mark, repository switcher (name, path in text 3), search field 250 px ("Search 1,284 commits"), spacer, Pull, Push with count as the only filled button, window controls. Current branch actions, stash and the rest live in the branch drawer, context menus and the command palette; every action available today stays reachable, with the same shortcut.

Rail 52 px: History, Changes (count), Pull requests (count, GitHub only), Stashes (count), File history or Activity (undo and command log), LFS when used, Settings at the bottom. Tooltips with the shortcut; keyboard reachable.

Branch drawer: opens over the graph from the rail or `Ctrl+B`, 280 px, contains everything the sidebar has today (branches, remotes, tags, stashes, worktrees, submodules) with its filters and menus; can be pinned, and the pin is remembered.

Foot 26 px: current branch in its line colour, what is pending ("3 commits to push"), on the right the state ("Everything saved, last fetch 2 min ago"). Operation in progress (merge, rebase) shown here in the warning tone with its step count.

Widths: works from 1000 px without a clipped control. Below 1180 the author column shows the avatar only; below 1080 the sha column goes. Signs shrink with an ellipsis before the message does; more than two signs collapse to "+3" with a menu.

## 4. Screens

**History.** Lines drawn by one painter over the visible rows, above the rows, not one painter per row; it accepts interpolated positions so rearrangements can animate. Curves as in the mockup (a branch leaves or joins within one row). Row: signs, message 14 px, avatar and first name, sha, relative time (absolute in the tooltip). Local sign filled, server sign outlined, tags in line 4, HEAD stop larger. Selection fills the row.

**Commit opened in the line.** Click or Enter opens it under its row; Esc or click closes; arrows move to the next commit keeping it open. Files on the left (250 px), diff on the right, message body and metadata above when present. Unified and split modes, word highlights, images, tree and blame stay. The list is built as fixed rows, panel, fixed rows (three slivers), so cost does not depend on the number of commits.

**Changes** (with the first addition). Left: one sheet with all files and their changed lines; a line, block or file is taken with click, `Space`, `Shift+Space`. Right, 392 px: the commit being built: message, then the lines taken grouped by file, count, Commit. A taken line flies there and fades to 28% in the sheet; clicking it again brings it back. Under it the chain of the last commits not yet pushed: dropping lines or a file on one adds them to that commit. What is "taken" is the git index, always; the view never invents a second staging state.

**Conflict.** Opens in the line under the dashed merge stop: file name, "Conflict 1 of 2, one file left after this", the two sides as cards with their sign and author, "Keep this" or "Kept" (both can be kept, in the order chosen), Result editable below, "Skip for now", "Abort merge", "Next conflict". The foot shows progress. Same panel for rebase, cherry-pick, revert and stash apply, with the right words.

**File history** (second addition). Code in the centre, a time ruler below with one track for the file and one clip per version; the cursor drags, arrows step, Space plays. Lines that arrive or leave change height and opacity. "Bring this version back" and "Compare with now".

**Welcome, settings, dialogs, GitHub, toasts, menus** use the same tokens and roles; dialogs stay for input that needs a form and lose any that the preview replaces.

## 5. Features

Every feature works from the keyboard and the command palette, and has empty, loading, error and refused states written in plain words.

**F1 Drawn preview of merge and rebase.** Drag a branch sign onto another, or "Merge or move…" from its menu, or the palette. Card 318 px: title ("Merge into main"), what changes ("Adds 1 commit, keeps the 3 you made"; "Rewrites 3 commits, none pushed yet"), switch Merge/Rebase, conflicts expected with file names or "No conflicts expected", the git commands that will run, confirm, Cancel. The future is computed by git without touching the worktree, index or refs: merge with `merge-tree --write-tree`; rebase by replaying each commit with `merge-tree --write-tree` against a temporary commit made with `commit-tree` (proven on 2.38 syntax in `anteprima.sh`; the first conflicting commit is reported, later ones are "not known until you solve it"). Stale preview (refs moved) recomputes before confirm. Commit onto current branch sign: cherry-pick with the same card.

**F2 Undo anything.** Before every action that moves refs or can lose work the app writes a restore point: refs, HEAD, index tree and, when the worktree is touched, a worktree tree built in a temporary index (proven in `anteprima.sh`), kept alive by one commit under `refs/gitopen/undo/`. `Ctrl+Z` outside text fields, the toast's Undo and the Activity list restore it. It restores only when the current state is still the one the action left; otherwise it says what changed since and offers Recover. An action already sent to a server is not undone silently: the entry says so and offers the explicit next step. Restore points are never pushed, never shown in the graph, never counted as "kept" when judging whether commits would be lost, and are deleted after 30 days. Redo is a restore of the undo.

**F3 Recover lost work.** One list in plain words of branches, stashes and commits no longer reachable (reflogs, restore points, `fsck --unreachable` for dropped stashes), with date, message, files, and "Bring it back here" which creates a branch or a stash, never moves existing ones.

**F4 Skip and empty commit during a rebase**, cherry-pick or revert: Skip, Continue, Commit empty, Abort, each with one line that says what happens to the commit.

**F5 Show the git command.** Every action records the commands it ran: visible from the toast, the preview card and Activity, copyable, quoted for the user's shell, with tokens, passwords and credential helpers removed.

**F6 Add to that commit.** Lines or files dropped on an unpushed commit: fixup plus autosquash limited to that range, with F1's conflict prediction first and F2's restore point. Refused with the reason when the range has a merge or is pushed.

**F7 Time cursor on a file**: section 4; follows renames.

**F8 All repositories at a glance.** Page with one row per repository: current branch, changes, to push, to pull, last fetch, operation in progress, errors in words. "Fetch all" with bounded parallelism, one failure never stops the others. Reads never lock (`--no-optional-locks`).

**F9 Pull request comments inside the diff.** Threads shown on their lines, reply, resolve, outdated comments marked; suggestions readable. Loaded with the pull request, paginated.

**F10 Free signed installer.** Prepare the workflow and the text for SignPath Foundation. The maintainers apply. Without the secret the build stays unsigned exactly as today.

**F11 Stacked branches.** A branch created on another remembers its parent (`branch.<name>.gitopen-parent` in the repository config). The stack is drawn as consecutive segments of the line; "Update the stack" rebases the children onto the new parent with F1 and F2; pull requests get the parent as base and are retargeted when the parent merges.

Not in scope: the app in Italian.

## 6. Icon

The mark in the mockup: green ground #0A7E68, white lines and stops, 22% corner. Regenerate png, ico and msix assets from one SVG source. No mascot.

## 7. Not allowed

Purple or blue-violet gradients, glows, gradient text, glass, blobs; cream backgrounds by inertia; tracked uppercase labels; numbered eyebrows; pills; identical card grids with icon and two lines; coloured left borders on cards; emoji as icons; everything fading up on scroll; pulsing elements; monospace for labels that are not code.

## 8. Acceptance

Light and dark, 1000, 1440 and 2200 px, Windows and Linux font metrics. AA contrast. Everything by keyboard with a visible focus. Before/after measured on the same 50,000-commit repository: first paint of History, scroll frame times, opening a commit, open a 5,000-line diff; never slower than 1.14.1 beyond noise, and scrolling within 16 ms at p95. `FEDELTA.md` has no line marked "manca".

## 9. Interaction touches

Added by the user on 23 December 2026, on top of the approved design. One shared widget per role, transform and opacity only, never a delay before the action, interruptible, still with reduced motion, keyboard and screen reader equal. Shapes follow section 1 (no pills).

1. **Switch**: the thumb stretches along its run with its speed and settles round; the track colour changes with it. Settings.
2. **Magnetic button**: at most 4 px towards the pointer, label 2 px more, short spring back. Only Commit, the confirm button of the merge and rebase preview, Open on the welcome screen.
3. **Hold to confirm**: 0.9 s linear fill, 0.2 s drain. Discard, hard reset, force push, delete an unmerged branch, drop a stash. Enter, Space, screen readers and reduced motion get the normal confirmation. A restore point is taken as well.
4. **Gliding marker**: one marker, leading edge first, tail after. Side rail, segmented choices, repository tabs.
5. **Button to progress**: Fetch, Pull, Push, clone, update download. Real progress from git, same width, then "Done"; on error the button returns with the reason and Retry.
6. **Skeleton handoff**: History, commit details, pull requests, only when loading lasts over 150 ms; same measures as the content.
7. **Expanding search**: the filters of branches and of changed files. History search is a main action: always open.
8. **Origin-aware menus**: every context menu and dropdown grows from the click or its button, also when flipped; closes faster than it opens.
9. **Velocity tilt**: the version label above the time cursor, 12 degrees at most.
10. **Liquid level**: the stop of the next commit fills with the share of changed lines taken, one damped wave, then still.
