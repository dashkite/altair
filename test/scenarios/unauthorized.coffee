import assert from "@dashkite/assert"
import Registry from "@dashkite/registry"
import Sierra from "@dashkite/sierra"
import { HTTP, subtest, advance } from "./helpers"

export default ({ origin }) ->

  bearerSecret = undefined
  runeSecret = undefined

  authorizers = Sierra.make()
  authorizers.add "bearer",
    matches: -> bearerSecret?
    get: ->
      if bearerSecret?
        scheme: "bearer"
        token: bearerSecret
  authorizers.add "rune",
    matches: -> runeSecret?
    get: ->
      if runeSecret?
        scheme: "rune"
        token: runeSecret

  Registry.set "authorizers", authorizers

  [

    subtest "unauthorized", ->

      bearerSecret = undefined

      events = HTTP.get {
        origin
        target: "/authorization"
        authorization: [ { challenge: { scheme: "bearer" } } ]
      }

      # 1. Cache miss, initial failure, and challenge
      await advance events, [ "cache-miss", "unauthorized", "authenticate" ]
      
      # 3. We provide credentials
      bearerSecret = "secret"

      # Resume with 'true' to signal authentication success
      await advance events, name: "retry", next: true

      # 4. The retry succeeds
      { value: { response }} = await advance events, "ok"
      assert.equal 200, response.status

      await advance events, [ "success", "done" ]

    subtest "sky resource unauthorized", ->

      runeSecret = undefined

      events = HTTP.get {
        resource: {
          origin
          name: "sky-authorization"
        }
      }

      # 1. Cache miss, initial 401 failure, and parsed challenge
      await advance events, [ "cache-miss", "unauthorized" ]
      { value: { challenges }} = await advance events, "authenticate"
      assert.equal "rune", challenges?[ 0 ]?.scheme
      assert.equal "altair", challenges?[ 0 ]?.parameters?.realm

      # 2. Provide credentials and resume with true so Altair wraps { challenge }
      runeSecret = "secret-rune"
      await advance events, name: "retry", next: true

      # 3. Retry through Sublime.make [ sky ] succeeds end-to-end
      { value: { response }} = await advance events, "ok"
      assert.equal 200, response.status
      assert.equal "sky-success", response.content.message

      await advance events, [ "success", "done" ]

    subtest "retry exhaustion", ->
      events = HTTP.get {
        origin
        target: "/always-unauthorized"
        authorization: [ { challenge: { scheme: "bearer" } } ]
      }
      
      # Default limit for Retry.Counter is 3
      for i in [ 1..3 ]

        if i == 1
          await advance events, "cache-miss"

        # Unauthorized attempt, challenge, and resume
        await advance events, [ "unauthorized", "authenticate", { name: "retry", next: true }]

      # 4th attempt: it should NOT retry anymore
      await advance events, [ "unauthorized", "failure", "done" ]

  ]
