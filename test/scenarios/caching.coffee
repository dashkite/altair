import assert from "@dashkite/assert"
import { sleep } from "@dashkite/joy/time"
import { collect, start } from "@dashkite/river"
import { Address, HTTP, subtest, advance } from "./helpers"


export default ({ origin }) -> [

  subtest "write-through hit", ->

    id = Address.make()
    
    pending = start HTTP.put {
      origin
      target: "/delay/200/#{ id }"
      content: { id }
    }

    # wait for writethru
    await sleep 50

    # GET should hit cache
    events = HTTP.get {
      origin
      target: "/delay/200/#{ id }"
    }

    { value: { response }} = await advance events, "cache-hit"
    assert.equal id, response.content.id

    # cache-hit is followed by the response description and success
    await advance events, [ "ok", "success", "done" ]

    # allow the original PUT to finish
    await pending
    
    # Subsequent GET should NOT hit cache (cleared)
    events = HTTP.get {
      origin
      target: "/delay/200/#{ id }"
    }
    await advance events, "cache-miss"
    await start events

  subtest "delete clears cache", ->

    id = Address.make()
    
    # 1. Prime the cache with a PUT
    await start HTTP.put {
      origin
      target: "/delay/0/#{ id }"
      content: { id }
    }

    # 2. Start a slow DELETE
    pending = start HTTP.delete {
      origin
      target: "/delay/200/#{ id }"
    }

    # wait for writethru (which should delete the entry)
    await sleep 50

    # 3. GET should NOT hit cache
    events = HTTP.get {
      origin
      target: "/delay/200/#{ id }"
    }

    await advance events, "cache-miss"

    # finish the GET and the pending DELETE
    Promise.all [
      start events
      pending
    ]

  subtest "data recovery on failure", ->
    id = Address.make()
    content = { id, data: "important" }

    # 1. Failing PUT (500)
    events = HTTP.put {
      origin
      target: "/status/500/#{ id }"
      content: content
    }

    # Cache miss
    await advance events, "cache-miss"

    # We might get retries depending on configuration, 
    # so we loop until we get 'failure'
    loop
      { done, value } = await advance events, throw: false
      assert !done
      if value.name == "failure"
        assert.equal "response", value.scope
        # Verify content is still available for recovery
        assert.deepEqual content, value.request.content
        break
      
    await advance events, "done"

  subtest "write-through hit with vendor media type", ->

    id = Address.make()
    vendorType = "application/vnd.dashkite.com.post+json;charset=utf8;version=1.0.0"

    pending = collect HTTP.put {
      origin
      target: "/posts/delay/300/#{ id }"
      headers:
        accept: vendorType
        "content-type": vendorType
      content: { id, title: "Edited" }
    }

    await sleep 100

    events = HTTP.get {
      origin
      target: "/posts/delay/300/#{ id }"
      headers:
        accept: vendorType
    }

    { value: { response }} = await advance events, "cache-hit"
    assert.equal id, response.content.id
    assert.equal "Edited", response.content.title
    assert.equal "application/vnd.dashkite.com.post+json; charset=utf8; version=1.0.0",
      ( response.headers.get "content-type" ).format()

    await advance events, [ "ok", "success", "done" ]

    putEvents = await pending
    assert.deepEqual [ "cache-miss", "ok", "success" ], putEvents.map ({ name }) -> name
    putResponse = putEvents.find(({ name }) -> name == "ok")?.response
    assert.equal 200, putResponse.status
    assert.equal "Edited", putResponse.content.title
    assert.equal 1, putResponse.content.putCount

    events = HTTP.get {
      origin
      target: "/posts/delay/300/#{ id }"
      headers:
        accept: vendorType
    }
    await advance events, "cache-miss"
    { value: { response: getResponse }} = await advance events, "ok"
    await advance events, [ "success", "done" ]
    assert.equal 200, getResponse.status
    assert.equal "Edited", getResponse.content.title
    assert.equal 1, getResponse.content.putCount

  subtest "write-through with sky-sublime vendor media type", ->

    id = Address.make()

    putEvents = await collect HTTP.put {
      resource:
        origin: origin
        name: "post"
        bindings:
          post: id
      content: { id, title: "Sky Edited" }
    }

    assert.deepEqual [ "cache-miss", "ok", "success" ], putEvents.map ({ name }) -> name
    putResponse = putEvents.find(({ name }) -> name == "ok")?.response
    assert.equal 200, putResponse.status
    assert.equal id, putResponse.content.id
    assert.equal "Sky Edited", putResponse.content.title
    assert.equal 1, putResponse.content.putCount

    getEvents = await collect HTTP.get {
      resource:
        origin: origin
        name: "post"
        bindings:
          post: id
    }

    assert.deepEqual [ "cache-miss", "ok", "success" ], getEvents.map ({ name }) -> name
    getResponse = getEvents.find(({ name }) -> name == "ok")?.response
    assert.equal 200, getResponse.status
    assert.equal "Sky Edited", getResponse.content.title
    assert.equal 1, getResponse.content.putCount

  subtest "write-through with comma-separated accept", ->

    id = Address.make()
    putEvents = await collect HTTP.put {
      origin
      target: "/vendor/#{ id }"
      headers:
        accept: "application/vnd.dashkite.com.post+json;charset=utf8;version=1.0.0;q=0.9, application/json;q=0.8"
      content: { id, title: "Multi Accept" }
    }
    assert.deepEqual [ "cache-miss", "ok", "success" ], putEvents.map ({ name }) -> name
    putResponse = putEvents.find(({ name }) -> name == "ok")?.response
    assert putResponse.status == 200, "multi-accept status: #{ putResponse.status }"
    assert putResponse.content.title == "Multi Accept", "multi-accept title: #{ putResponse.content.title }"
    assert putResponse.content.putCount == 1, "multi-accept putCount: #{ putResponse.content.putCount }"

  subtest "write-through with accept fallback", ->

    id2 = Address.make()
    pending = collect HTTP.put {
      origin
      target: "/vendor/delay/300/#{ id2 }"
      headers:
        accept: "application/vnd.dashkite.com.post+json;charset=utf8;version=1.0.0;q=0.9"
      content: { id: id2, title: "Accept Fallback" }
    }

    await sleep 100

    events = HTTP.get {
      origin
      target: "/vendor/delay/300/#{ id2 }"
      headers:
        accept: "application/vnd.dashkite.com.post+json;charset=utf8;version=1.0.0"
    }
    { value: { name: firstEvent, response }} = await events.next()
    assert firstEvent == "cache-hit", "expected cache-hit, got #{ firstEvent }"
    assert response.content.title == "Accept Fallback", "expected title, got #{ response.content?.title }"
    actualType = ( response.headers.get "content-type" ).format()
    assert actualType == "application/vnd.dashkite.com.post+json; charset=utf8; version=1.0.0",
      "unexpected content-type: #{ actualType }"
    await advance events, [ "ok", "success", "done" ]

    fallbackEvents = await pending
    assert.deepEqual [ "cache-miss", "ok", "success" ], fallbackEvents.map ({ name }) -> name
    fallbackPut = fallbackEvents.find(({ name }) -> name == "ok")?.response
    assert fallbackPut.status == 200, "fallback status: #{ fallbackPut.status }"
    assert fallbackPut.content.putCount == 1, "fallback putCount: #{ fallbackPut.content.putCount }"

  subtest "write-through with wildcard accept preserves application/json", ->

    id = Address.make()
    pending = collect HTTP.put {
      origin
      target: "/vendor/delay/300/#{ id }"
      headers:
        accept: "*/*"
      content: { id, title: "Wildcard" }
    }

    await sleep 100

    events = HTTP.get {
      origin
      target: "/vendor/delay/300/#{ id }"
      headers:
        accept: "application/json"
    }
    { value: { response }} = await advance events, "cache-hit"
    assert.equal "Wildcard", response.content.title
    assert.equal "application/json",
      ( response.headers.get "content-type" ).format()
    await advance events, [ "ok", "success", "done" ]

    putEvents = await pending
    assert.deepEqual [ "cache-miss", "ok", "success" ], putEvents.map ({ name }) -> name
    putResponse = putEvents.find(({ name }) -> name == "ok")?.response
    assert.equal 200, putResponse.status
    assert.equal 1, putResponse.content.putCount

  subtest "bodyless put with vendor accept succeeds", ->

    id = Address.make()
    putEvents = await collect HTTP.put {
      origin
      target: "/vendor/#{ id }"
      headers:
        accept: "application/vnd.dashkite.com.post+json;charset=utf8;version=1.0.0"
    }
    assert.deepEqual [ "cache-miss", "ok", "success" ], putEvents.map ({ name }) -> name
    putResponse = putEvents.find(({ name }) -> name == "ok")?.response
    assert.equal 200, putResponse.status
    assert.equal 1, putResponse.content.putCount

]
