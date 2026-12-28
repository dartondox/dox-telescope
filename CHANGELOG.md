## 0.1.0

- Fix: for a job with `ShouldBeEncrypted`, Telescope stores `encrypted` in place of the job data. Before, it stored the constructor values in plain text. It stores the error text of the job as it is, so do not put secret values in it. Entries that are already in the table do not change. To remove them, use `dox telescope:clear`.
- New: `dox telescope:list [type]` and `dox telescope:show <id>` print entries as JSON, for coding agents and scripts. `telescope:show` also prints the trace of the request, job or task: the time in queries, HTTP calls, Redis and the app, the slowest span, the errors and the queries that ran more than one time. The two commands only read. They run only when `APP_ENV` is `development`, `local`, `test` or `testing`.
- New: `dox telescope:show <id> --only=<filter>` shows only some spans of the trace: `queries`, `http`, `redis`, `cache`, `logs`, `errors` or `slow`.
- New: `dox telescope:pause`, `telescope:resume`, `telescope:monitor [tag]` and `telescope:unmonitor <tag>`. They do the same as the pause button and the Monitoring page of the dashboard.
- New: `dox replay <id>` sends a recorded request again to the app on `http://localhost`, and prints the recorded status and the new status as JSON. Use it after you correct a bug. It is a real request: a `POST`, `PUT`, `PATCH` or `DELETE` changes the data again. When the request has hidden values, the command prints their names and stops. Give them with `--header` and `--set`, or use `--without-hidden`. The command refuses a request with files, with a body that is not a JSON object or a form, or with a value that was cut. It runs only when `APP_ENV` is `development`, `local`, `test` or `testing`.
- New: the skill `dox-telescope-debug` shows a coding agent how to debug an app with these commands.
- Fix: `dox telescope:prune` and `dox telescope:clear` do not print their SQL. Their errors go to stderr, and they do not make a SQLite file that is not there.
- Fix: the trace of a request, job or task with more than 1,000 entries also shows the exceptions, the other errors and the slow entries after the first 1,000 (up to 100 of each).
- Fix: an entry that is too large keeps its short fields, also when its texts have many quotes (like JSON in a query value or in the data of a job). A slow query keeps its SQL, its time and its `slow` mark, and a failed job keeps its error.
- Fix: a trace of more than 500 rows shows the errors and the slow spans before the other spans.
- Fix: a dump shows its value in the trace.
- Fix: a request with a URL and an `@` in its query (`?next=https://a.com&email=b@c.com`) keeps its query in the record. Before, Telescope removed a part of it. The user name and the password of a URL in a query show as `********`.
- Fix: with dox_core 3.3, the entry of a request with a body that is not valid keeps its query values. `dox replay` says that the body is not valid JSON.
- Fix: on MariaDB, the dashboard, `dox telescope:list`, `dox telescope:show` and `dox replay` read the content of the entries. Before, the content of each entry was empty.
- Changed: the package accepts `dox_http_client` 0.1.0.
- Faster: the package now uses the JSON code of `dox_convert`, which is faster than `dart:convert`. The results and the errors do not change.
- This package now depends on `dox_convert`.
- To get this version, change the constraint in your `pubspec.yaml` to `dox_telescope: ^0.1.0`. The constraint `^0.0.2` does not accept it.


## 0.0.2

- New: `telescope:install` command. `dox add telescope` runs it. It writes `lib/config/telescope.dart`, `lib/providers/telescope_provider.dart` and the migration of the tables. It adds `dox_core` if the app does not have it, adds `dox_builder` and `build_runner`, and runs `build_runner`. It writes the migration only when the app has `dox_migration`. It does not change a file that is already there, and it does not write a provider when a class in `lib/` already extends `TelescopeProvider`.

## 0.0.1

- First stable version. It has the same code as 0.0.1-beta.1.

## 0.0.1-beta.1

- First version.
- New: `TelescopeProvider` and `TelescopeConfig`. Telescope records only when `enabled` is true. The default is on when `APP_ENV` is `development`, `local`, `test` or `testing`. When it is off, Telescope adds no middleware, no listener and no route.
- New: watchers for requests, queries, exceptions, logs, dumps, jobs, batches, scheduled tasks, cache calls, `Gate` checks, outgoing HTTP requests, emails, notifications, model writes, Redis commands and view renders. `defaultWatchers()` gives all of them.
- New: each entry has a batch id. The entries of a request, a job or a scheduled task have the id of that request, job or task.
- New: the dashboard at `/telescope`: a list page for each type, with paging, a search by tag and a **Go live** button that refreshes the list every 5 seconds, and a page for each entry with the entries of its batch. A menu at the left shows the number of entries of each type. A detail page shows JSON and SQL in colour, and marks the frames of the app in a stack trace. It marks slow and duplicate queries, and counts the same exceptions. Pause, resume and clear buttons. A Monitoring page for monitored tags. Light and dark theme, with a System, Light and Dark switch. A search box for words (values only) and `key:value` terms. A trace of each request, job and scheduled task: a waterfall of its entries with the time in queries, HTTP calls and Redis, the app time, the N+1 queries (as one group) and the slowest entry, filter chips, and a panel next to the trace with the details of a span. Selecting a span adds no step to the history of the browser. A **Back** link on each entry page goes to the list that you came from. When Telescope is on, the web server writes the address of the dashboard in its log when it starts (with `Dox().onServerStarted` of dox_core).
- New: `authorize` and `middleware` for the dashboard. Without `authorize`, the dashboard opens only in the local environments.
- New: `hiddenHeaders` and `hiddenFields` hide secret values before they are stored. `maxContentBytes` cuts long values.
- New: `filter`, `filterBatch` and `tag`. Outside the local environments, the default filter keeps only problems.
- New: `pruneHours` and `maxEntries` remove old entries.
- New: `dox telescope:table`, `dox telescope:prune [--hours=24]` and `dox telescope:clear`. Prune and clear use `--url`, then `TELESCOPE_DATABASE_URL`, then the database of the migrations.
- New: `TelescopeEntry` and `Telescope.record(entry)` for the entries of an app or a package. `EventWatcher` (in `defaultWatchers()`) turns on the Events page for them.
- New: `hiddenKeyPrefixes` hides the session, rate limit and login throttle keys of the cache and Redis entries, and their values. The query strings of URLs are hidden like the input fields.
- New: each entry stores its start and its duration in microseconds, in the columns `start_us` and `duration_us`, for the trace. The column `search_text` keeps the values of the content in lower case, for the word search.
- New: `maxEntryBytes` caps the JSON of one entry, and `maxBufferBytes` caps the memory of each isolate. Both count UTF-8 bytes.
- New: the dashboard routes run the global middleware of the app.
