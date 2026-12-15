# Testing Guide

Altair uses a specialized testing architecture designed to verify the complex, asynchronous event sequences produced by its reactive generators.

## Architecture

The test suite is partitioned into two main groups to ensure reliability and performance:

- **Parallel Scenarios**: The majority of tests (core methods, caching, write-queue ordering, retries, authentication, etc.) run concurrently using `Amen`'s parallel execution capabilities across both Node.js and headless Chromium.
- **Sequential Scenarios**: Tests that require exclusive access to shared global runtime state—specifically bare-Node `globalThis.caches` fallback testing and offline `navigator.onLine` / server restart simulations—are run one at a time after the parallel suite completes.

### Cross-Platform Execution

Altair is a universal module, and its test suite is designed to run in both Node.js and the browser to ensure consistent behavior across environments.

- **Node.js**: Tests run using the standard `Amen` runner. A global `fetch` and `CacheStorage` implementation (via `undici` in `@dashkite/altair/install`) and a mock `navigator` object are provided to simulate the browser environment, while `test/scenarios/fallback-cache.coffee` additionally verifies the built-in in-memory `Map` fallback when `globalThis.caches` is absent.
- **Browser**: Tests are executed unbundled as native ES modules in a headless Chromium instance using [Mimic](https://github.com/dashkite/mimic) and `@dashkite/genie-atlas`'s local workspace module server (`process.env.ATLAS_URL`, with `<script type="importmap">` injected into `build/browser/test/index.html`). This ensures that Altair correctly handles browser-specific APIs, unbundled ES module resolution, and native `CacheStorage` / cross-origin `fetch` coordination.

The `test/index.coffee` runner orchestrates both environments, running the Node suite first followed by the browser suite, and provisions isolated local Express origins (`origin`, `queueOrigin`, and `otherOrigin`) so per-origin FIFO write queue and cross-origin isolation scenarios execute deterministically without cross-talk.

### Directory Structure

- `test/index.coffee`: The top-level runner responsible for starting the multi-origin test servers and orchestrating the Node and Browser runs.
- `test/scenarios/`: Contains the individual scenario groups (e.g., `caching.coffee`, `request-queue.coffee`, `fallback-cache.coffee`, `retries.coffee`).
- `test/scenarios/helpers.coffee`: Centralizes shared testing utilities.
- `test/server/`: Dedicated Express server routes used for simulated network responses, delayed writes, transient HTTP errors, and server-side request arrival/completion logs.

## Shared Helpers

To maintain a consistent and readable test style, use the utilities provided in `test/scenarios/helpers.coffee`:

- `subtest`: A wrapper around `Amen.test` with a default 5s timeout to accommodate serialized multi-write delays on shared origins.
- `advance`: An imperative helper for moving a generator forward. It automatically detects and throws unexpected errors unless explicitly told not to.
- `HTTP`: A pre-configured Altair instance using standard Sublime and SkySublime rules.

## The Declarative Advancement Pattern

Most tests follow a declarative "advancement" pattern to verify the exact sequence of events. You can use shorthand string keys to match common events, which are defined in `test/scenarios/events.yaml`.

```coffeescript
# 1. Initiate the request
events = HTTP.get { origin, target: "/status/200" }

# 2. Assert each event using shorthand names
await advance events, "cache-miss"

{ value: { response }} =
  await advance events, "ok"
assert.equal 200, response.status

# You can pass an array of event names
await advance events, [
  "success"
  "done"
]
```

### Merging Options

If you need to override or extend a named event specifier, pass an object with the `name` property:

```coffeescript
# Override 'throw' or provide 'next' values
await advance events,
  name: "retry"
  next: true
```

### Common Event Names

Commonly used event names from `events.yaml` include:

- `cache-miss` / `cache-hit`
- `ok` / `created` / `no-content`
- `success` / `failure`
- `retry`
- `done` (matches `{ done: true }`)

## Adding New Tests

1. **Create a scenario file**: Add a new file in `test/scenarios/`.
2. **Export a function**: The default export should be a function that accepts a `context` (containing `origin`, `queueOrigin`, `otherOrigin`, etc.) and returns an array of tests.
3. **Register the scenario**: Add your new scenario to either the `parallel` or `sequential` dictionary in `test/scenarios/index.coffee`.

## Running Tests

Use the project task manager command:

```bash
npx genie test
```

This will build the project and execute the top-level runner. Note that if the sequential tests fail or hang, they may leave the test server running; ensure you kill any lingering processes before restarting.

## Related Documentation

- [Reference](reference.md)
- [Recipes](recipes.md)
- [Technical Notes](technical-notes.md)
