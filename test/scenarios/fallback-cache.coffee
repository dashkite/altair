import assert from "@dashkite/assert"
import { collect } from "@dashkite/river"
import Sublime from "@dashkite/sublime"
import Altair from "@dashkite/altair"
import { Address, subtest, advance } from "./helpers"

export default ({ queueOrigin, origin }) -> [

  await subtest "in-memory fallback cache when globalThis.caches is unavailable", ->

    targetOrigin = queueOrigin ? origin
    descriptor = Object.getOwnPropertyDescriptor globalThis, "caches"
    return unless !descriptor? || descriptor.configurable

    savedCaches = globalThis.caches
    delete globalThis.caches

    try
      assert.equal undefined, globalThis.caches

      clientA = Altair.make().use Sublime.make()
      clientB = Altair.make().use Sublime.make()

      box = Address.make()
      id = Address.make()
      target = "/queue/boxes/#{ box }/items/#{ id }"
      query = delay: "180"

      pendingPut = collect clientA.put
        origin: targetOrigin
        target: target
        query: query
        content: { id, title: "Fallback Cached" }

      # Two separate clients both read cloned synthetic responses from the
      # named fallback store while `globalThis.caches` is undefined.
      getA = clientA.get { origin: targetOrigin, target, query }
      { value: { response: resA } } = await advance getA, "cache-hit"
      assert.equal "Fallback Cached", resA.content.title
      await advance getA, [ "ok", "success", "done" ]

      getB = clientB.get { origin: targetOrigin, target, query }
      { value: { response: resB } } = await advance getB, "cache-hit"
      assert.equal "Fallback Cached", resB.content.title
      await advance getB, [ "ok", "success", "done" ]

      await pendingPut

      # Post-settlement GET misses fallback cache and fetches persisted value
      getAfter = clientB.get { origin: targetOrigin, target, query }
      await advance getAfter, "cache-miss"
      { value: { response: resAfter } } = await advance getAfter, "ok"
      assert.equal "Fallback Cached", resAfter.content.title
      await advance getAfter, [ "success", "done" ]

    finally
      if descriptor?
        Object.defineProperty globalThis, "caches", descriptor
      else if savedCaches?
        globalThis.caches = savedCaches

]
