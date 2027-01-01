# Disciplina for macOS

A native, offline task manager with a main window, menu bar popover, and configurable global quick capture. macOS 14 or later. No accounts, backend, or telemetry.

## Use a development build without Xcode

Open this repository's **Actions → macOS validation**, select a successful run, and download **Disciplina-arm64-development**. Unzip the artifact and the enclosed app archive, then copy Disciplina.app to `/Applications`. This build is for Apple Silicon Macs and is ad-hoc signed, not notarized. macOS may require a deliberate approval in Privacy & Security before opening it. Do not disable Gatekeeper globally.

Launch Disciplina to open the task list with Today at the top. Closing the window leaves the app in the menu bar. Press Control–Option–Space to capture a task. You can configure another shortcut in Settings. Launch at login is off by default and should be enabled only after placing the app in its permanent location. Quit explicitly from the app menu or popover. After you quit, a small embedded helper (`DisciplinaHelper`, a login item) keeps the checkmark icon in the menu bar; click it to open Disciplina again or to hide the icon until the next launch. It also brings the icon back after you log in. Turn this off in Settings → Startup → Keep icon in menu bar after quitting.

Start a task to track time, pause when you stop working, and resume to create another work session. Only one timer runs at a time. While timing, the menu bar shows a burgundy dot and session time beside the checkmark. Otherwise it shows “3 left,” “All clear,” or “—” when state is unavailable. The popover shows the task total and adds a separate current-session clock when the running task has earlier recorded work. Click the body of a task row to open its details. Use the pencil button to rename it. Save with Return or the Save button. Clicking away discards the draft.

Open task details to add missed work, correct session durations, or delete a session after confirmation. The timer continues while you edit. A duration correction adjusts the work recorded when you opened the editor and keeps time accrued while editing. Drag the divider to resize the task list and details, or close details to expand the list.

In v1.0.3, choose Repeat in an unfinished task’s details: daily, weekdays, or selected weekdays. Completing it schedules one new task for the next eligible day. Unfinished tasks do not multiply, and returning after several days creates only one successor. Manage schedules between occurrences in Settings → Recurring Tasks. Login launch starts the menu bar and shortcut without opening the task window.

Deleted tasks remain in Settings → Data & Recovery until explicitly deleted permanently. That section also provides JSON export and replace-from-backup restore. Upgrades and restores retain local backups. The timer resumes on wake and excludes time spent asleep. After an interrupted app run, the timer stays paused at its last saved checkpoint.

Build artifacts are available only after the build and unit-test job passes. See [validation status](docs/VALIDATION.md) before treating a build as beta-ready.

## Daily review that learns — v1.9.0

With **Settings › Activity › Guess what I’m doing from the screen** on, **Activity** shows a **Daily review**: one line per task with its time and windows. **Confirm** saves that time to the task, marked as detected, and can be undone. **Change…** corrects a whole line or a single window, and a suggested task can be created on the spot. Time that a timer already covers is left out. Overview shows how much is left to review. Nothing is saved without a click.

Your answers are remembered per window: after matching answers on two days, a window counts as **Sure** and its screen is no longer read. While a timer runs, window titles, never the screen, teach which task they belong to; a switch turns that off. **Learned windows** in Settings lists everything and can forget it. All of it stays on this Mac and outside backups. The guesses need macOS 26 and Apple Intelligence.

## Number goals, habits and rest days — v1.8.0

A goal is measured by **milestones**, a **number** (3,600 push-ups) or a **habit** (chosen weekdays). A number counts once, up to an optional target date, or starts again from 0 each calendar week or month and keeps earlier results. Any goal can have rest days, which never count as used or missed, and a weekly time target filled by recorded time.

A task linked to a number goal can add an amount when it is completed; reopening it takes the amount back. A number at the start of the title, as in “120 Push-ups”, is suggested. Use **Add** or **Done today** for everything else, on Overview or the goal’s page, where entries can be changed or deleted. **Measure by Number…** turns counting milestones into a number and keeps their dates; the milestones are hidden, not deleted.

## Overview and recommendations — v1.7.0

The app opens on **Overview**: today’s plan and time, up to three recommendations, each active goal’s pace, and this week next to the same point last week. Pace compares progress with the active days used until the target date and treats milestones as equally large. Recommendations come from fixed rules, each with its reason and a button that acts on it. **Not Now** hides one for 7 days, and a kind you dismiss three times without using it stays away for 30 days.

Once a day, after 10 minutes of use and not before 6:00, one notification carries the top recommendation. Turn it off in **Settings › Activity**. **Activity › Weekly Review** starts with a summary of what moved, what stood still and what to put first next week.

## Goals and progress — v1.1.0

Open **Goals** in the main window to define an outcome, success criterion, optional target date, and milestones. Milestone completion determines progress; marking a goal achieved is a separate action. Archive preserves all history and can be reversed. Achieved and archived goals remain editable.

Create or link tasks inside a goal, or use **Change Goal…** in task details. Changing a running task’s goal immediately starts a session under the new assignment and keeps earlier time under its original assignment. Recurring successors inherit the current occurrence’s goal. Permanent task or session deletion reduces goal effort. Soft deletion preserves it.

Task and milestone deletion share app-level Undo. Text editing retains native Undo. Export format 7 includes task types, goals, milestones, daily activity, and planning. Formats 1–6 can still be restored.

## Activity and polish — v1.1.1

Open **Activity** for a monthly calendar and Weekly Review. New timer sessions preserve daily work in the time zone where it was recorded. Manual time belongs to its chosen date; multi-day corrections edit each day separately. Legacy timer sessions are explicitly shown as start-date attribution, not an invented daily history. Set a task’s Type in its details to classify its recorded time as Work or Leisure. Activity shows the split for the selected day or week and lists unclassified time when present. Weekly completion counts reflect currently completed records and can change after reopening.

Deletion feedback offers Undo in the main window and menu bar popover for eight seconds. Command-Z remains available after the feedback disappears. Optional task appearance lives in details. Current recurring tasks pass their symbol and color to future occurrences.

## Task search — v1.1.2

In **Tasks**, use the search icon or **Command-F** to expand search in the header. Search includes completed tasks and ignores case and accents. The filter menu combines status and goal with title search. **Clear filters** restores the full list and previous day expansion choices.

Filtering keeps the selected task’s details open and explains when its row is hidden. A confirmation appears when a new task is hidden by the current filters. Escape clears search text first. Press it again to close search and return focus to the list. The Add row keeps its draft while search is open.

## Today & Daily Planning

**Today** appears at the top of the task list with a collapsible completed section. Planned tasks appear under their assigned date, and unplanned tasks appear under their creation date. New tasks from the main Add row, Quick Capture, menu bar, and goals join Today. Click the Today header to add an existing task.

Drag any task by its row body to any visible place in the list. The row lifts, a faded copy stays in its original place, and the rows around the pointer move apart to show exactly where it will land. Hold near the top or bottom edge to scroll; the closer to the edge, the faster. Hover over a collapsed date for a moment to expand it. Dropping into a status group sets that status: into Completed completes the task, and a completed task dropped among unfinished work reopens. Dropping into another date's group plans the task for that date. Esc cancels a drag, releasing outside the list does nothing, and Command-Z undoes the last move. Goal milestones, a goal's related tasks and the menu bar list drag the same way. The order you choose is kept everywhere a task appears. **Move Up/Down** and **Move to** in the row menu offer the same moves from the keyboard. Removing a task’s plan returns it to its creation-date group and keeps its recorded work. New recurring occurrences join Today automatically.

Storage uses schema V10 and JSON backup format 10. Versions before 1.8.0 cannot open the new database; going back means restoring a backup made before the upgrade. Backup formats 1–9 restore with every goal measured by milestones. Backup formats 1–5 restore without planning assignments, formats 1–6 restore with tasks unclassified, and formats 1–7 restore without manual list order. See [daily review notes](docs/V1.9.0-IMPLEMENTATION.md), [goal measure notes](docs/V1.8.0-IMPLEMENTATION.md), [overview and recommendation notes](docs/V1.7.0-IMPLEMENTATION.md), [activity trial notes](docs/V1.6.0-IMPLEMENTATION.md), [untracked time notes](docs/V1.5.0-IMPLEMENTATION.md), [idle pause and reminder notes](docs/V1.4.0-IMPLEMENTATION.md), [drag-and-drop notes](docs/V1.3.0-IMPLEMENTATION.md), [implementation notes](docs/V1.2.0-IMPLEMENTATION.md) and [validation evidence](docs/VALIDATION.md).

## Shortcuts and Siri

Disciplina offers actions in the Shortcuts app: **Create Goal** (with milestones, saved together), **Add Milestones**, **Get Active Goals**, **Add Task**, **Plan Task for Today**, **Get Today's Tasks**, **Complete Task**, **Start Task Timer** and **Pause Timer**. Milestone inputs accept a list or text with one milestone per line, so the output of an AI model can be passed straight in; list markers such as "-" or "1." are removed. Goals and tasks are returned as entities whose title, status, progress, milestones and tracked minutes can be read by later steps. Every action goes through the same validated store as the app's windows, and nothing leaves the Mac unless a shortcut you build sends it somewhere.

The actions run only in a team-signed build; with the default ad-hoc signature Shortcuts lists them but cannot reach the app. To sign local builds, copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` (gitignored), set your team ID (a free Personal Team works), and build with `scripts/build-local-app.sh`. Shortcuts indexes the app once it is in `/Applications` or `~/Applications`.

## AI assistants (MCP)

Disciplina ships a [Model Context Protocol](https://modelcontextprotocol.io) server inside the app, at `Disciplina.app/Contents/MacOS/disciplina-mcp`. Assistants that support MCP, such as Claude Desktop and Claude Code, can then read and plan your work: get an overview of today, list goals and tasks, create a goal with milestones, add milestones, complete milestones and tasks, add progress to number goals and habits, plan a task for today, mark tasks as work or leisure, and start or pause the timer. There are no delete tools.

They can also add a task for a later day, make it repeat on chosen weekdays, and edit tasks and goals:

- `add_task` takes `planned_date` (today or later) and `repeat`, such as `["mon", "thu"]`.
- `update_task` changes a task's title, goal, planned day or repeat. `"repeat": []` stops the repeat and `"goal_id": null` removes the goal. On a completed task only the repeat can change, and the task stays completed.
- `update_goal` changes a goal's title, success criterion, target date or status (`active`, `achieved`, `archived`).
- Every task in a result has `repeat`, `repeat_active` and `next_date`. The next occurrence becomes a task of its own on that day, once the current one is completed.

Each edit is one save: if any part of it is refused, nothing changes.

The server speaks MCP over stdio and relays each call to the running app on a local Mach port; it never opens the database. If Disciplina is not running it starts it in the background, without a window. Nothing leaves the Mac except what you share with the assistant itself. Like Shortcuts, this needs a team-signed build (the port name uses the app group, which carries the team ID).

Claude Code:

```sh
claude mcp add disciplina -- ~/Applications/Disciplina.app/Contents/MacOS/disciplina-mcp
```

Claude Desktop: add this to `~/Library/Application Support/Claude/claude_desktop_config.json`, with the path to your copy of the app, and restart Claude:

```json
{ "mcpServers": { "disciplina": { "command": "/Users/you/Applications/Disciplina.app/Contents/MacOS/disciplina-mcp" } } }
```

For development, `disciplina-mcp --testing` talks to a copy launched with `--ui-testing` (in-memory store) instead of your real data.

## Development

Open `Disciplina.xcodeproj` in Xcode 26 or newer with Swift 6.2 or newer. Select the **Disciplina** scheme and **My Mac**. The project uses ad-hoc signing by default and requires no paid Apple Developer membership for development builds. Signing settings live in `Config/Signing.xcconfig`; an optional, gitignored `Config/Signing.local.xcconfig` switches local builds to your team. KeyboardShortcuts 3.1.0 is the only application dependency; its exact resolution is committed in the Xcode workspace.

```sh
xcodebuild test -project Disciplina.xcodeproj -scheme Disciplina \
  -destination 'platform=macOS,arch=arm64' -only-testing:DisciplinaTests
```

Without Xcode, `bash scripts/test-core.sh` runs the production domain and observable-store tests using Command Line Tools (Swift 6.2+). This harness deliberately excludes SwiftData and UI code, whose compiler plugins require Xcode. It is not a second shipping application or architecture module.

`scripts/run-benchmarks.sh` checks scrolling and search speed with 10,000 tasks. The app drives itself, so unlike UI tests it does not take over the mouse and keyboard.

The checked-in Xcode project is generated by a dependency-free Python script. After adding/removing source files, run `python3 scripts/generate_project.py`. CI checks that regeneration produces no diff.

## Architecture

Views send actions through one shared `TaskStore`. `TaskService` validates task edits; `TimerCoordinator` serializes timing and status transitions. `TaskRepository` commits task/session/series/goal/milestone snapshots atomically through SwiftData. Domain values never expose persistence objects. A committed mutation followed by a failed fetch is reported separately and cannot be resubmitted until refreshing succeeds.

One main-actor model context serves all entry points. The versioned schema freezes the V1–V7 layouts and migrates a separate copy to V8 before publishing its store location. Storage initialization failures are surfaced; the app never falls back to a new empty database. Task data remains in the app's local sandbox; no CloudKit container is configured.

See [v1.1.1 engineering notes](docs/V1.1.1-IMPLEMENTATION.md), [v1.1.0 engineering notes](docs/V1.1.0-IMPLEMENTATION.md), [v1.0.3 engineering notes](docs/V1.0.3-IMPLEMENTATION.md), [v1.0.2 engineering notes](docs/V1.0.2-IMPLEMENTATION.md), [v1.0.1 specification](docs/PRD-V1.0.1.md), [v1.0.1 engineering notes](docs/V1.0.1-IMPLEMENTATION.md), [original PRD](docs/PRD.md), [implementation checklist](docs/IMPLEMENTATION.md), and [manual acceptance](docs/VALIDATION.md).

## Distribution and licensing

Personal development builds only. Public signing, notarization, Intel release builds, and App Store distribution are deferred. No open-source license has been selected; public visibility alone does not grant a reuse license.
