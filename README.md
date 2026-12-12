# Headroom

A menu bar app for Apple silicon Macs that run local AI models. It shows how much memory is really in use, which models are loaded, and how much room is left for the next one, and it loads and unloads models with a switch.

- **Memory, measured like Activity Monitor.** Memory Used is App Memory + Wired + Compressed, read from the same kernel counters. The bar splits it into your apps, AI models and macOS, then cached and free, with a tick at the GPU memory limit.
- **Real memory pressure.** Pressure comes from macOS itself, not from a percentage. An orange **Swapping** badge appears while memory is moving to or from disk.
- **Model switches** for Ollama, LM Studio and MLX (`mlx_lm.server`). Draw Things and `llama-server` show up in Top apps by memory, tagged AI.
- **Fit check.** Loading a model asks first when it won't fit in the room left, or when the Mac has been swapping in the last 30 seconds.
- **Top apps by memory,** with each app's helper processes added together and a quit button (with confirmation) for each. Parts of macOS show a lock instead. Ollama and LM Studio show the model memory they report, because a model file mapped into memory for the GPU doesn't count toward the app's own footprint.

## Requirements

- macOS 13 or later on Apple silicon. Release builds also include Intel code, but Headroom hasn't been tested on Intel Macs.
- Apple's command-line tools (`xcode-select --install`). Xcode itself isn't needed.
- At least one of: [Ollama](https://ollama.com), [LM Studio](https://lmstudio.ai) 0.4 or later with its local server on, or [mlx-lm](https://github.com/ml-explore/mlx-lm).

## Build

```
git clone https://github.com/wbrooks88/headroom.git
cd headroom
bash build.sh --install
```

| Command | What it does |
| --- | --- |
| `bash build.sh` | Builds `build/Headroom.app` |
| `bash build.sh --run` | Builds, quits the running copy and opens the new one |
| `bash build.sh --install` | Builds, copies to /Applications and opens it |
| `bash build.sh --release` | Universal build, Developer ID signed, notarized and zipped into `dist/` |

Output also goes to `build.log`.

### Signing

Without settings, the app gets an ad hoc signature and runs only on the Mac that built it. To sign with your own certificate, copy `release.env.example` to `release.env` (it's ignored by git) and set:

- `SIGN_IDENTITY`: a certificate from `security find-identity -v -p codesigning`, such as `Developer ID Application: Your Name (TEAMID)`. Builds signed this way use the hardened runtime and keep keychain access across rebuilds.
- `NOTARY_PROFILE`: for `--release` only. Create it once with `xcrun notarytool store-credentials <profile name> --apple-id <Apple ID> --team-id <team ID>`.

Headroom can't be sandboxed, so it can't go on the Mac App Store: it measures other apps' memory and starts `mlx_lm.server`, which the App Sandbox doesn't allow.

## How it works

| Part | Source |
| --- | --- |
| Memory Used, cached, free | `host_statistics64` (the same counters as `vm_stat`) |
| Pressure | `kern.memorystatus_vm_pressure_level`, plus a memory-pressure dispatch source |
| Swap used and swap rate | `vm.swapusage`, and the change in swapped pages every 2 seconds |
| GPU memory limit | Metal's `recommendedMaxWorkingSetSize`, or `iogpu.wired_limit_mb` if you've raised it |
| Per-app memory | `proc_pid_rusage` physical footprint, the Memory column in Activity Monitor |
| Ollama | `/api/tags`, `/api/ps`, and `/api/generate` with `keep_alive` -1 (load) or 0 (unload) |
| LM Studio | `/api/v1/models`, `/api/v1/models/load`, `/api/v1/models/unload` |
| MLX | Models in the Hugging Face cache with "mlx" in their name; loading starts `mlx_lm.server`, unloading stops it |

- **Your apps** adds up the footprint of every process you own, outside macOS's system folders. Web pages and virtual machines count as apps. **AI models** is the larger of what the runtimes report and what their processes hold. **macOS** is the rest of Memory Used, worked out by subtraction, because a normal app can't measure system processes one by one. Memory that apps share is counted once per process, so "Your apps" can run a little high. Hover over the bar for Activity Monitor's own App Memory, Wired and Compressed figures.
- **Room for next model** is the GPU memory limit minus memory held by models, capped by free plus cached memory minus a reserve for macOS (4 GB by default, in Settings). A model's need is estimated as its size on disk plus 15% for its context cache.
- **Swapping** shows when pages move to or from disk at 1 MB/s or more.
- Headroom talks only to `127.0.0.1`. It sends nothing off your Mac.

## Settings and notes

- **Ports:** Ollama 11434, LM Studio 1234, MLX 8080 by default.
- **MLX:** Headroom looks for `mlx_lm.server` in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, conda folders, and virtual environments under `~/.venvs`, `~/.virtualenvs`, `~/venvs`, pipx and uv. If yours is elsewhere, run `which mlx_lm.server` and paste the path into Settings. Flags your `mlx_lm.server` version supports go in "Extra server arguments". Server output goes to `~/Library/Logs/Headroom/mlx-server.log`.
- **LM Studio:** start its local server (Developer tab, or `lms server start`). If API tokens are on, paste one in Settings; it's stored in your login keychain.
- **Ollama:** a model switched on stays loaded (`keep_alive: -1`) until you switch it off. Another app's request can change that, so the countdown shown always comes from Ollama.

## License

MIT. See [LICENSE](LICENSE).
