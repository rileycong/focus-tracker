# Focus Tracker

**[Download for Mac](https://github.com/rileycong/focus-tracker/releases/latest/download/FocusTracker.dmg)**

The green Code button and the Source code downloads are for programmers; to use the app, choose Download for Mac above.

A small, native Mac app for keeping a task list and timing your focus
sessions. Your tasks and session history live as plain Markdown files in a
folder you choose — which can be an [Obsidian](https://obsidian.md) vault — so
your data stays yours, readable, and portable.

## Requirements

macOS 14 (Sonoma) or later, on an Apple Silicon or Intel Mac (a universal app).

## Download and first launch

Focus Tracker is free and open source, ad-hoc signed (not a paid Developer ID
certificate), and not notarized. Approval is needed on first launch and may be
needed again after an update.

1. Download via **Download for Mac** above.
2. Double-click `FocusTracker.dmg`.
3. Drag **Focus Tracker** to **Applications** in the image.
4. Eject the image using Finder's sidebar eject button.
5. Open **Focus Tracker** from Applications.

### macOS 14 (Sonoma)

1. If macOS blocks the app, close the warning.
2. Control-click (or right-click) Focus Tracker in Applications.
3. Choose Open.
4. Click Open in the confirmation.
5. If Open is not offered, use the System Settings steps below.

### macOS 15 (Sequoia) or later, including macOS 26

1. Close the warning with Done (or OK, if shown).
2. Open System Settings.
3. Click Privacy & Security.
4. Scroll to Security.
5. Click Open Anyway beside the message about Focus Tracker.
6. Authenticate with your password or Touch ID if asked.
7. Click Open in the confirmation.

Warning text can vary by macOS version and language. Only approve the app if you
trust its source. If Open Anyway is missing, try opening the app once more and
return here; a managed Mac may require your administrator's help.
See [Apple's guidance](https://support.apple.com/en-us/102445).
A damaged-app or malware warning is a reason to stop, not bypass security.
These directions are documentation, not a claim that every OS flow was tested.

## Software updates

If you installed a version older than 2.0.3, use **Download for Mac** above to
upgrade once. Quit Focus Tracker and replace the copy in Applications.

Open **Focus Tracker → Software Updates** in the macOS menu bar.

- **Check for Updates…** checks the public GitHub release immediately, even
  when automatic checks are off.
- **Automatically Check for Updates** is on by default. Turning it off also
  turns off automatic installation for future downloads.
- **Automatically Install Updates** is off by default. If you enable it, a
  prepared update normally installs when you quit. An update already prepared
  may still install after you turn this setting off.

## First run

Choose **Create a new vault** for a fresh folder, or **Choose Existing Vault…**
to use a folder you already have (such as an Obsidian vault).

![The first-run screen with a "Create a new vault" section (Choose location… and Create Vault buttons) and a "Use an existing vault" section (Choose Existing Vault… button)](docs/images/01-onboarding.png)

- **Create a new vault:** **Choose location…**, then **Create Vault** (disabled
  until you choose a location). It creates `Tasks/` and `Logs/`, never overwrites.
- **Choose Existing Vault…:** a folder that has `Tasks/` and `Logs/`; if they
  are missing it asks first: **Scaffold missing folders** or **Cancel**.
- **Later:** **Vault → Change Vault…** (⌘⇧V); not during a session or break.

## Task workspace

**All Tasks** shows your whole vault. Use the sidebar to focus on a Space or
Project. The **Display** menu switches between **List** and **Board**, sets
the default layout, and lets you show completed and dropped items. Use
**Search tasks** and **Filter** to narrow the current view.

### Tasks and subtasks

- Use **New Task** to create a task. Open an existing task and choose **Edit**
  to change its fields or Markdown description. Use **Add Subtask** in the
  detail view or **Add Subtask…** from the context menu.
- Use **Complete Task…** from the context menu to record a completion date.
  For a completed item, use **Edit Completion Date…** to correct it. If a
  completed item predates this feature, its completion time may be blank.
- In **Display → Order siblings**, choose **Manual** to arrange items
  yourself. Use drag and drop where available or **Move Up** and **Move Down**
  from the context menu.
- **Delete Selected Item…** in the **Tasks** menu permanently removes the
  selected task or subtask and its descendants. Recover a deleted item from
  a backup if it was saved there before deletion.
- Open **Focus Tracker → Keyboard Shortcuts…** to see or change shortcuts.

### Spaces and Projects

Use **Manage → New Space** or **New Project** to organize tasks. A Space can
contain projects and tasks. Open a top-level task and choose **Move Task**
to move the whole task tree. Use **Manage → Edit Page** to edit a Space or
Project's Markdown page.

If you want the folder structure in Obsidian to match the workspace, open
**Manage → Preview Vault Folders** and review the proposed paths and links
before applying them.

<details>
<summary>Task workspace in v1</summary>

![The v1 task list grouped by project](docs/images/02-task-list.png)

![The v1 task editor in a separate window](docs/images/04-task-form.png)

</details>

## Focus sessions

Click **Start Session** to pick a task or create an ad-hoc task. For an
eligible task, open its detail view and choose **Start Focus**. Set a duration
and click **Start**.

In the task picker, use the arrow keys to choose a task and Tab or Shift-Tab
to move between controls. Press Return or keypad Enter to switch to the focused
start mode or activate a focused choice when finishing a session.

To record work that already happened, select a task or subtask and choose
**Session → Log Past Session…**. Enter the start and finish times, choose
whether you completed the task, add focus and energy ratings, and click
**Save Session**. Notes are optional.

### The timer

A red ring shows the time left, with "Session N today" and "Ends at" the
finishing time. Buttons: **Mini**, **Pause** (then **Resume**), **End Session**.

![The focus timer: the task title, its project and category chips, "Session 1 today", a red countdown ring and the Mini, Pause and End Session buttons](docs/images/07-focus-timer.png)

### The mini timer

**Mini** shrinks it to a small always-on-top card with **Pause** / **Resume** and
**End**. Click the arrow or the time to restore the full window.

![The mini timer: a small window with the task title, the time left, "Session 1 today", and Pause, End and restore buttons](docs/images/08-mini-timer.png)

### Ending a session

**End Session** asks "End this session?" (**End Session** or **Cancel**); the
session is paused meanwhile. If the timer reaches zero while Focus Tracker is in
front, you go straight to the wrap-up form; otherwise it beeps and shakes until
you come back. The time logged stops when the timer ended. The "Session
complete" form asks **Completed task?** (Yes/No), **Focus level** and **Energy
level** (1–5), and **Notes**. **Save session** turns on once Yes/No and both
ratings are set; **Cancel** resumes the session and logs nothing. Saved sessions
go into that day's file in `Logs/`.

![The end-of-session form: "Session complete", minutes focused, Completed task Yes/No, Focus level and Energy level from 1 to 5, a Notes box, and Cancel and Save session buttons](docs/images/09-end-of-session.png)

## Breaks

After saving, "Session logged" / "What's next?": **Start Next Session**,
**Take Break** (the "Break: 5 min" stepper sets 1–60 minutes) or **Back to
Tasks**. The break screen has **Mini** and **End break early**; a finished break
repeats an alarm until you choose **Stop alarm**. The break is logged when
you end it or acknowledge the alarm.

## If the app closes during a session

The session is saved about once a second and on quit. After a quit or crash the
next launch shows "Unfinished session" with **Resume session** and **Discard
session…**. Time while the app was closed is not counted; discarding is
permanent. **Breaks are not recovered:** quitting during a break loses it.

## Where your data lives

Task files live under `Tasks/`, with subtasks inside their parent's Markdown
file. Space and Project settings and pages also live under `Tasks/`. Sessions
and breaks live in `Logs/YYYY-MM-DD.md`, one file per day. Your other notes are
left alone. Markdown drafts in `Inbox/` become tasks when the app opens, and
each draft is removed after import. Reopen the app to see edits made elsewhere.
If a task changed on disk after it was loaded, Focus Tracker asks you to reload
before saving over it.

Focus Tracker collects no telemetry or analytics. Software Updates contacts
the public GitHub release to check for and download new versions. Your vault
is sent to GitHub only if you configure the optional backup below.

## Optional: back up your vault to GitHub

Optional GitHub backup needs Apple's free Command Line Tools (or Xcode); tasks and timers work without them.

Sync is **off by default**; with it off Focus Tracker never runs `git`. Turn it
on in **Vault → Sync Vault…**. You need a vault that is **already a git
repository** (the app never runs `git init`), a GitHub repository of your own
(there is **no default repository**; the link field starts empty), git tools
with `user.name` and `user.email` set, and
**working SSH access to GitHub**. Paste an `https://github.com/<owner>/<repo>`
or `git@github.com:<owner>/<repo>.git` link; the SSH form is always used (HTTPS
tokens and credential helpers do not apply; GitHub only).

When the other backup requirements are met, until a link is entered, switching
sync on only shows "Sync unavailable — no
sync remote is configured." and runs no `git` command. With a link, it sets or
replaces your vault's `origin`; no token, no `gh`, no stored credentials. It
stages only `Tasks/` and `Logs/`, commits "FocusTracker vault sync", pushes about
a minute after a change and on quit, and pulls (fast-forward only) at launch and
before an Inbox import and every 15 minutes. Problems never interrupt you; the sheet shows a status line.

## Questions and troubleshooting

- **The window did not appear.** Quit from the Dock (right-click → Quit), reopen.
- **macOS says the app cannot be verified.** See "Download and first launch".
- **My tasks are not where I expected.** The **Vault** menu shows "Current: …";
  **Change Vault…** picks another.
- **A file I edited elsewhere did not change.** Quit and reopen the app.

## Uninstall

Quit Focus Tracker and delete `/Applications/Focus Tracker.app`. Optionally run
`defaults delete com.chauanhcong.FocusTracker` and delete
`~/Library/Application Support/FocusTracker`. Your vault is never removed.

## License

[MIT](LICENSE). Contributions are welcome via issues and pull requests.

Building it yourself or contributing? See [DEVELOPMENT.md](DEVELOPMENT.md).
