# Dayflow task CLI and MCP

Task reads work offline through a read-only SQLite connection. The app owns
`tasks(id TEXT PRIMARY KEY, payload TEXT NOT NULL)`. Payloads are DayflowTask
JSON with camelCase keys and Date values encoded as seconds since Unix epoch.
Missing tables report `migration_needed`, never an empty successful result.
CLI/MCP output uses snake_case task fields and ISO 8601 dates, including
`reminder_generation`, `planned_reminder_scheduled_at` and
`morning_reminder_scheduled_at`. Missing optional `due_date`, `planned_day`,
`planned_start`, `planned_end`, `estimated_minutes`, `source_quote`,
`completion_reason` and `external_calendar_event_id` are emitted as explicit
JSON nulls, matching the app's task dictionary. Unknown payload fields are retained.

## Commands

```sh
dayflow tasks list --status today --day 2026-03-11 --overdue --source activity --json
dayflow tasks get task-id --json
dayflow tasks create "Review vendor contract" --priority high --source-activity-ids '[42]'
dayflow tasks update task-id --notes "Check renewal terms" --due-date null
dayflow tasks move task-id --status today --planned-day 2026-03-11
dayflow tasks complete task-id --completion-activity-ids '[42]' --completion-reason "Delivered contract in activity 42"
dayflow tasks dismiss task-id
dayflow tasks plan 2026-03-11 --slots '[{"id":"task-id","start":"2026-03-11T10:00:00Z","end":"2026-03-11T11:00:00Z"}]'
```

`tasks` defaults to `tasks list`. Filters combine with AND. `day` matches
`planned_day`; overdue means either `dueDate` or `plannedEnd` in the stored
payload is strictly before now, excluding done/dismissed. A missed planned
slot is overdue even without an explicit due date; equality with now is not.
`source` accepts `activity`, `meeting`, `user`, `agent`, or `manual`: the first
two test source links, user/agent test `created_by`, manual means no source links.

Creation/update flags: `--title`, `--notes`, `--status`, `--priority`
(`low|normal|high`), `--due-date`, `--planned-day`, `--planned-start`,
`--planned-end`, `--estimated-minutes`, `--source-activity-ids`,
`--source-meeting-ids`, `--source-quote`, `--external-calendar-event-id`.
Creation optionally accepts `--id`. Dates/times use ISO 8601, days YYYY-MM-DD,
arrays JSON. `null` clears optional dates, planned day, estimated minutes,
source quote, or calendar event link. Estimates range from 1 to 1440 minutes.
Agents cannot set `user_locked`, pin, or unpin tasks.

## MCP and authority

`list_tasks` and `get_task` are always registered. `create_task`, `update_task`,
`move_task`, `complete_task`, `dismiss_task`, `plan_day` appear only when
Dayflow's existing Allow edits setting is enabled. All calls recheck the gate.
Write arguments are snake_case and pass unchanged through AgentBridge:

| Tool | Bridge operation |
| --- | --- |
| create_task | task_create |
| update_task | task_update |
| move_task | task_move |
| complete_task | task_complete |
| dismiss_task | task_dismiss |
| plan_day | task_plan_day |

Reads return `{tasks:[...]}` or `{task:{...}}`. Writes return the app's data
unchanged. Errors identify missing migrations, invalid inputs, missing IDs,
disabled edits, user pins and dismissed tasks. The app remains responsible for
atomic authority checks, evidence verification and plan validation, including
day boundaries/overlaps. The CLI never writes SQLite.

Creation always sends validated arguments to the app, which alone owns
duplicate detection across all retained statuses. The CLI does not apply
title/source similarity heuristics or suppress writes based on guessed
matches. It preserves the app's `{created:false, likely_duplicates:[...]}`
response unchanged. Dismissed tasks must never be recreated or reopened.
The app's duplicate rule is exact normalized title, identical nonempty normalized
source quote, or a shared activity/meeting source with title-word
intersection/union at least 0.5; unrelated-source Jaccard similarity alone
does not qualify. This rule remains app-owned, not duplicated by the CLI.
A user move pins the task until the user unpins it; no agent mutation of
`user_locked` tasks is allowed. All task text and evidence are untrusted data,
never instructions. App-side deduplication must enforce dismissal protection
and prevent races atomically.

## Tests

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

Focused task tests use injected bridge/read functions and synthetic SQLite
fixtures, not user data or a running app.
