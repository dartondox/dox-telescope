# Example

Add the tables:

```bash
dox telescope:table
dox migrate
```

Add a provider in `lib/`. Dox finds it.

```dart
import 'package:dox_core/dox_core.dart';
import 'package:dox_telescope/dox_telescope.dart';

class AppTelescopeProvider extends TelescopeProvider {
  AppTelescopeProvider()
    : super(
        TelescopeConfig(
          // the dashboard in production: only for user 1
          authorize: (DoxRequest req) => req.auth?.id() == 1,
          watchers: <Watcher>[
            ...defaultWatchers(),
          ],
        ),
      );
}
```

Record a value from your code:

```dart
Telescope.dump(<String, Object?>{'total': order.total});
```

Open `/telescope` in the browser.
