import express from "express"
import cors from "cors"
import { sleep } from "@dashkite/joy/time"

api = express()

api.use cors
  origin: true
  methods: [ "GET", "PUT", "POST", "DELETE", "PATCH", "HEAD", "OPTIONS" ]
  allowedHeaders: [ "authorization", "content-type", "accept" ]
  exposedHeaders: [ "location", "www-authenticate", "retry-after" ]

vendorType = "application/vnd.dashkite.com.post+json;charset=utf8;version=1.0.0"
posts = new Map
vendors = new Map
queueBoxes = new Map

getQueueBox = ( boxId ) ->
  box = queueBoxes.get boxId
  unless box?
    box =
      items: new Map
      log: []
      flakeyCounts: new Map
    queueBoxes.set boxId, box
  box

api
  .use express.json()
  .use express.raw type: "application/*+json"
  .use express.text()
  .use ( request, _response, next ) ->
    if Buffer.isBuffer request.body
      request.body = JSON.parse request.body.toString "utf8"
    next()

  .get "/", ( request, response ) ->
    response.status( 200 ).json
      name: "altair-test"
      resources:
        "sky-authorization":
          template: "/sky-authorization"
          methods:
            get:
              request:
                authorization: [ "rune" ]
              response:
                "content-type": [ "application/json" ]
                status: [ 200 ]
        "post":
          template: "/posts/{post}"
          methods:
            get:
              response:
                "content-type": [ vendorType ]
                status: [ 200 ]
            put:
              request:
                "content-type": [ vendorType ]
              response:
                "content-type": [ vendorType ]
                status: [ 200 ]

  .get "/status/:code/:id", ( request, response ) ->
    { id } = request.params
    response.status( parseInt request.params.code ).json { id }

  .get "/status/:code", ( request, response ) ->
    response.status( parseInt request.params.code ).send()

  .put "/status/:code/:id", ( request, response ) ->
    { id } = request.params
    response.status( parseInt request.params.code ).json { id }

  .put "/status/:code", ( request, response ) ->
    response.status( parseInt request.params.code ).send()

  .post "/status/:code", ( request, response ) ->
    if request.params.code == "201"
      response.set "location", "/status/200/9999"
    response.status( parseInt request.params.code ).send()

  .patch "/status/:code", ( request, response ) ->
    response.status( parseInt request.params.code ).send()

  .head "/status/:code", ( request, response ) ->
    response.status( parseInt request.params.code ).send()

  .options "/status/:code", ( request, response ) ->
    response.status( 204 ).send()

  .delete "/status/:code", ( request, response ) ->
    response.status( parseInt request.params.code ).send()

  .get "/always-unauthorized", ( request, response ) ->
    response.set "www-authenticate", "Bearer"
    response.status( 401 ).send()

  .get "/json", ( request, response ) ->
    response.status( 200 ).json { greeting: { from: "Yours Truly" } }

  .get "/authorization", ( request, response ) ->
    if request.headers.authorization == "bearer secret"
      response.status( 200 ).json { message: "success" }
    else
      response.set "www-authenticate", "Bearer"
      response.status( 401 ).send()

  .get "/sky-authorization", ( request, response ) ->
    if request.headers.authorization == "rune secret-rune"
      response.status( 200 ).json { message: "sky-success" }
    else
      response.set "www-authenticate", 'rune realm="altair"'
      response.status( 401 ).send()

  .get "/too-many-requests/:id", do ( counts = {}) -> 
    ( request, response ) ->
      { id } = request.params
      counts[ id ] ?= 0
      if (( counts[ id ] % 2 ) == 0 )
        response.status( 429 ).send()
      else
        response.status( 200 ).json { message: "success", id }
      counts[ id ]++

  .get "/gateway-timeout/:id", do ( counts = {}) -> 
    ( request, response ) ->
      { id } = request.params
      counts[ id ] ?= 0
      if (( counts[ id ] % 2 ) == 0 )
        response.status( 504 ).send()
      else
        response.status( 200 ).json { message: "success", id }
      counts[ id ]++

  .get "/flakey/:id", do ( counts = {}) -> 
    ( request, response ) ->
      { id } = request.params
      counts[ id ] ?= 0
      if counts[ id ]++ % 2 == 0
        response.status( 503 ).send()
      else
        response.status( 200 ).json { message: "success", id }

  .get "/waking-up/:id", do ( counts = {}) ->
    ( request, response ) ->
      { id } = request.params
      counts[ id ] ?= 0
      if counts[ id ]++ % 2 == 0
        response
          .status 503
          .set "retry-after", "0.4"
          .set "cache-control", "no-store"
          .json
            error: "Server is waking up; please retry shortly."
            code: "database-resuming"
      else
        response.status( 200 ).json { message: "awake", id }

  .get "/malformed-json", ( request, response ) ->
    response
      .status 200
      .set "content-type", "application/json"
      .send "{ invalid: json "

  .get "/delay/:ms/:id", ( request, response ) ->
    response
      .status 200
      .json id: request.params.id

  .put "/delay/:ms/:id", ( request, response ) ->
    delay = parseInt request.params.ms
    await sleep delay
    response
      .status 200
      .json id: request.params.id

  .put "/posts/delay/:ms/:id", ( request, response ) ->
    { ms, id } = request.params
    await sleep parseInt ms
    previous = posts.get id
    record = {
      request.body...
      id
      putCount: ( previous?.putCount ? 0 ) + 1
    }
    posts.set id, record
    response
      .status 200
      .set "content-type", vendorType
      .send JSON.stringify record

  .get "/posts/delay/:ms/:id", ( request, response ) ->
    { id } = request.params
    if ( record = posts.get id )?
      response
        .status 200
        .set "content-type", vendorType
        .send JSON.stringify record
    else
      response.status( 404 ).send()

  .put "/posts/:id", ( request, response ) ->
    { id } = request.params
    previous = posts.get id
    record = {
      request.body...
      id
      putCount: ( previous?.putCount ? 0 ) + 1
    }
    posts.set id, record
    response
      .status 200
      .set "content-type", vendorType
      .send JSON.stringify record

  .get "/posts/:id", ( request, response ) ->
    { id } = request.params
    if ( record = posts.get id )?
      response
        .status 200
        .set "content-type", vendorType
        .send JSON.stringify record
    else
      response.status( 404 ).send()

  .put "/vendor/delay/:ms/:id", ( request, response ) ->
    { ms, id } = request.params
    await sleep parseInt ms
    previous = vendors.get id
    record = {
      request.body...
      id
      putCount: ( previous?.putCount ? 0 ) + 1
    }
    vendors.set id, record
    accept = request.headers.accept ? ""
    responseType =
      if accept.includes "application/vnd.dashkite.com.post+json"
        vendorType
      else
        "application/json"
    response
      .status 200
      .set "content-type", responseType
      .send JSON.stringify record

  .get "/vendor/delay/:ms/:id", ( request, response ) ->
    { id } = request.params
    if ( record = vendors.get id )?
      accept = request.headers.accept ? ""
      responseType =
        if accept.includes "application/vnd.dashkite.com.post+json"
          vendorType
        else
          "application/json"
      response
        .status 200
        .set "content-type", responseType
        .send JSON.stringify record
    else
      response.status( 404 ).send()

  .put "/vendor/:id", ( request, response ) ->
    { id } = request.params
    previous = vendors.get id
    record = {
      request.body...
      id
      putCount: ( previous?.putCount ? 0 ) + 1
    }
    vendors.set id, record
    accept = request.headers.accept ? ""
    responseType =
      if accept.includes "application/vnd.dashkite.com.post+json"
        vendorType
      else
        "application/json"
    response
      .status 200
      .set "content-type", responseType
      .send JSON.stringify record

  .get "/vendor/:id", ( request, response ) ->
    { id } = request.params
    if ( record = vendors.get id )?
      accept = request.headers.accept ? ""
      responseType =
        if accept.includes "application/vnd.dashkite.com.post+json"
          vendorType
        else
          "application/json"
      response
        .status 200
        .set "content-type", responseType
        .send JSON.stringify record
    else
      response.status( 404 ).send()

  .get "/queue/boxes/:box/items", ( request, response ) ->
    box = getQueueBox request.params.box
    box.log.push "get:collection"
    response
      .status 200
      .json
        items: Array.from box.items.values()
        log: [ box.log... ]

  .get "/queue/boxes/:box/items/:id", ( request, response ) ->
    box = getQueueBox request.params.box
    { id } = request.params
    box.log.push "get:#{ id }"
    if ( record = box.items.get id )?
      response
        .status 200
        .json record
    else
      response.status( 404 ).send()

  .post "/queue/boxes/:box/items", ( request, response ) ->
    box = getQueueBox request.params.box
    delay = parseInt ( request.query.delay ? "0" )
    id = request.body?.id ? "item-#{ box.items.size + 1 }"
    box.log.push "post:start"
    await sleep delay if delay > 0
    record = { request.body..., id }
    box.items.set id, record
    box.log.push "post:end"
    response
      .status 201
      .set "location", "/queue/boxes/#{ request.params.box }/items/#{ id }"
      .json record

  .put "/queue/boxes/:box/items/:id", ( request, response ) ->
    box = getQueueBox request.params.box
    { id } = request.params
    delay = parseInt ( request.query.delay ? "0" )
    box.log.push "put:start"
    await sleep delay if delay > 0
    previous = box.items.get( id ) ? {}
    record = { previous..., request.body..., id }
    box.items.set id, record
    box.log.push "put:end"
    response
      .status 200
      .json record

  .delete "/queue/boxes/:box/items/:id", ( request, response ) ->
    box = getQueueBox request.params.box
    { id } = request.params
    delay = parseInt ( request.query.delay ? "0" )
    box.log.push "delete:start"
    await sleep delay if delay > 0
    box.items.delete id
    box.log.push "delete:end"
    response.status( 204 ).send()

  .put "/queue/boxes/:box/protected/:id", ( request, response ) ->
    box = getQueueBox request.params.box
    { id } = request.params
    if request.headers.authorization == "writetoken queue-secret"
      box.log.push "protected:ok"
      record = { request.body..., id }
      box.items.set id, record
      response
        .status 200
        .json record
    else
      box.log.push "protected:401"
      response
        .status 401
        .set "www-authenticate", 'writetoken realm="queue"'
        .send()

  .post "/queue/boxes/:box/flakey-items", ( request, response ) ->
    box = getQueueBox request.params.box
    delay = parseInt ( request.query.delay ? "0" )
    count = ( box.flakeyCounts.get( "post" ) ? 0 ) + 1
    box.flakeyCounts.set "post", count
    await sleep delay if delay > 0
    if count == 1
      box.log.push "post:503"
      response
        .status 503
        .set "retry-after", "0.05"
        .send()
    else
      id = request.body?.id ? "flakey-1"
      record = { request.body..., id }
      box.items.set id, record
      box.log.push "post:201"
      response
        .status 201
        .set "location", "/queue/boxes/#{ request.params.box }/items/#{ id }"
        .json record

  .get "/queue/delay-get/:ms/:id", ( request, response ) ->
    delay = parseInt request.params.ms
    await sleep delay if delay > 0
    response
      .status 200
      .json id: request.params.id

export default api