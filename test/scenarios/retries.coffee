import assert from "@dashkite/assert"
import { Address, HTTP, subtest, advance } from "./helpers"

export default ({ origin, otherOrigin }) -> [

  subtest "server error", ->
    events = HTTP.get {
      origin
      target: "/flakey/server-error"
    }
    
    # 0. Cache miss and first retry
    await advance events, [ "cache-miss", "retry" ]
    
    # 2. Second attempt succeeds (200)
    { value: { response }} = await advance events, "ok"
    assert.equal 200, response.status
    
    await advance events, [ "success", "done" ]

  subtest "too many requests (429)", ->
    events = HTTP.get {
      origin
      target: "/too-many-requests/retries"
    }
    
    # 0. Cache miss and first retry
    await advance events, [ "cache-miss", "retry" ]
    
    # 2. Second attempt succeeds (200)
    { value: { response }} = await advance events, "ok"
    assert.equal 200, response.status
    
    await advance events, [ "success", "done" ]

  subtest "gateway timeout (504)", ->
    events = HTTP.get {
      origin
      target: "/gateway-timeout/retries"
    }
    
    # 0. Cache miss and first retry
    await advance events, [ "cache-miss", "retry" ]
    
    # 2. Second attempt succeeds (200)
    { value: { response }} = await advance events, "ok"
    assert.equal 200, response.status
    
    await advance events, [ "success", "done" ]

  subtest "503 Retry-After yields immediate pre-sleep retry with response", ->
    started = Date.now()
    events = HTTP.get {
      origin: otherOrigin ? origin
      target: "/waking-up/#{Address.make()}"
    }
    await advance events, "cache-miss"
    { value: retryEvent } = await advance events, "retry"
    elapsedBeforeRetryEvent = Date.now() - started
    assert.equal 503, retryEvent.response?.status
    assert.equal "0.4", retryEvent.response?.headers?.get "retry-after"
    assert.equal 400, retryEvent.delay
    assert.equal "database-resuming", retryEvent.response?.content?.code
    assert ( elapsedBeforeRetryEvent < 350 )

    { value: { response }} = await advance events, "ok"
    assert.equal 200, response.status
    assert.equal "awake", response.content?.message
    assert (( Date.now() - started ) >= 380 )

    await advance events, [ "success", "done" ]
]
