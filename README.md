# dox_telescope

A debug dashboard for [Dox](https://dartondox.dev) apps. It records what the app does and shows it at `/telescope`:

- requests, queries, exceptions and logs
- jobs and batches of `dox_queue`, and the tasks of `dox_scheduler`
- cache calls, `Gate` checks, outgoing HTTP requests, emails, notifications, model writes, Redis commands and view renders
- the values that you give to `Telescope.dump()`

Each entry has a batch id. The queries, logs and exceptions of a request (or of a job or a task) have the id of that request. The page of the request shows them.

## Install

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

The dashboard has one list page for each type of entry, and one page for each entry. A list page refreshes every 5 seconds. Each list page has a search by tag.

The page of a request shows its queries, logs, exceptions, cache calls, models, emails and the jobs that it dispatched. A query that runs two times in one request has the mark `duplicate`. A slow query has the mark `slow`.

The buttons at the top pause the recording, start it again, and remove all entries. The pause is in the database, so it stops every isolate and every process.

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

The buttons send a `POST`. A `POST` from another site gets `403`: the dashboard checks the `Origin` header (or `Sec-Fetch-Site`). A `GET` never changes data.

## Data that is hidden

Telescope replaces these values with `********` before it writes them:

- the headers of `hiddenHeaders`: `authorization`, `proxy-authorization`, `cookie`, `set-cookie`, `x-csrf-token`, `x-xsrf-token` and `x-api-key`
- the fields of `hiddenFields`, at all depths of the input, the session, the answer, the cache values, the log data and the query values: `password`, `password_confirmation`, `current_password`, `token`, `access_token`, `refresh_token`, `secret`, `client_secret`, `api_key`, `_token` and `csrf_token`
- the arguments of the Redis `AUTH` and `HELLO` commands, and the user and password in an HTTP client URL

The names have no case. Give your own lists to change them.

A text that is longer than `maxContentBytes` (default 16 KB) is cut.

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
| `ignorePaths` | none | Requests to these paths are not recorded. |
| `hiddenHeaders`, `hiddenFields` | see above | The values to hide. |
| `maxContentBytes` | 16384 | The maximum length of a stored text. |
| `authorize`, `middleware` | none | Who can open the dashboard. |
| `filter` | all entries, or only problems outside the local environments | Says if an entry is stored. |
| `filterBatch` | none | Says if all entries of one request, job or task are stored. |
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

## Cleanup

Each isolate removes old entries (`pruneHours`, `maxEntries`) every 5 minutes, after a write.

The `dox` commands remove entries too. They use the database of `.env`, like the migrations:

```bash
dox telescope:prune --hours=48
dox telescope:clear
```

## How it works

- Each watcher listens to a hook of Dox or of a package: the global middleware, `SqlQueryBuilder().listen`, `ExceptionHandler.listen`, `Logger.listen`, `QueueEvent`, `JobMiddleware.global`, `Scheduler.around`, `CacheStore.listen`, `Gate.after`, `DoxHttpClient.requestListener`, `Mail.onSent`, `Notification.sentListener`, `Model.listenEvents`, `RedisConnection.commandListener` and `ViewEngine.renderListener`.
- The request middleware runs the request in a `Zone` with a new batch id. Thus two requests at the same time keep their own entries. A job and a task get a batch id of their own in the same way.
- Entries wait in memory. A timer writes them in batches. A request never waits for a write. A failed write drops the entries and never stops the request.
- Telescope does not record its own queries, and does not record the requests to the dashboard.
- Each isolate records and writes by itself. A queue worker in another process writes to the same tables. The dashboard reads the tables. This works with `CoreFlags.isolateGroups` on and off.
- In a queue worker or a scheduler process, Telescope records only inside a job or a task. The queries of an idle worker are not recorded.
- When the app stops, Telescope writes the entries that wait in memory.

## Dumps

```dart
Telescope.dump(order.toJson());
```

The value shows on the Dumps page, in the batch of the request. When Telescope is off, `dump` does nothing.

## What is not recorded

- Commands of the `dox` CLI: they run in the CLI process, which does not start the app.
- Events: Dox has no event bus.
- Requests that match no route (404).
- Errors with a 4xx status. Dox does not report them.

## License

MIT
