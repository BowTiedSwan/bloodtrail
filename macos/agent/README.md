# Blood Trail agent tools for macOS

Ask for a small JSON result without collecting a full report. The optional `bt-agent` executable uses the Mac app's native memory, disk, process and TCP readers. The existing Blood `bt` executable, release packaging and desktop app are unchanged.

## Build and run

On macOS 15+ with Xcode Command Line Tools, from the repository root:

```sh
bash macos/agent/build.sh
out/agent/bt-agent status --json
out/agent/bt-agent serve
```

`serve` runs in the foreground. Leave it running to share measurements across CLI and MCP clients. Stop it with Ctrl-C. No login item is installed. There is no runtime dependency on Python, Blood, a model provider or the desktop app.

Try these in another terminal. All queries print JSON, including without `--json`.

```sh
out/agent/bt-agent cpu
out/agent/bt-agent cpu --top 5
out/agent/bt-agent memory --top 10
out/agent/bt-agent disk
out/agent/bt-agent app --app Brave
out/agent/bt-agent network --app Brave
out/agent/bt-agent history --last 30m
out/agent/bt-agent diagnose
```

## MCP over stdio

Point an MCP client at the absolute executable path, passing `mcp` as its only argument. For clients that use `mcpServers`:

```json
{
  "mcpServers": {
    "bloodtrail": {
      "command": "/absolute/path/to/out/agent/bt-agent",
      "args": ["mcp"]
    }
  }
}
```

| Tool | Arguments | Scope |
|---|---|---|
| `system_status` | none | CPU, memory, pressure, swap, disk, age and CPU window |
| `top_processes` | `sort` = `cpu` or `memory`, `limit` | Individual readable processes belonging to the current user |
| `app_details` | `app` required, `limit` | Matching processes including bundled helpers, ordered by footprint |
| `network_connections` | `app`, `limit` | Established TCP counts by process, including loopback |
| `resource_history` | `minutes` = 1–60, default 30 | One-minute buckets with sample counts, peak CPU, peak RAM and minimum free disk |
| `system_diagnose` | none | One-sample flags: CPU ≥85%, pressure warning or critical, or <10 GiB free |

`limit` (`--top`) defaults to 5 and accepts 1–50. `app` matches a case-insensitive substring of a process name or outer `.app` bundle name. Results can span several apps. Multiple processes can share memory; summing footprints does not give system usage. CPU percentages use total machine capacity. Times are Unix milliseconds, ages and intervals are milliseconds, sizes are bytes. Unavailable system counters are `null`. A single reading cannot establish the cause of a slowdown.

## Collection and privacy

- At initialization, `mcp` starts a collector if it can acquire the per-user lock. Clients share a private Unix socket in the user's temporary directory, with a same-user check on both ends. Only aggregate status and history are served on this socket. No TCP listener, outbound requests, process control, shell execution or file-cleaning tools.
- The collector samples every two seconds and keeps up to 1,800 system snapshots in RAM for at most an hour. History starts when the owner starts. Sleep and missing intervals are not backfilled. History ends when that owner exits, including when its MCP input closes. Start `serve` first for history independent of individual MCP clients. A stale socket is replaced on next startup.
- Without a collector, or when the latest reading is over six seconds old, `status` and `diagnose` sample directly over about 250 ms. `history` reports `available: false` if there is no collector. `memory` and `disk` read directly. CPU uses per-core Mach counters to avoid repeated cached host totals at short intervals.
- Process queries are on demand. CPU rankings and app details take two process samples about 250 ms apart and match PID **and** start time. A new process can have an unknown CPU share. Memory rankings use one sample. The network tool reads sockets only on request, and cannot see UDP/QUIC or every protected process. Counts may be incomplete.
- Process names and usage can be sensitive. Only connect trusted clients: the client may forward replies to a remote model. No command lines or executable paths are returned. The CLI exposes peer IPs and ports only with `network --addresses`. For MCP, the operator must launch `mcp --allow-addresses` **and** the caller must set `include_addresses: true`. `limit` also bounds peers per returned process. No process names or addresses are stored in history.

## Verification

```sh
bash macos/agent/build.sh test
uv run --with 'mcp==1.30.0' macos/agent/benchmark.py
```

The first command requires Python 3 and uses the standard library. The second is optional: it uses the official Python MCP SDK to check initialization, discovery, all six tools and shared history, and reports median local latency and result bytes. It uses a separate socket directory. The warm MCP measurement excludes setup and counts the JSON text payload, excluding transport framing. Native commands use different sampling windows, units and scopes. These measurements do not measure model latency or token costs.
