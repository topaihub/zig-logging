# LogConfig Contract

This document defines the stable rules for `LogConfig` sink combinations in `zig-logging`.

## Core Rules

1. **Zero-config default**: When no sinks are configured (all fields `null`), `create()` produces a console sink with `style = .pretty`, `color_mode = .auto`, `stream_routing = .split`.

2. **Console and trace_console coexist**: Both may be configured simultaneously. They are composed via `MultiSink`. This is intentional — standard console provides human-readable output while trace console provides structured trace format.

3. **All file sinks coexist**: `file`, `trace_file`, and `rotating` may all be configured together. Each writes independently.

4. **Any console + any file is valid**: Console sinks and file sinks are orthogonal. Any combination is composed via `MultiSink` when more than one sink is active.

5. **Single sink optimization**: When exactly one sink is configured, it is used directly without wrapping in `MultiSink`.

## Validation

`config_validation.validate()` is called before any allocation in `create()`. It rejects only semantically impossible combinations. Currently all combinations are valid — the validator exists as a guard for future matrix growth.

## Sink Count and Composition

| Configured sinks | Result |
|-----------------|--------|
| 0 | Default console pretty |
| 1 | Direct sink (no MultiSink) |
| 2+ | MultiSink wrapping all configured sinks |

## Defaults

| Field | Default |
|-------|---------|
| `level` | `.info` |
| `console` | `null` (but becomes default if nothing else configured) |
| `trace_console` | `null` |
| `file` | `null` |
| `trace_file` | `null` |
| `rotating` | `null` |
| `redact` | `.safe` |
| `trace_provider` | `null` |
