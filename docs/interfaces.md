# Altair Interfaces

This document defines the architectural boundaries for `@dashkite/altair`.
For complete signatures, reactor event schemas, and parameter descriptions, read [Reference](reference.md).

## Public Interface

The public interface exposes the reactive HTTP client, the module-shared per-origin write/read coordinator, the optimistic write-through cache factory, and the Node.js Fetch/Cache installer across `@dashkite/altair` and its package subpaths.
Callers at this boundary are untrusted.
Public entry points MUST validate preconditions (or surface normalized [`error`](reference.md#error) and [`failure`](reference.md#failure) reactor events while releasing per-origin queue handles and cleaning up optimistic write-through entries).

`Altair.prototype.use` accepts a protocol provider implementing the external Sublime HTTP protocol (`Request.Builder` and `Response.Builder` compatible with `@dashkite/sublime/convert`), while runtime network calls and cache lookups interact with global `fetch` and `globalThis.caches`.
Values returned by external protocol builders, `fetch`, and `globalThis.caches` are untrusted external outputs normalized at the Sublime conversion and response-classification boundary.

- **Root Package Entrypoint (`@dashkite/altair`, `src/index.coffee`)**:
  - [`Altair`](reference.md#altair) (default export): Reactive HTTP client class exposing static `Altair.queue`, factory [`Altair.make`](reference.md#make), protocol binder [`use`](reference.md#use), and async-generator reactor methods [`get`](reference.md#get), [`put`](reference.md#put), [`post`](reference.md#post), [`delete`](reference.md#delete), [`patch`](reference.md#patch), [`head`](reference.md#head), and [`options`](reference.md#options) yielding [`Reactor Events`](reference.md#reactor-events) ([`cache-hit`](reference.md#cache-hit), [`cache-miss`](reference.md#cache-miss), [`authenticate`](reference.md#authenticate), [`retry`](reference.md#retry), [`error`](reference.md#error), [`success`](reference.md#success), [`failure`](reference.md#failure), and normalized status descriptions).
  - `Queue` (named export): Module-shared per-origin write and read queue coordinator singleton.
- **Per-Origin Queue Subpath (`@dashkite/altair/queue`, `src/queue/index.coffee`)**:
  - `Queue` (default export): Coordinates per-origin FIFO write serialization and concurrent read draining across [`isWrite`](reference.md#iswrite), [`extractOrigin`](reference.md#extractorigin), [`extractRequestOrigin`](reference.md#extractrequestorigin), [`begin`](reference.md#begin), and [`inspect`](reference.md#inspect).
- **Write-Through Cache Subpath (`@dashkite/altair/cache`, `src/cache/index.coffee`)**:
  - `cache` (default export): Factory accepting `{ Request, Response }` from a Sublime protocol provider and returning a `Cache` class (`Cache.make`, `match`, `writethru`, `remove`) backed by `globalThis.caches` with an automatic in-memory fallback store when `globalThis.caches` is unavailable.
- **Undici Installer Subpath (`@dashkite/altair/install`, `src/install.coffee`)**:
  - Side-effect module invoking `install()` from `undici` and binding `globalThis.caches` for Node.js environments.

## Internal Interfaces

Internal interfaces connect internal modules within `src/` that are not exposed as public package subpaths.
Callers at these boundaries are trusted.
Internal module exports assume boundary contracts are satisfied and MUST NOT duplicate defensive runtime guards.

- **Request Reactor Lifecycle Engine (`src/request.coffee`)**:
  - `request` (default export): Higher-order factory consumed by `Altair.prototype.use` (`src/index.coffee`) that binds a Sublime protocol provider, acquires and releases `Queue.begin` handles, coordinates `Cache` write-through updates and cleanup, dispatches Fetch conversions, and drives offline, `401` challenge, and transient HTTP (`429`, `503`, `504`) retry loops.

## Boundary Evolution

Boundaries remain fluid during active development.
Authors MAY shift symbols between public and internal boundaries provided they update the Contract Triad in lockstep:
1. Update Code: Add strict precondition validation when promoting a symbol to the public interface, or remove redundant defensive guards when demoting a symbol to an internal interface.
2. Update Tests: Add or update boundary rejection tests and postcondition assertions in the corresponding test module.
3. Update Documentation: Update both `docs/interfaces.md` and `docs/reference.md`.
