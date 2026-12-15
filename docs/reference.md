# Reference

## Core Concepts

Before exploring the API, it is helpful to understand the core structures that Altair relies upon across its methods.

### Specifiers

Altair HTTP methods accept a `specifier`. A specifier is a data structure, typically a plain object, that describes the desired HTTP request. Common properties include `origin`, `target`, `query`, `headers`, `resource`, and `content`. Altair passes this specifier directly to the underlying protocol's Request Builder (such as `Sublime.Request.Builder`) to construct a formal request representation.

### Reactors

Rather than returning a standard Promise, Altair methods return a `reactor`. A reactor is an asynchronous generator that yields a stream of discrete semantic events throughout the lifecycle of the request. By yielding events instead of just the final response, a reactor allows consumers to observe and interact with intermediate states, such as cache hits, authentication challenges, and offline retries.

### Per-Origin Write and Read Queues

Altair classifies HTTP methods into **writes** (`post`, `put`, `delete`, `patch`) and **reads** (`get`, `head`, `options`), coordinating them through a module-shared per-origin `Queue` (`writes` and `reads` FIFO queues) alongside the shared `"altair"` cache store (`globalThis.caches.open("altair")`, with an automatic spec-compatible in-memory `Map` fallback in bare Node.js contexts where `globalThis.caches` is not installed):

- Multiple `Altair` instances in the same runtime share the exact same per-origin `writes` and `reads` queues and write-through cache store.
- Writes enter `preparing` lazily when iteration begins (`.next()`), apply optimistic write-through cache updates (`put` seeding a synthetic `200` entry, `delete` evicting it) **before** yielding `cache-miss`, and drain their network requests serially in strict FIFO order from `writes`.
- Reads await any in-memory `preparing` write on that origin (`handle.beforeCache`), check the write-through cache **first** (yielding `cache-hit` immediately without entering `reads` or waiting for in-flight writes to settle on the network), and on `cache-miss` yield `cache-miss` immediately before enqueuing onto `reads` (`handle.turn`). As soon as `writes` becomes empty, `Queue` drains `reads` in FIFO order, dispatching all queued reads concurrently onto the network.

### Event Schema

When a reactor yields an event, it always follows a consistent schema:

- `name`: A lowercase, hyphenated string representing the event type or status (e.g., `not-found`, `cache-hit`).
- `scope`: A string indicating the lifecycle phase, constrained to either `"request"` or `"response"`.
- `request`: The formalized request object (e.g., a `Sublime.Value`).
- `response`: The formalized response object, present only if a response has been received.
- `error`: The caught error object, present only for `error` events.

## Altair

The `Altair` class provides the primary interface for initiating reactive HTTP requests. It relies on a protocol provider, typically [Sublime](https://github.com/dashkite/sublime), to define the underlying request and response structures.

### queue
$queue \to queue$

Exposes the module-shared per-origin `Queue` singleton (also available as a named `Queue` export from `@dashkite/altair` and default export from `@dashkite/altair/queue`).

### make
$make: \to altair$

Creates and returns a new, inactive Altair instance. You must configure the instance with a protocol provider before you can dispatch requests.

```coffeescript
import Altair from "@dashkite/altair"

client = Altair.make()
```

### use
$use: protocol \to altair$

Configures the Altair instance to use the provided `protocol` handler for all request and response processing. This method returns the Altair instance itself, allowing for method chaining during initialization.

```coffeescript
import Altair from "@dashkite/altair"
import Sublime from "@dashkite/sublime"

HTTP = Altair.make().use Sublime.make()
```

### get
$get: specifier \to reactor$

Initiates an HTTP `get` request to retrieve a resource. Altair awaits any concurrently `preparing` write on the target origin, checks its local write-through cache first (yielding `cache-hit` immediately if a synthetic `put` entry exists), and on `cache-miss` yields `cache-miss` immediately before enqueuing onto the origin's `reads` queue, which drains concurrently as soon as the origin's `writes` queue is empty.

```coffeescript
events = HTTP.get 
  origin: "https://api.example.com"
  target: "/authors/1"
```

### put
$put: specifier \to reactor$

Initiates an HTTP `put` request to replace a resource. Altair registers the write on the per-origin `writes` queue, optimistically updates the local write-through cache with a synthetic `get` response before yielding `cache-miss`, dispatches the network request in strict per-origin FIFO write order, and removes the temporary synthetic cache entry once the network lifecycle settles.

```coffeescript
events = HTTP.put 
  origin: "https://api.example.com"
  target: "/authors/1"
  content: { name: "Alice" }
```

### post
$post: specifier \to reactor$

Initiates an HTTP `post` request to create a new resource or submit data. Unlike `put`, this method does not populate the write-through cache because the resulting resource identifier or state is determined by the server, while still participating in the per-origin FIFO `writes` queue so subsequent writes and queued `reads` observe post-creation server state.

```coffeescript
events = HTTP.post 
  origin: "https://api.example.com"
  target: "/authors"
  content: { name: "Bob" }
```

### delete
$delete: specifier \to reactor$

Initiates an HTTP `delete` request to remove a resource. Altair registers the write on the per-origin `writes` queue, optimistically clears any corresponding synthetic entry from the local write-through cache before yielding `cache-miss`, and dispatches the network request in strict per-origin FIFO write order.

```coffeescript
events = HTTP.delete 
  origin: "https://api.example.com"
  target: "/authors/1"
```

### patch
$patch: specifier \to reactor$

Initiates an HTTP `patch` request to partially modify an existing resource, participating in per-origin FIFO write serialization alongside `post`, `put`, and `delete`.

```coffeescript
events = HTTP.patch 
  origin: "https://api.example.com"
  target: "/authors/1"
  content: { status: "active" }
```

### head
$head: specifier \to reactor$

Initiates an HTTP `head` request. This behaves like a `get` request—checking preparation and write-queue readiness on `cache-miss`—while the server omits the response body, making it useful for checking headers or verifying resource existence.

```coffeescript
events = HTTP.head 
  origin: "https://api.example.com"
  target: "/authors/1"
```

### options
$options: specifier \to reactor$

Initiates an HTTP `options` request to describe the communication options available for the target resource.

```coffeescript
events = HTTP.options 
  origin: "https://api.example.com"
  target: "/authors/1"
```

## Queue

The `Queue` singleton coordinates per-origin `writes` and `reads` FIFO queues across all `Altair` instances in the runtime. Import it via `import { Queue } from "@dashkite/altair"` or `import Queue from "@dashkite/altair/queue"`.

### isWrite
$isWrite: method \to boolean$

Returns `true` when `method` is a mutating HTTP method (`post`, `put`, `delete`, or `patch`, case-insensitive), and `false` otherwise.

### extractOrigin
$extractOrigin: specifier \to origin$

Synchronously extracts and normalizes a preliminary RFC 6454 origin string from `specifier.origin`, `specifier.resource?.origin`, or an absolute `specifier.url`, returning `undefined` when the origin will only become known asynchronously during `Request.Builder` resolution.

### extractRequestOrigin
$extractRequestOrigin: request, fallback \to origin$

Extracts the canonical origin string from a built Sublime `request` (`request.url` or `request.data`), returning `fallback` when unavailable.

### begin
$begin: specifier \to handle$

Creates a polymorphic write or read request handle (`{ isWrite, beforeCache, ready, turn, suspend, resume, complete, release }`). Write handles reserve their FIFO slot in `preparing` / `writes`, advance serially on `turn()`, suspend/resume across `401` and offline backoff, and hold `reads` across a microtask handoff window on `complete()`. Read handles await local `writethru` preparation on `beforeCache(request)`, enqueue onto `reads` on `turn()` when `writes` has activity (draining concurrently once `writes` empties), and splice themselves out of `reads` on early `release()`.

### inspect
$inspect: origin \to snapshot$

Returns a read-only `{ preparing, writes, reads, graceCount, unresolvedPreparing }` count snapshot for `origin`.

## Reactor Events

The following section details the specific events that an Altair reactor may yield during the request lifecycle.

### cache-hit
`{ name: "cache-hit", scope: "request", request, response }`

Yielded by read requests when a matching entry is found in the write-through cache after `handle.beforeCache(request)`. Returns immediately without entering `reads` or waiting for in-flight writes on the origin to finish their network round-trip.

### cache-miss
`{ name: "cache-miss", scope: "request", request }`

Yielded when no matching entry is found in the write-through cache, signaling that a network request is imminent. For write requests, `cache.writethru` has already completed before `cache-miss` is yielded; for read requests, `cache-miss` is yielded immediately before enqueuing onto `reads` via `handle.turn()`.

### authenticate
`{ name: "authenticate", scope: "request", challenges }`

Yielded when a `401 Unauthorized` response is received and retry budget remains. Before yielding `authenticate`, an in-flight write suspends itself from `writes` (immediately advancing subsequent writes or draining `reads` so concurrent authentication flows and reads on the same origin never deadlock); if the consumer resumes the generator with `true`, the write re-enqueues onto `writes` before re-dispatching.

### retry
`{ name: "retry", scope: "request", request }`

Yielded immediately before any retry attempt, including authentication rebuilds, offline backoff attempts (which also suspend active writes during backoff sleep), or transient HTTP protocol retries (`429`, `503`, `504`, during which an active write retains its head-of-queue slot).

### error
`{ name, scope: "request", error }`

Yielded when an unrecoverable internal error occurs, such as an invalid URL or a network failure while online. The `name` is the normalized error message.

### success
`{ name: "success", scope: "response", request, response }`

Yielded when a successful HTTP response (2xx) is received and processed.

### failure
`{ name: "failure", scope: "response", request, response }`

Yielded when a failure HTTP response (non-2xx) is received that was not handled by retries, or in `scope: "request"` for fatal pre-dispatch and network errors.

### [status]
`{ name, scope: "response", request, response }`

Yielded for every received response, where `name` is the normalized Sublime response description (e.g., `ok`, `not-found`, `created`).

## Related Documentation

- [Recipes](recipes.md)
- [Technical Notes](technical-notes.md)
- [Testing Guide](testing.md)
