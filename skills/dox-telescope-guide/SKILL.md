---
name: dox-telescope-guide
description: Use when you add or set up dox_telescope, the debug dashboard at /telescope of a Dox (Dart) app, its watchers, tags, filters, dashboard access or the telescope dox commands. To debug an app with the recorded data, use dox-telescope-debug.
---

# Dox telescope

`dox_telescope` records requests, queries, exceptions, logs, jobs, scheduled tasks, cache calls, gate checks, HTTP client requests, emails, notifications, model writes, Redis commands and view renders. It shows them at `/telescope`.

## Set up

```bash
dart pub add dox_telescope
dox telescope:table
dox migrate
```

Add a provider in `lib/`, then run `dart run build_runner build`:

```dart
class AppTelescopeProvider extends TelescopeProvider {
  AppTelescopeProvider() : super(TelescopeConfig());
}
```

## Rules

- `enabled` is on by default only when `APP_ENV` is `development`, `local`, `test` or `testing`. When it is off, Telescope adds nothing.
- Outside the local environments the dashboard gives 403 until the config has `authorize`. Use `middleware: <Object>[AuthMiddleware()]` so `authorize` can read `req.auth`.
- Do not write your own hooks for the watched packages. The provider connects all watchers. Remove a watcher from `watchers` to stop it.
- Secret headers and fields are hidden before they are stored (`hiddenHeaders`, `hiddenFields`). To add your own secret field names, set `hiddenFields` to `<String>[...TelescopeConfig.defaultHiddenFields, 'my_field']`. Your list replaces the default list.
- Entries outside a request, a job or a task are recorded only in the web server process.
- `connection` picks the database connection of the tables. Run the migration on the same connection.
- `dox telescope:prune --hours=N` and `dox telescope:clear` use the database of `.env`.
- `Telescope.dump(value)` records a value in the batch of the request.
- `dox telescope:pause`, `telescope:resume`, `telescope:monitor [tag]` and `telescope:unmonitor <tag>` do the same as the dashboard buttons.
- `dox telescope:list` and `dox telescope:show <id>` print the entries and the traces as JSON. The skill `dox-telescope-debug` shows how to use them.
- `dox replay <id>` sends a recorded request again to the app that runs on `localhost`. It is a real request, so a `POST` changes the data again. The skill `dox-telescope-debug` shows how to use it.
