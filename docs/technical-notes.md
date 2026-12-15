# Technical Notes

## System Architecture

### The Platonic HTTP Interface

Altair relies on [Sublime](https://github.com/dashkite/sublime), which provides a platonic representation of HTTP requests and responses. By defining requests and responses as simple data structures, Altair decouples the abstract definition of a network operation from the concrete execution layer. This enables metaprogramming and rules-based transformation of HTTP traffic before it hits the network.

### Functional Composition

Underneath the hood, Altair utilizes [Joy](https://github.com/dashkite/joy) for functional metaprogramming and composition. By combining the simplicity of Lodash with the functional pipeline concepts of Rambda, Joy allows Altair to express complex transformations, such as semantic normalization of event names, without resorting to imperative state mutation.

### Generators as Coroutines

Rather than treating a network request as a single [Promise](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Promise) that eventually resolves or rejects, Altair models the HTTP request-response lifecycle as a stream of discrete semantic events. This is achieved using asynchronous generators, which function as [Coroutines](https://en.wikipedia.org/wiki/Coroutine).

This reactive architecture aligns with [Reactive Programming](https://en.wikipedia.org/wiki/Reactive_programming) paradigms, allowing the consumer to pause execution, yield control back to the caller (such as `EventCoroutine` from the `@dashkite/reactive` library), and handle intermediate lifecycle events like retries or cache hits before the final response is processed.

## Network Strategies

### Optimistic Write-Through Caching

Altair implements a [write-through cache](https://en.wikipedia.org/wiki/Cache_(computing)#Writing_policies) to improve perceived performance and enable immediate interface updates.

When a `put` request is initiated, Altair automatically provisions a synthetic `get` entry in the local `altair` cache store before yielding `cache-miss`. This entry uses the request's content payload as its body, preserves an acceptable `content-type` header derived from the request's `content-type` or `accept` headers so content negotiation (including vendor media types such as `+json`) succeeds, and is immediately marked with an `ok` status. This strategy assumes that the `put` request's body content mirrors what a subsequent `get` request would return, which strictly aligns with standard [HTTP caching semantics](https://developer.mozilla.org/en-US/docs/Web/HTTP/Caching).

Subsequent `get` requests yield a `cache-hit` immediately (`0ms` network wait) if the resource is found in the local cache, reducing perceived latency. Conversely, when a `delete` request is initiated, Altair removes the corresponding `get` entry before yielding `cache-miss` to prevent serving stale data. Once a `put` or `delete` network lifecycle settles (or is aborted via generator `.return()`), the temporary synthetic entries are cleaned up, returning control to standard server-driven HTTP caching semantics.

In browsers and Node.js processes that import `@dashkite/altair/install`, Altair persists synthetic entries via `globalThis.caches.open("altair")`. In bare Node.js environments where `globalThis.caches` is undefined, Altair automatically falls back to a named, spec-compatible in-memory `Map` store (`FallbackCache`) that enforces `GET`-only cache matching and clones stored `Response` instances on both `put` and `match`.

### Shared Per-Origin Write and Read Queues

Multiple `Altair` instances in the same runtime (for example, `Broadway`'s resource client and a separate query-parameterized `Altair` client) share a module-scoped per-origin `Queue` (`src/queue/index.coffee`, maintaining explicit `writes` and `reads` FIFO queues per origin) so mutations and subsequent reads remain causally consistent without requiring an application-layer cache:

1. **Polymorphic Handles, Generator Laziness, & Cancellation Safety**: Request registration (`handle = Queue.begin(specifier)`) occurs on the first statement inside the asynchronous generator body—so an unstarted generator (`HTTP.put(...)` without `.next()`) allocates zero queue entries—and the entire generator is wrapped in `try ... finally` so early `iterator.return()` cancellation or pre-dispatch errors always splice pending writes or reads out of `writes` / `reads` via `handle.release()`.
2. **Cache Preparation (`preparing` & Deferred Origin Resolution)**: On entry, writes (`post`, `put`, `delete`, `patch`) synchronously pre-extract a preliminary RFC 6454 origin from `specifier.origin`, `specifier.resource?.origin`, or `specifier.url`. If the origin will only be resolved asynchronously inside `Request.Builder` (`preliminaryOrigin == undefined`), the handle registers in a global `unresolvedPreparing` set so concurrent reads (`handle.beforeCache(request)`) wait the `< 1ms` needed to reveal the write's target origin and complete `cache.writethru(request)`.
3. **Single `pump` Scheduler (`writes` $\to$ `reads`)**: Inside the network dispatch loop, both writes and `cache-miss` reads simply await `handle.turn()` before `Metal.run(request)`. While `writes` is non-empty, `pump` dispatches `writes` serially in strict initiation-FIFO order (`1` active write per origin), while `cache-miss` reads enqueue onto `reads` (`cache-hit` reads return immediately without entering `reads`). As soon as `writes` becomes empty, `pump` drains `reads` in FIFO order, launching all queued reads concurrently in parallel; cross-origin traffic is completely isolated.
4. **Resilience Suspension & Chained-Write Handoff Window**: Active writes retain their head-of-queue turn across transient `429`, `503`, and `504` HTTP retries, but **suspend** from `writes` (`handle.suspend()`) before yielding `401` `authenticate` challenges or sleeping offline backoff (immediately advancing queued writes or draining `reads` so authentication flows and public reads on the same origin never deadlock) and re-enqueue on `handle.resume()`. When a write's final non-retried network response arrives (`handle.complete()`), Altair advances the next write in `writes` immediately while keeping a brief microtask handoff window active before draining `reads`—ensuring chained mutations initiated inside `.when("created")` or `.when("success")` enter `writes` ahead of queued reads.

### Offline Detection and Exponential Backoff

Altair is designed to be resilient against intermittent network degradation, such as transitioning between cellular networks or dropping offline entirely.

Altair continuously monitors `globalThis.navigator.onLine` (detailed in [Navigator.onLine](https://developer.mozilla.org/en-US/docs/Web/API/Navigator/onLine)) to detect network availability. When a request fails due to the browser being offline, Altair prevents immediate failure. Instead, it suspends any active write-queue slot and enters a non-blocking retry loop governed by an [exponential backoff](https://en.wikipedia.org/wiki/Exponential_backoff) strategy. It yields `retry` events, waiting between attempts until the network connection is restored, at which point the write re-acquires a FIFO queue slot and the request is re-dispatched.

### Collaborative, Reactive Authentication Protocol

Altair utilizes a collaborative protocol to handle authentication challenges, avoiding direct management of cryptographic tokens or sensitive authentication credentials.

When Altair receives a [`401 Unauthorized`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/401) response, it surfaces an `unauthorized` event followed by an `authenticate` event. The `authenticate` event contains a `challenges` property, representing the parsed authentication schemes from the server's [`WWW-Authenticate`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/WWW-Authenticate) header.

The consumer intercepts this event, updating the `@dashkite/registry` with appropriate credentials or authorizers. The consumer then resumes the generator by passing `true`. Altair re-enqueues the request if it is a write and dynamically rebuilds the request, relying on the Sublime interface to locate the matching authorizer in the registry and inject the newly acquired headers into the retry attempt.
