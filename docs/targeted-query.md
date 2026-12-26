# Targeted query (macOS)

Find controls by text or role without a screenshot or a full AX tree. The app must already be running. Query does not launch, activate or raise it.

Query and act in one session, with an MCP connection or `batch`:

```sh
ultraterm-computer-use call query --args '{"app":"Safari","text":"Compose","role":"button","exact":true}'
```

After checking the result, act on its `index` in the same session, and only when the search was complete and matched once. Separate CLI calls cannot share indexes. Handles expire after 120 seconds, with at most 5000 retained in one native session. Query again after reset or session end. Actions revalidate the app process, window, control and current geometry; failed validation never falls back to cached coordinates.

## Options and results

Provide at least one of `text` and `role`. When both are present, both must match. Text matches title, description or value without case sensitivity. Roles accept either `button` or `AXButton`.

| Option | Batch / MCP argument | Default | Meaning |
| --- | --- | --- | --- |
| `text` | `text` | None | Control text, at most 1000 UTF-16 code units |
| `role` | `role` | None | AX role, at most 1000 UTF-16 code units |
| `exact` | `exact` | `false` | Match the whole text; otherwise use a substring. An exact miss never retries as a substring |
| `limit` | `limit` | `20` | Positive result limit, capped at 100 |
| `maxNodes` | `max_nodes` | `500` | Positive traversal/queue budget, capped at 5000 |
| `windowId` | `window_id` | Current window | An app window ID, from 1 through 4294967295 |

The result contains `matches`, `truncated`, `stop_reason`, `visited_nodes`, `window_id` and the effective `limit` / `max_nodes`. Each match includes `index` and the available role, title, value, identifier, window-relative bounds and actions.

`truncated: true` means the search is incomplete. An empty `matches` array then does not establish that the control is absent. Reasons are `limit`, `max_nodes`, `timeout`, `ax_error` and `text_limit`; a complete search reports `complete`. Long text is searched only within a bounded prefix, and output text is capped at 1000 characters. Reaching the result limit conservatively marks the search incomplete.

Traversal has a two-second cooperative deadline and per-call AX messaging timeouts. The deadline cannot forcibly interrupt an in-flight system call. Results depend on the app's exposed AX controls; unrendered rows and controls outside the window may be absent. Windows and Linux do not support query yet.
