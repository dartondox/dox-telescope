# dox_telescope

A debug dashboard for [Dox](https://dartondox.dev) apps. It records what the app does and shows it at `/telescope`:

- requests, queries, exceptions and logs
- jobs and batches of `dox_queue`, and the tasks of `dox_scheduler`
- cache calls, `Gate` checks, outgoing HTTP requests, emails, notifications, model writes, Redis commands, view renders and Inertia pages
- the values that you give to `Telescope.dump()`, and your own entries (`Telescope.record`)

Each entry has a batch id. The queries, logs and exceptions of a request (or of a job or a task) have the id of that request. The page of the request shows them.

## Install

Run these commands in the folder of your app:

```bash
dox add telescope
dox migrate
```

`dox add telescope` adds the package and runs `dox telescope:install`. The command does these steps:

- It writes `lib/config/telescope.dart` with a `TelescopeConfig`.
- It writes `lib/providers/telescope_provider.dart` with `AppTelescopeProvider`.
- It writes the migration of the Telescope tables, the same as `dox telescope:table`. It writes the migration only when the app has `dox_migration`. If the app does not have it, run `dox add orm` first.
- It adds `dox_core` if the app does not have it. It adds `dox_builder` and `build_runner` as dev dependencies, and runs `build_runner`.

The command does not change a file that is already there. If a class in `lib/` already extends `TelescopeProvider`, the command does not write a provider. You can run the command again.

Then start the app and open `http://127.0.0.1:<APP_PORT>/telescope`.

### Install manually

You can also do the steps yourself:

```bash
dart pub add dox_telescope
dox telescope:table
dox migrate
```

`dox telescope:table` writes a migration for three tables: `telescope_entries`, `telescope_entries_tags` and `telescope_monitoring`. The tables work on Postgres, MySQL and SQLite.

Add a provider in `lib/`. Dox finds it. Run `dart run build_runner build` after you add it.

```dart
import 'package:dox_telescope/dox_telescope.dart';

class AppTelescopeProvider extends TelescopeProvider {
  AppTelescopeProvider() : super(TelescopeConfig());
}
```

Then open `http://127.0.0.1:3000/telescope`.

## On and off

Telescope records only when `TelescopeConfig.enabled` is true. The default is true when `APP_ENV` is `development`, `local`, `test` or `testing`. In all other environments the default is false.

When Telescope is off, it adds nothing to the app: no middleware, no listener and no route. Thus the app is not slower.

To turn it on with an env key, read the key in your config:

```dart
TelescopeConfig(enabled: env.telescopeEnabled)
```

## The dashboard

The dashboard has one list page for each type of entry, and one page for each entry. Each list page has a search. The **Go live** button refreshes the list every 5 seconds. Click **Live** to stop the refresh. The pages use no script.

When Telescope is on, the web server writes the address of the dashboard in its log when it starts, for example `Telescope: http://127.0.0.1:3000/telescope`.

The **Back to requests** link at the top of an entry page goes back to the list that you came from, with its search, its page and its **Live** state.

The switch at the bottom of the menu sets the theme: **System**, **Light** or **Dark**. A cookie (`telescope_theme`) keeps the choice for one year. **System** uses the setting of the browser.

### Trace

The page of a request, a job or a scheduled task shows a trace of its batch. Each entry is one row, in the order of its start time. An entry with a duration is a bar: the request, job or task itself, queries, Redis commands and HTTP calls. An entry with no duration is a diamond: logs, exceptions, model events, cache calls, emails and the other types.

The top of the trace shows the total time, the number of spans, queries and errors, and the time in queries, HTTP calls, Redis and the app. The hatched parts of the root bar are app time: no span was busy then. The trace also shows the slowest span and each query that ran more than one time (N+1).

A query that ran more than one time is one row with the count, for example `SELECT posts ×6`. Click the name of this row to show or hide each run. Click its bar to see the group.

Click a row to see its details in the panel next to the trace. The page stays where it is, and the history of the browser does not change: the **Back** button of the browser goes back to the list. The arrow keys and the space bar also select a row. Click **×** to close the panel. Click **Open full entry** to go to the page of the entry. Use **Link to this span** to get a link that opens the page with this span. On a small screen, the panel opens at the bottom of the screen.

The chips above the trace show only some spans: queries, HTTP calls, Redis, cache, logs, errors or slow spans. The trace shows a maximum of 500 rows. The errors and the slow spans come first, then the other spans from the start. The page loads a maximum of 1,000 entries of a batch, and always the request, job or task. After these, it also loads up to 100 exceptions, 100 other errors and 100 slow entries. When a batch has more entries, the trace tells you, and its totals are for the shown entries. The page of each other entry of the batch has a link to the trace.

Each entry stores its start and its duration in microseconds, in the columns `start_us` and `duration_us`. Telescope reads the clock one time for each entry. An entry with no start shows as a diamond at its record time.

### Search

The search box finds the entries of the list page that you are on. Write one or more terms. Spaces or commas go between the terms. An entry must match all the terms.

| Term | Finds |
| --- | --- |
| `boom` | The text in the value of a field or of a tag (`500` of the tag `status:500`). The names of the fields and of the tags do not count: `status` does not find each request. Case is ignored. |
| `"two words"` | The two words together, as one term. In quotes, write `\"` for a quote. A `-`, a `:` or a `*` in quotes is text. |
| `status:500` | The tag `status:500`, or the field `status` with the value. A number must be the full value. Text can be a part of the value. |
| `status:5*` | The tag or the field that starts with `5`. |
| `headers.accept:json` | A field in a field. |
| `payload.items.0.id:5` | A field in an item of a list. A part with only digits is the position in the list, starting at 0. |
| `-status:200` | The entries that do not match the term. |

Some keys have a second name. On the requests page, `path` and `url` find the `uri` field. On the cache page, `action` finds the `type` field. A key that is not a field of the entry finds only tags. The search uses the stored values, so a hidden value (`********`) stays hidden. The `?` button shows examples. Click a tag, a method, a status or a route on an entry page to search for it.

A word reads the first 16,000 characters of the values of an entry. The values of the tags of an entry are always part of a word search. A word ignores the case of all letters on all databases. A `key:value` term also ignores the case of all letters on Postgres and MySQL. On SQLite, it ignores the case of the letters A to Z only: there, `name:ü` does not find `Ü`.

The page of a request shows its queries, logs, exceptions, cache calls, models, emails and the jobs that it dispatched. A query that runs two times in one request has the mark `duplicate`. A slow query has the mark `slow`.

The buttons at the top pause the recording, start it again, and remove all entries. The pause is in the database, so it stops every isolate and every process. The isolate that serves the button stops at once. The other isolates read the change within a few seconds.

### Who can open the dashboard

In `development`, `local`, `test` and `testing`, everyone can open the dashboard. In all other environments, the dashboard gives `403`, until you set `authorize`:

```dart
TelescopeConfig(
  enabled: true,
  middleware: <Object>[AuthMiddleware()],
  authorize: (DoxRequest req) => req.auth?.id() == 1,
)
```

`middleware` runs before the dashboard. Use it to log the user in, so `authorize` can read `req.auth`.

WARNING: The dashboard shows request data, SQL, emails and session data. Do not open it to all users in production.

The buttons send a `POST`. A `POST` from another site gets `403`. The dashboard accepts a `POST` when the `Origin` header has the host of the request, or when the browser sends `Sec-Fetch-Site: same-origin`. A page can not set `Sec-Fetch-Site`. This also works behind a proxy that changes the `Host` header. A `POST` with neither header gets `403`. A `GET` never changes data.

## Data that is hidden

Telescope replaces these values with `********` before it writes them:

- the values of the hidden fields in the query string of a request URL and of an HTTP client URL. A key like `user[password]` or `password[]` is hidden when one of its parts is a hidden field. A key that Telescope can not decode is hidden too.
- the columns of a model that `toJson()` does not show (`hidden`, `visibleFields`, `makeHidden`): in the changes of an update, and in a model that a controller gives or that you dump (Telescope stores its `toJson()`)
- the fragment of a URL (the part after `#`, for example `#access_token=...`)
- the part after `session:`, `rate_limit:` and `auth:throttle:` in a cache key or a Redis key (`hiddenKeyPrefixes`). Telescope does not write the value of such a key. Thus a session id and the data of a session never go into the tables.
- the headers of `hiddenHeaders`: `authorization`, `proxy-authorization`, `cookie`, `set-cookie`, `x-csrf-token`, `x-xsrf-token` and `x-api-key`
- the fields of `hiddenFields`, at all depths of the input, the session, the answer, the cache values, the log data and the query values: `password`, `password_confirmation`, `current_password`, `token`, `access_token`, `refresh_token`, `secret`, `client_secret`, `api_key`, `_token` and `csrf_token`
- the passwords of the Redis commands `AUTH`, `HELLO`, `MIGRATE ... AUTH`, `CONFIG SET` and `ACL SETUSER`, and the user and password in an HTTP client URL
- the hidden headers of an HTTP client request and of its answer
- the secrets in the query and the fragment of a URL in the headers `Referer`, `Location`, `Content-Location` and `Refresh`, for a request, its answer and the HTTP client.
- the secrets in the query of a URL in a field named `url`, `uri`, `href`, `link`, `redirect`, `redirect_url`, `redirect_uri`, `return_url`, `callback_url`, `location` or `referer` (for example in the data of a job)

For a job with `ShouldBeEncrypted`, Telescope stores `encrypted` in place of the job data. It stores the error text of the job as it is, so do not put secret values in the errors of the job. Do not build the `uniqueId` of the job from secret values, because it is stored as plain text.

Telescope changes only the parts of a URL that can hold a secret: the user and password, the fragment (`#...`) and the values of the hidden fields in the query. The rest of the text stays as it was. A text with no `?`, `#` or `@` (for example `Conference Room A`) does not change. A text that is not a URL but has one of these characters is stored up to that character, then `********`.

In a field with a different name, for example `webhook_url`, a URL is stored in full. Add that name to `hiddenFields`.

The recorded address of a request can still show the secrets of a URL that is a query value, for example `?url=https%3A%2F%2F...`. To hide the full value, add the name of the field to `hiddenFields`. Do not add `uri`: this also hides the address of all recorded requests, and `dox replay` can not send them. `url` also hides the `url` field of outgoing HTTP requests. Their `summary` still shows the address.

The names have no case. Give your own lists to change them. Your list replaces the default list, so keep the default names in it:

```dart
TelescopeConfig(
  hiddenFields: <String>[
    ...TelescopeConfig.defaultHiddenFields,
    'webhook_url',
  ],
)
```

A text value that is longer than `maxContentBytes` (default 16 KB of UTF-8) is cut. One entry is at most `maxEntryBytes` (default 64 KB of UTF-8 JSON): when a body has too many fields, Telescope keeps the first fields and writes how many it left out. Each isolate keeps at most `maxBufferBytes` (default 16 MB) of entries in memory. When the buffer is full, Telescope drops new entries until the next write, and writes one line about it to stderr.

A JSON answer that the controller gives as a `String` is stored as JSON, so its hidden fields are hidden too. When that text is longer than `maxEntryBytes`, Telescope does not parse it and does not store it: it stores `[json, N characters]`. Another text answer is stored as it is, cut.

Telescope records a request after the answer is on its way, so the work of the record (the input, the answer, the JSON parse) does not delay the answer.

WARNING: Telescope does not change these values: the values of SQL queries (the bindings), the messages and data of log lines (only hidden field names in the data are hidden), and the messages and stack traces of exceptions. Do not put secrets in them, or remove the watcher.

The dashboard escapes every value that it shows. An email shows in a frame with `sandbox`, so its HTML can not run a script. The pages send a `Content-Security-Policy` that blocks all scripts.

## Database connection

The tables use the default connection. To use another connection, set `connection`:

```dart
TelescopeConfig(connection: 'telescope')
```

Run the migration on that connection too.

## Settings

| Setting | Default | What it does |
| --- | --- | --- |
| `enabled` | on in the local environments | Records only when it is true. |
| `connection` | the default connection | The dox_orm connection of the tables. |
| `path` | `/telescope` | The path of the dashboard. |
| `pruneHours` | 24 | Removes the entries that are older. 0 keeps them. |
| `maxEntries` | 100000 | Keeps only this many entries. 0 keeps all. |
| `watchers` | `defaultWatchers()` | What Telescope records. |
| `ignorePaths` | none | Requests to these paths (and the paths under them) are not recorded. Telescope reads `//` in a path as one `/`, like the router. |
| `hiddenHeaders`, `hiddenFields` | see above | The values to hide. |
| `hiddenKeyPrefixes` | `session:`, `rate_limit:`, `auth:throttle:` | Cache and Redis keys to hide. |
| `maxContentBytes` | 16384 | The maximum UTF-8 bytes of one stored text. |
| `maxEntryBytes` | 65536 | The maximum UTF-8 bytes of the JSON of one entry. |
| `maxBufferBytes` | 16 MB | The maximum bytes of entries in memory in each isolate. |
| `authorize`, `middleware` | none | Who can open the dashboard. |
| `filter` | all entries, or only problems outside the local environments | Says if an entry is stored. |
| `filterBatch` | none | Says if all entries of one request, job or task are stored. It runs when the request, job or task ends. |
| `tag` | none | Gives more tags for an entry. |
| `flushInterval` | 1 second | How long entries wait in memory before Telescope writes them. |

### Watchers

`defaultWatchers()` gives all watchers. Remove a watcher from the list to stop it. Some watchers have options:

```dart
TelescopeConfig(
  watchers: <Watcher>[
    RequestWatcher(slowMs: 500),
    QueryWatcher(slowMs: 50),
    ExceptionWatcher(),
    LogWatcher(level: 'warn'),
    JobWatcher(),
  ],
)
```

`ScheduleWatcher` does not record a run that a filter or a lock skipped (`when`, `skip`, `environments`, `onOneServer`, an overlap lock). It also drops the entries of that run, for example the cache call of the lock. With `onOneServer` on many servers, all servers but one skip each run. Use `ScheduleWatcher(recordSkipped: true)` to record them, with the tag `skipped`.

A watcher of a package that the app does not use (for example no mailer or no Redis) records nothing and costs nothing.

### Filters and tags

Outside the local environments, the default `filter` keeps only problems: exceptions, failed jobs, failed tasks, slow queries and requests with a 5xx status.

Telescope adds tags to the entries, for example `status:500`, `slow`, `failed`, `Auth:12` (the user id) and `Post:7` (a model). An entry with a monitored tag is always stored. Add monitored tags on the Monitoring page.

```dart
TelescopeConfig(
  filter: (IncomingEntry e) => e.isProblem || e.type == EntryType.job,
  tag: (IncomingEntry e) => <String>['tenant:${tenantOf(e)}'],
)
```

`filter`, `filterBatch` and `tag` get the entry before Telescope hides the secrets and cuts the long values. An entry that `filter` drops is never encoded. Do not log or send the content of an entry from these functions.

There is one exception, for an entry whose content is large (more than 4 × `maxEntryBytes` in memory, or too large for `maxEntryBytes` after the cut). Telescope does not keep that content in memory until the batch ends. `tag` and `filter` get the raw entry when it is recorded. `filterBatch` gets the entry with the secrets hidden and the long values cut. The memory that the raw content of the other entries uses counts in `maxBufferBytes`.

With `filterBatch`, the entries of a request, a job or a task stay in memory until it ends. Then `filterBatch` gets the entries that passed `filter`, with the tags of `tag`. An entry with a monitored tag is stored also when `filterBatch` says no.

`filterBatch` decides on a part of a batch:

- Usually the part is the whole batch.
- When a batch is older than one minute (for example a stream that stays open, or a job that crashed), the part that it has then is decided early.
- When the buffer is full (`maxBufferBytes`), the part of the oldest open batch is decided early.
- After an early part, the next entries of the batch make the next part. Each part is decided on its own, with the entries that it has.
- An entry that is not in a running batch is a part of its own. An example is the `processed` entry of a job, which comes after the run of the job.

When the recording is paused, Telescope writes nothing. An entry that was recorded before the pause and is not written yet is dropped too.

## Your own entries

Extend `TelescopeEntry` and give it to `Telescope.record`:

```dart
class PaymentEntry extends TelescopeEntry {
  PaymentEntry(this.orderId, this.cents);

  final int orderId;
  final int cents;

  @override
  EntryType get type => EntryType.event;

  @override
  List<String> get tags => <String>['order:$orderId'];

  @override
  Map<String, Object?> toJson() =>
      <String, Object?>{'summary': 'payment $orderId', 'cents': cents};
}

Telescope.record(PaymentEntry(order.id, 1200));
```

Telescope hides the hidden fields and cuts the long values of your entry, the same as for its own entries. The `EventWatcher` of `defaultWatchers()` turns on the Events page for the type `event`. If you give your own `watchers` list, add `EventWatcher()` to it.

## Read the entries from the command line

A coding agent (for example Claude Code or Cursor) can not read the dashboard easily. Two commands print the same data as JSON. The app does not have to run. The database must run.

```bash
dox telescope:list
dox telescope:list exceptions
dox telescope:list requests --search="status:500" --limit=10 --page=2
dox telescope:show <id>
```

`telescope:list` with no type prints the number of entries of each type, and if the recording is paused. With a type, it prints the newest entries. The type is the name in the URL of the list page, for example `requests`, `queries` or `client-requests`. `--search` takes the terms of the search box. The default `--limit` is 20 and the maximum is 200.

`telescope:show` prints one entry in full. It also prints the trace of its request, job or task:

| Key | Value |
| --- | --- |
| `root` | The request, job or task. |
| `total_ms` | The total time. |
| `time_ms` | The time in queries (`query`), HTTP calls (`http`), Redis (`redis`) and the app (`app`). |
| `queries`, `errors` | The number of queries and of errors. |
| `slowest` | The slowest span. |
| `spans` | The spans in the order of their start time. A query that ran more than one time is one span with a `count` and the total time of its runs. Its `id` is the first run with an error. If there is no error, it is the first slow run, else the first run. |

Each span has an `id`. Give it to `telescope:show` to see that entry in full. The trace shows the first 200 spans. It always shows the errors and the slow spans. `spans_left_out` is the number of the other spans.

To see only some spans, use `--only` with a filter of the trace: `queries`, `http`, `redis`, `cache`, `logs`, `errors` or `slow`. The totals do not change:

```bash
dox telescope:show <id> --only=errors
```

The command reads the first 1,000 entries of a request, job or task, and after these up to 100 exceptions, 100 other errors and 100 slow entries. When there are more, `entries_read` and `entries_total` show the two numbers. An entry that is alone has no `trace`.

When a command fails, the message goes to stderr and the exit code is 1.

Telescope writes new entries after `flushInterval` (1 second). Wait for that time before you read a new request.

`telescope:list` and `telescope:show` only read. They use the same database as the commands in [Cleanup](#cleanup). They run only when `APP_ENV` is `development`, `local`, `test` or `testing`.

The package has a skill for coding agents, `dox-telescope-debug`. It shows the agent how to use the commands and `dox replay`. Install it in your app:

```bash
dart run skills@ get
```

WARNING: Telescope does not hide the values of SQL queries, the text of log lines and the messages of exceptions. An agent can send this data to its AI provider. Do not use the commands on a database with the data of real users.

## Send a recorded request again

After you correct a bug, send the request that showed the bug again. `dox replay` makes the request from its record, so you do not make it by hand:

```bash
dox replay <id>
```

The `id` is the id of an entry of the type `requests`. Find it with `dox telescope:list requests`. The name of the command is `replay`, not `telescope:replay`. The app must run, and the database must run.

CAUTION: A replay is a real request. A `POST`, `PUT`, `PATCH` or `DELETE` changes the data again. It can also send an email again or take a payment again.

The command sends the request to `http://localhost`, on the port of `APP_PORT`. If `APP_PORT` is not set, it uses `PORT`. If `PORT` is not set, it uses 3000. It never sends the request to the recorded host. To use another address, give `--base`. The command then does not send the recorded `Host` header. Do not give the address of a server that has the data of real users.

The command prints the recorded answer and the new answer as JSON:

```json
{"request":{"method":"POST","base":"http://localhost:3000","uri":"/posts"},"recorded":{"status":500,"duration_ms":41.2},"replay":{"status":201,"duration_ms":12.8,"body":{"id":7}},"same_status":false}
```

| Key | Value |
| --- | --- |
| `request` | The `method`, the address (`base`) and the recorded `uri`. |
| `recorded` | The `status` and the `duration_ms` of the recorded request. |
| `replay` | The `status`, the `duration_ms` and the `body` of the new answer. The `body` is JSON, or text when the answer is not JSON. |
| `same_status` | `true` when the two statuses are the same. |

The command does not follow a redirect. `replay` then has the `location` of the redirect. Telescope records the replay as a new request. To find it, wait for `flushInterval`, then run `dox telescope:list requests --limit=1`.

### Hidden values

Telescope does not store the [hidden values](#data-that-is-hidden), for example a password or the `authorization` header. When the request has hidden values, the command prints their names and stops. It sends nothing. Then do one of these:

- Give each value. `--header` gives a header. `--set` gives a hidden field of the query or the body.
- Use `--without-hidden`. The command then sends the request without the hidden headers and fields that you did not give.

```bash
dox replay <id> --header="authorization: Bearer <token>" --set="user.password=<password>"
dox replay <id> --without-hidden
```

The name of a field in `--set` is its path, with dots: `user.password` for the query key `user[password]` or for the JSON field `password` in `user`. An item of a list has its index in the path: `items.0.token`. The query and the body can have the same hidden field. Then `token` is the field of the body, and `query.token` is the field of the query. `--set` gives only hidden values. The command stops when the request has no hidden value with that path. When only a part of a URL in a field is hidden, give the full URL of that field: `--set="callback_url=https://x.com/cb?token=<token>"`. When the hidden JSON value was not a text, give a JSON value: `--set="token=1234"` then sends a number.

`--header` can also replace a header that is not hidden, or add a header.

CAUTION: A value on the command line can stay in the history of your shell. The command does not print the values that you give, but the answer of the app can have them.

### Requests that the command refuses

The record is not always the full request. The command refuses these requests, because a different request gives a result that is not correct:

- a request with files (`multipart/form-data`). Telescope does not record files.
- a request with a body that is not a JSON object or a form (`application/x-www-form-urlencoded`), for example a JSON list or plain text
- a request with a value that Telescope cut because it was too long, and an entry that was too large to record in full
- a form that has the same field more than one time without brackets, for example `tags=a&tags=b`
- a request that an older version of `dox_telescope` recorded. Send it one time to record it again.
- a request with a user name, a password or a `#` part in a URL, when Telescope removed that part. This applies to a body field (for example `url`) and to a header (for example `Referer`). If the same URL also has a hidden query field, the command asks for the full URL.

For a URL in the query, the command can ask for the full value or send the recorded value.

The command also refuses some rare requests, for example a text with a NUL character. The message gives the reason.

### Options

| Option | Use |
| --- | --- |
| `--base=<address>` | The address of the app, for example `http://localhost:8080`. It must start with `http://` or `https://`. |
| `--header="<name>: <value>"` | Sends this header. You can give the option more than one time. |
| `--set="<path>=<value>"` | Gives a hidden value of the query or the body. You can give the option more than one time. |
| `--without-hidden` | Sends the request without the hidden values that you did not give. |
| `--timeout=30` | The time to wait for the full answer, in seconds. The default is 30. |
| `--url=<database url>` | Reads the entry from another database. The default is the database of the commands in [Cleanup](#cleanup). |

After a timeout, the app can still complete the request. Before you replay a `POST`, `PUT`, `PATCH` or `DELETE` again, look at the data.

When the command fails, the message goes to stderr and the exit code is 1. An answer with an error status, for example 500, is not a failure of the command: the exit code is 0. In a script, read `replay.status`. The command runs only when `APP_ENV` is `development`, `local`, `test` or `testing`.

## Pause and monitor from the command line

These commands do the same as the pause button and the Monitoring page of the dashboard:

```bash
dox telescope:pause
dox telescope:resume
dox telescope:monitor             # print the monitored tags as JSON
dox telescope:monitor Auth:12     # monitor a tag
dox telescope:unmonitor Auth:12
```

The running app reads the change within a few seconds. The commands use the same database as the commands in [Cleanup](#cleanup), and they run in all environments.

## Cleanup

Each isolate removes old entries (`pruneHours`, `maxEntries`) every 5 to 10 minutes, after a write. The time has a random part, so the isolates do not remove entries at the same time. Telescope removes 500 rows in each query, and the writes do not wait for it.

The `dox` commands remove entries too:

```bash
dox telescope:prune --hours=48
dox telescope:clear
```

The commands do not start the app, so they do not know `TelescopeConfig.connection`. They use the first database that is set:

1. `--url=<database url>`, for example `--url=postgres://user:pass@host:5432/telescope`.
2. The env key `TELESCOPE_DATABASE_URL`. Set it when the tables are not on the default connection.
3. The database of the migrations: `DATABASE_URL`, or `DB_CONNECTION`, `DB_HOST`, `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD` and `DB_DATABASE`.

A URL that is not valid, or a `DB_CONNECTION` that is not `sqlite`, `postgres` or `mysql`, stops the command with a message and exit code 1.

## How it works

- Each watcher listens to a hook of Dox or of a package: the global middleware, `SqlQueryBuilder().listen`, `ExceptionHandler.listen`, `Logger.listen`, `QueueEvent`, `JobMiddleware.global`, `Scheduler.around` and the failure hook of each task, `CacheStore.listen`, `Gate.after`, `DoxHttpClient.requestListener`, `Mail.onSent`, `Notification.sentListener`, `Model.listenEvents`, `RedisConnection.commandListener`, `ViewEngine.renderListener` and `Inertia.renderListener`.
- The dashboard routes are in a router of the app container. Thus the global middleware of the app runs on them too. `authorize` runs after it.
- The request middleware runs the request in a `Zone` with a new batch id. Thus two requests at the same time keep their own entries. A job and a task get a batch id of their own in the same way.
- Entries wait in memory. A timer writes them in batches. A request never waits for a write. A failed write drops the entries and never stops the request. When a write of many rows fails, Telescope writes the rows again one at a time, and drops only the rows that fail. When the first row fails because of the database (no table, no connection, a timeout), it drops the write at once.
- A batch id or a family hash longer than 32 characters (for example a UUID) is stored as a hash of it, so the entries of one batch stay together. A tag is cut at 255 characters, and a NUL character is removed from it. Telescope does this when the tag comes in, so a monitored tag and a tag search use the same form.
- Tags are matched exactly: `Auth:A` and `auth:a` are two tags, also on MySQL (the tag and id columns use the collation `utf8mb4_bin`).
- The entries of a write and their tags are written in one transaction.
- Telescope does not record its own queries. It does not record the requests to the dashboard and to `ignorePaths`, and it does not record what runs inside them (for example the queries of an auth middleware).
- Each isolate records and writes by itself. A queue worker in another process writes to the same tables. The dashboard reads the tables. This works with `CoreFlags.isolateGroups` on and off.
- In a queue worker or a scheduler process, Telescope records only inside a job or a task. The queries of an idle worker are not recorded.
- When the app stops, Telescope records the last requests and writes the entries that wait in memory. It writes them before `SqlQueryBuilder.close()` closes the database pools, also when the ORM provider shuts down first. After that, Telescope writes nothing. It waits at most 5 seconds, so a database that does not answer does not stop the shutdown.
- A hook with one slot (`Scheduler.around`, `Notification.sentListener`, `RedisConnection.commandListener`, `DoxHttpClient.requestListener`, `ViewEngine.renderListener`, `Inertia.renderListener`) keeps the function that the app put there before, and Telescope calls it too. Telescope puts its function in once in each isolate. The function stays when Telescope stops, and then records nothing. Thus another tool can put its own function around it.
- A request entry has the `isolate` that served it, and `isolate_group` is true when `CoreFlags.isolateGroups` is on.

## Dumps

```dart
Telescope.dump(order.toJson());
```

The value shows on the Dumps page, in the batch of the request. When Telescope is off, `dump` does nothing.

## What is not recorded

- Commands of the `dox` CLI: they run in the CLI process, which does not start the app.
- The output of a scheduled task. The scheduler collects the output of a process task only when the task has `onOutput()`. Telescope does not turn that on, because it changes how the task runs. The error of a failed task is recorded.
- Events: Dox has no event bus.
- Requests that match no route (404).
- An SQL query that fails. Its exception is recorded.
- Errors with a 4xx status. Dox does not report them.

## License

MIT
