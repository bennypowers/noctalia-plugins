# Llama Swap

Noctalia bar widget and control panel for
[llama-swap](https://github.com/mostlygeek/llama-swap): switch between your
configured **llama-swap profiles**, load and unload models on demand, and keep
an eye on status and token activity.

## Widget

The bar shows the **active llama-swap profile** — the routing profile that
decides which model your API aliases point at right now. When no profile is
active it falls back to the served model's name, then the loaded-model count.

- **Left click** — open the control panel
- **Right click** — plugin settings

## Panel

- **Profile dropdown** — activate any configured llama-swap profile, or *None*
  to deactivate profile routing. The active profile's description is shown
  below the dropdown.
- **Models** — every configured model with its live state (ready / starting /
  stopping / stopped), description, and launch command. Each row has a load
  (▶) or unload (■) button; a *Unload all* button appears when anything is
  loaded.
- **Activity totals** — requests and input / output / cache token counts
  (newer llama-swap builds).
- Version, server URL, and last-update time; a stale banner with retry when
  the server is unreachable, and an error banner when an action fails.

## Settings

| Setting          | Default                 | Notes                           |
|------------------|-------------------------|---------------------------------|
| llama-swap URL   | `http://localhost:8080` | base URL including port         |
| Refresh interval | `5` s                   | polling period (2–60 s)         |

## How it talks to llama-swap

Reads (every poll):

- `GET /running` — loaded models and states (all llama-swap versions)
- `GET /v1/models` — the full configured model list
- `GET /api/version`, `GET /api/metrics/stats`, `GET /api/profiles` — newer
  llama-swap builds only; when absent, the affected UI sections stay hidden

Controls (on demand from the panel):

- `PUT /api/profiles/active` — activate / deactivate a profile
- `GET /upstream/<model>/` — load a model (the same route the web UI uses; it
  blocks until the model is ready)
- `POST /api/models/unload/<model>` and `POST /api/models/unload` — unload

Notes:

- Profile switching only changes routing; models hot-swap on the next request.
- Loading a model bigger than the 30 s HTTP timeout may show an error banner
  even though llama-swap keeps loading — the next poll reconciles the state.
- The plugin does not send API keys; it works against instances without
  `apiKeys` configured (or with the endpoints it uses left open).

## Development

```sh
noctalia plugins lint llama-swap
python3 .github/workflows/validate-plugins.py
lua tests/test_swap.lua
```