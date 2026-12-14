import assert from "@dashkite/assert"
import { sleep } from "@dashkite/joy/time"
import { collect, start } from "@dashkite/river"
import EventCoroutine from "@dashkite/reactive/event-coroutine"
import Registry from "@dashkite/registry"
import Sierra from "@dashkite/sierra"
import Sublime from "@dashkite/sublime"
import Altair, { WriteQueue } from "@dashkite/altair"
import { Address, HTTP, subtest, advance } from "./helpers"

export default ({ origin, queueOrigin, otherOrigin }) ->

  queueOrigin ?= origin
  otherOrigin ?= origin

  # Separate Altair instance (mirroring Broadway + query-parameterized Altair
  # clients in the same runtime) to verify module-shared WriteQueue & cache.
  secondaryHTTP = Altair
    .make()
    .use Sublime.make()

  writeToken = undefined

  authorizers =
    if Registry.hasValue "authorizers"
      Registry.sync.get "authorizers"
    else
      Registry.set "authorizers", Sierra.make()

  authorizers.add "writetoken",
    matches: -> writeToken?
    get: ->
      if writeToken?
        scheme: "writetoken"
        token: writeToken

  # Custom protocol wrapper where `origin` is omitted from the initial specifier
  # (`preliminaryOrigin == undefined`) and resolved asynchronously inside
  # `Request.Builder.make(specifier).get()`, exercising `unresolvedPreparing`.
  baseSublime = Sublime.make()

  class DeferredRequestBuilder extends baseSublime.Request.Builder
    @make: ( specifier ) ->
      { deferredUrl, rest... } = specifier
      effective =
        if deferredUrl?
          { rest..., url: deferredUrl }
        else
          rest
      instance = super.make effective
      instance._deferMs = if deferredUrl? then 15 else 0
      instance

    get: ->
      await sleep @_deferMs if @_deferMs > 0
      super.get()

  deferredHTTP = Altair
    .make()
    .use
      Response: baseSublime.Response
      Request:
        Value: baseSublime.Request.Value
        Builder: DeferredRequestBuilder

  # Serialize individual subtests on `queueOrigin` so each scenario observes
  # deterministic arrival/completion logs without cross-subtest contention,
  # while keeping the scenario group in `parallel` so it runs in both Node
  # and Chromium Mimic.
  chain = Promise.resolve()
  step = ( description, action ) ->
    subtest description, ->
      next = chain.then action
      chain = next.catch -> undefined
      next

  [

    step "in-flight put + immediate get to same URL yields instant cache-hit", ->

      assert.equal Altair.queue, WriteQueue

      box = Address.make()
      id = Address.make()
      target = "/queue/boxes/#{ box }/items/#{ id }"
      query = delay: "250"

      putPending = collect HTTP.put
        origin: queueOrigin
        target: target
        query: query
        content: { id, title: "Optimistic Edit" }

      # Immediate GET on the exact same URL (zero sleep) must await only
      # Phase 1 `preparing` (< 1ms) and hit the synthetic write-through entry
      # without waiting for the 250ms network PUT to finish.
      startedAt = Date.now()
      getEvents = HTTP.get
        origin: queueOrigin
        target: target
        query: query

      { value: { response } } = await advance getEvents, "cache-hit"
      elapsed = Date.now() - startedAt
      assert elapsed < 180, "expected immediate cache-hit (< 180ms), took #{ elapsed }ms"
      assert.equal id, response.content.id
      assert.equal "Optimistic Edit", response.content.title
      await advance getEvents, [ "ok", "success", "done" ]

      # A second Altair client reading the same URL while PUT is still in flight
      # also hits the shared synthetic cache immediately.
      secondGet = secondaryHTTP.get
        origin: queueOrigin
        target: target
        query: query

      { value: { response: secondResponse } } = await advance secondGet, "cache-hit"
      assert.equal "Optimistic Edit", secondResponse.content.title
      await advance secondGet, [ "ok", "success", "done" ]

      putEvents = await putPending
      assert.deepEqual [ "cache-miss", "ok", "success" ],
        putEvents.map ({ name }) -> name

      # After PUT settles, the temporary synthetic entry is removed and the
      # server collection log confirms zero network GETs hit the item endpoint.
      collectionEvents = await collect HTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/items"

      collection = collectionEvents.find(({ name }) -> name == "ok")?.response?.content
      assert.deepEqual [ "put:start", "put:end", "get:collection" ], collection.log
      assert.equal 1, collection.items.length
      assert.equal "Optimistic Edit", collection.items[ 0 ].title

    step "in-flight delete and post hold same-origin collection get until settled", ->

      # Part A: In-flight DELETE + immediate GET to collection URL across two Altair clients
      boxDelete = Address.make()
      id = Address.make()

      await collect HTTP.put
        origin: queueOrigin
        target: "/queue/boxes/#{ boxDelete }/items/#{ id }"
        content: { id, title: "Soon Removed" }

      deletePending = collect HTTP.delete
        origin: queueOrigin
        target: "/queue/boxes/#{ boxDelete }/items/#{ id }"
        query: { delay: "180" }

      missStart = Date.now()
      getAfterDelete = secondaryHTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ boxDelete }/items"

      # `cache-miss` must yield immediately without waiting for DELETE's 180ms round-trip
      await advance getAfterDelete, "cache-miss"
      missElapsed = Date.now() - missStart
      assert missElapsed < 120, "expected immediate cache-miss (< 120ms), took #{ missElapsed }ms"

      [ { value: { response: afterDeleteResponse } } ] = await Promise.all [
        advance getAfterDelete, "ok"
        deletePending
      ]
      await advance getAfterDelete, [ "success", "done" ]

      assert.deepEqual [], afterDeleteResponse.content.items
      assert.deepEqual [
        "put:start"
        "put:end"
        "delete:start"
        "delete:end"
        "get:collection"
      ], afterDeleteResponse.content.log

      # Part B: In-flight POST + immediate GET to collection URL sees post-write state
      boxPost = Address.make()
      createdId = Address.make()

      postPending = collect HTTP.post
        origin: queueOrigin
        target: "/queue/boxes/#{ boxPost }/items"
        query: { delay: "160" }
        content: { id: createdId, title: "Freshly Minted" }

      postMissStart = Date.now()
      getAfterPost = secondaryHTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ boxPost }/items"

      await advance getAfterPost, "cache-miss"
      assert ( Date.now() - postMissStart ) < 120

      [ { value: { response: afterPostResponse } } ] = await Promise.all [
        advance getAfterPost, "ok"
        postPending
      ]
      await advance getAfterPost, [ "success", "done" ]

      assert.equal 1, afterPostResponse.content.items.length
      assert.equal "Freshly Minted", afterPostResponse.content.items[ 0 ].title
      assert.deepEqual [
        "post:start"
        "post:end"
        "get:collection"
      ], afterPostResponse.content.log

    step "strict FIFO write ordering across concurrent writes", ->

      # Case A: Slow POST (150ms) followed immediately by fast PUT (10ms)
      boxA = Address.make()
      idA = Address.make()

      slowPost = collect HTTP.post
        origin: queueOrigin
        target: "/queue/boxes/#{ boxA }/items"
        query: { delay: "150" }
        content: { id: idA, title: "Initial Post" }

      fastPut = collect secondaryHTTP.put
        origin: queueOrigin
        target: "/queue/boxes/#{ boxA }/items/#{ idA }"
        query: { delay: "10" }
        content: { id: idA, title: "Second Put" }

      await Promise.all [ slowPost, fastPut ]

      checkA = await collect HTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ boxA }/items"

      stateA = checkA.find(({ name }) -> name == "ok")?.response?.content
      assert.deepEqual [
        "post:start"
        "post:end"
        "put:start"
        "put:end"
        "get:collection"
      ], stateA.log
      assert.equal "Second Put", stateA.items[ 0 ].title

      # Case B: Slow PUT (120ms, async writethru) followed immediately by fast POST (10ms)
      boxB = Address.make()
      idB1 = Address.make()
      idB2 = Address.make()

      slowPut = collect HTTP.put
        origin: queueOrigin
        target: "/queue/boxes/#{ boxB }/items/#{ idB1 }"
        query: { delay: "120" }
        content: { id: idB1, title: "First Put" }

      fastPost = collect secondaryHTTP.post
        origin: queueOrigin
        target: "/queue/boxes/#{ boxB }/items"
        query: { delay: "10" }
        content: { id: idB2, title: "Second Post" }

      await Promise.all [ slowPut, fastPost ]

      checkB = await collect HTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ boxB }/items"

      stateB = checkB.find(({ name }) -> name == "ok")?.response?.content
      assert.deepEqual [
        "put:start"
        "put:end"
        "post:start"
        "post:end"
        "get:collection"
      ], stateB.log

    step "chained write inside created and success handlers holds waiting get", ->

      # Case A: Follow-up PUT initiated and fire-and-forget queued inside `.when("created")`
      boxCreated = Address.make()
      chainedPutCreated = undefined

      postCreatedFlow = EventCoroutine
        .make HTTP.post
          origin: queueOrigin
          target: "/queue/boxes/#{ boxCreated }/items"
          query: { delay: "100" }
          content: { title: "Draft Post" }
        .when "created", ({ response }) ->
          mintedId = response.content.id
          chainedPutCreated = collect secondaryHTTP.put
            origin: queueOrigin
            target: "/queue/boxes/#{ boxCreated }/items/#{ mintedId }"
            query: { delay: "60" }
            content:
              id: mintedId
              title: "Draft Post"
              author: "Ada Lovelace"
          return
        .start()

      waitingGetCreated = collect secondaryHTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ boxCreated }/items"

      [ _, getCreatedEvents ] = await Promise.all [
        postCreatedFlow
        waitingGetCreated
      ]
      await chainedPutCreated

      createdPayload = getCreatedEvents.find(({ name }) -> name == "ok")?.response?.content
      assert.equal 1, createdPayload.items.length
      assert.equal "Ada Lovelace", createdPayload.items[ 0 ].author
      assert.deepEqual [
        "post:start"
        "post:end"
        "put:start"
        "put:end"
        "get:collection"
      ], createdPayload.log

      # Case B: Follow-up PUT initiated inside `.when("success")` (including
      # CoffeeScript implicit return returning the PUT promise to EventCoroutine!)
      boxSuccess = Address.make()
      chainedPutSuccess = undefined

      postSuccessFlow = EventCoroutine
        .make HTTP.post
          origin: queueOrigin
          target: "/queue/boxes/#{ boxSuccess }/items"
          query: { delay: "100" }
          content: { title: "Published Post" }
        .when "success", ({ response }) ->
          mintedId = response.content.id
          chainedPutSuccess = collect HTTP.put
            origin: queueOrigin
            target: "/queue/boxes/#{ boxSuccess }/items/#{ mintedId }"
            query: { delay: "60" }
            content:
              id: mintedId
              title: "Published Post"
              author: "Grace Hopper"
        .start()

      waitingGetSuccess = collect secondaryHTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ boxSuccess }/items"

      [ _, getSuccessEvents ] = await Promise.all [
        postSuccessFlow
        waitingGetSuccess
      ]
      await chainedPutSuccess

      successPayload = getSuccessEvents.find(({ name }) -> name == "ok")?.response?.content
      assert.equal 1, successPayload.items.length
      assert.equal "Grace Hopper", successPayload.items[ 0 ].author
      assert.deepEqual [
        "post:start"
        "post:end"
        "put:start"
        "put:end"
        "get:collection"
      ], successPayload.log

    step "401 authenticate suspends write without blocking concurrent same-origin reads or writes", ->

      writeToken = undefined
      box = Address.make()
      protectedId = Address.make()
      publicId = Address.make()

      protectedWrite = HTTP.put
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/protected/#{ protectedId }"
        authorization: [ { challenge: { scheme: "writetoken" } } ]
        content: { id: protectedId, title: "Authorized Update" }

      await advance protectedWrite, [ "cache-miss", "unauthorized", "authenticate" ]

      # While `protectedWrite` is paused at `yield "authenticate"`, neither a
      # `cache-miss` GET nor another write on `queueOrigin` may block.
      concurrentGet = await collect secondaryHTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/items"

      initialSnapshot = concurrentGet.find(({ name }) -> name == "ok")?.response?.content
      assert.deepEqual [ "protected:401", "get:collection" ], initialSnapshot.log

      concurrentPost = await collect secondaryHTTP.post
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/items"
        query: { delay: "10" }
        content: { id: publicId, title: "Concurrent Public Write" }

      assert.deepEqual [ "cache-miss", "created", "success" ],
        concurrentPost.map ({ name }) -> name

      # Supply credentials and resume `protectedWrite` cleanly through the queue
      writeToken = "queue-secret"
      await advance protectedWrite, name: "retry", next: true
      { value: { response: protectedResponse } } = await advance protectedWrite, "ok"
      assert.equal 200, protectedResponse.status
      assert.equal "Authorized Update", protectedResponse.content.title
      await advance protectedWrite, [ "success", "done" ]

      finalGet = await collect HTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/items"

      finalSnapshot = finalGet.find(({ name }) -> name == "ok")?.response?.content
      assert.equal 2, finalSnapshot.items.length
      assert.deepEqual [
        "protected:401"
        "get:collection"
        "post:start"
        "post:end"
        "protected:ok"
        "get:collection"
      ], finalSnapshot.log

    step "transient 503 retry retains queue head and cancelled or unstarted writes never leak", ->

      box = Address.make()
      flakeyId = Address.make()

      # Unstarted write generator must allocate zero queue handles
      _unstarted = HTTP.put
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/items/unstarted"
        content: { id: "unstarted" }

      # Started write generator cancelled via `.return()` must release its slot
      cancelled = HTTP.delete
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/items/cancelled"
        query: { delay: "200" }

      await advance cancelled, "cache-miss"
      await cancelled.return()

      # Transient 503 write retains queue head across retry so concurrent GET waits
      flakeyPost = collect HTTP.post
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/flakey-items"
        query: { delay: "20" }
        content: { id: flakeyId, title: "Recovered After 503" }

      waitingGet = collect secondaryHTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ box }/items"

      [ postEvents, getEvents ] = await Promise.all [
        flakeyPost
        waitingGet
      ]

      assert.deepEqual [ "cache-miss", "retry", "created", "success" ],
        postEvents.map ({ name }) -> name

      snapshot = getEvents.find(({ name }) -> name == "ok")?.response?.content
      assert.equal 1, snapshot.items.length
      assert.equal "Recovered After 503", snapshot.items[ 0 ].title
      assert.deepEqual [
        "post:503"
        "post:201"
        "get:collection"
      ], snapshot.log

    step "cross-origin isolation, parallel same-origin reads, and deferred origin resolution", ->

      boxA = Address.make()
      boxB = Address.make()
      idB = Address.make()

      # 1. Slow 260ms write on `queueOrigin` must never delay `otherOrigin`
      slowOriginAWrite = collect HTTP.post
        origin: queueOrigin
        target: "/queue/boxes/#{ boxA }/items"
        query: { delay: "260" }
        content: { title: "Slow Origin A" }

      otherStart = Date.now()
      [ otherWriteEvents, otherGetEvents ] = await Promise.all [
        collect HTTP.put
          origin: otherOrigin
          target: "/queue/boxes/#{ boxB }/items/#{ idB }"
          content: { id: idB, title: "Fast Origin B" }
        collect secondaryHTTP.get
          origin: otherOrigin
          target: "/queue/boxes/#{ boxB }/items"
      ]
      otherElapsed = Date.now() - otherStart

      assert otherElapsed < 160,
        "expected cross-origin requests to finish without waiting on originA (< 160ms), took #{ otherElapsed }ms"
      assert.equal "ok", otherWriteEvents[ 1 ]?.name
      assert.equal "ok", otherGetEvents[ 1 ]?.name

      await slowOriginAWrite

      # 2. Multiple concurrent GETs on the same origin execute in parallel
      parallelReadStart = Date.now()
      readResults = await Promise.all [
        collect HTTP.get { origin: queueOrigin, target: "/queue/delay-get/110/r1" }
        collect HTTP.get { origin: queueOrigin, target: "/queue/delay-get/110/r2" }
        collect secondaryHTTP.get { origin: queueOrigin, target: "/queue/delay-get/110/r3" }
      ]
      parallelReadElapsed = Date.now() - parallelReadStart

      assert.equal 3, readResults.length
      assert parallelReadElapsed < 280,
        "expected 3x110ms parallel GETs to complete concurrently (< 280ms), took #{ parallelReadElapsed }ms"

      # 3. Deferred origin (`preliminaryOrigin == undefined`) protects concurrent reads
      boxDeferred = Address.make()
      idDeferred = Address.make()
      deferredUrl = "#{ queueOrigin }/queue/boxes/#{ boxDeferred }/items/#{ idDeferred }?delay=140"

      deferredWrite = collect deferredHTTP.put
        deferredUrl: deferredUrl
        content: { id: idDeferred, title: "Resolved Asynchronously" }

      # Started at t = 0ms while `deferredWrite` is still in `unresolvedPreparing`
      sameUrlGet = HTTP.get
        url: deferredUrl

      collectionGet = secondaryHTTP.get
        origin: queueOrigin
        target: "/queue/boxes/#{ boxDeferred }/items"

      { value: { response: hitResponse } } = await advance sameUrlGet, "cache-hit"
      assert.equal "Resolved Asynchronously", hitResponse.content.title
      await advance sameUrlGet, [ "ok", "success", "done" ]

      [ _, collectionEvents ] = await Promise.all [
        deferredWrite
        collect collectionGet
      ]

      deferredSnapshot = collectionEvents.find(({ name }) -> name == "ok")?.response?.content
      assert.equal 1, deferredSnapshot.items.length
      assert.equal "Resolved Asynchronously", deferredSnapshot.items[ 0 ].title
      assert.deepEqual [
        "put:start"
        "put:end"
        "get:collection"
      ], deferredSnapshot.log

  ]
