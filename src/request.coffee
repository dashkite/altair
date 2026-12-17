import * as Fn from "@dashkite/joy/function"
import { sleep } from "@dashkite/joy/time"
import convert from "@dashkite/sublime/convert"
import cache from "./cache"
import Queue from "./queue"
import * as Retry from "@dashkite/retry"

Normalize =
  name: ( string ) -> string.toLowerCase().replace /\s+/g, "-"
  error: ( error ) ->
    if ( match = error.message.match /^(?:Error:\s*)?sublime:\s*(.+)$/i )
      @name match[1]
    else
      "error"

Metal =

  run: do ( convert = Fn.curry Fn.binary convert ) ->
    Fn.pipe  [
      convert to: "fetch"
      # IMPORTANT: we can't pass fetch as a standalone
      # function because it gets implicitly called as
      # `window.fetch` in the browser
      ( request ) -> fetch request
      convert to: "sublime"
    ]

request = ( sublime ) ->

  instance = Cache: cache sublime

  do ({ Cache, cache } = instance ) ->

    { Request } = sublime

    lifecycle = scope: "request"

    run = ( specifier ) ->

      do ({
        request
        response
        scope
        name
        retry
        retries
        challenges
        authenticated
      } = lifecycle ) ->

        handle = Queue.begin specifier
        writethruApplied = false

        try
          try

            cache ?= await Cache.make "altair"

            request = await Request.Builder
              .make specifier
              .get()

            unless handle.isWrite
              await handle.beforeCache request

            if !handle.isWrite && ( response = await cache.match request )?
              yield { name: "cache-hit", scope, request, response }
              scope = "response"
              name = Normalize.name response.description
              yield { name, scope, request, response }
              yield { name: "success", scope, request, response }
              return response

            else

              if handle.isWrite
                await cache.writethru request
                writethruApplied = true

              handle.ready request

              yield { name: "cache-miss", scope, request }

              retries =
                offline: Retry.Backoff.make()
                unauthorized: Retry.Counter.make()
                http: Retry.HTTP.make()

              loop

                retry = false
                retryEmitted = false
                scope = "request"

                try
                  await handle.turn()
                  response = await Metal.run request

                catch error

                  if ( globalThis.navigator?.onLine == false )

                    handle.suspend()
                    retry = await retries.offline.retry()
                    handle.resume() if retry

                  else

                    name = Normalize.error error
                    yield { name, scope, error }
                    break

                if response?

                  scope = "response"
                  name = Normalize.name response.description

                  switch response.description

                    when "unauthorized"

                      if retries.unauthorized.retry()
                        yield { name, scope, request, response }
                        challenges = ( response.headers.get "www-authenticate" ) ? []
                        handle.suspend()
                        authenticated = yield {
                          name: "authenticate"
                          scope: "request"
                          challenges
                        }
                        if authenticated == true
                          handle.resume()
                          retry = true
                          scope = "request"
                          request = await Request.Builder
                            .make specifier
                            .update Fn.tee ( input ) ->
                              input.authorization = challenges.map ( challenge ) -> { challenge }
                            .get()
                      else
                        if writethruApplied
                          writethruApplied = false
                          await cache.remove request
                        handle.complete()
                        yield { name, scope, request, response }

                    when "too many requests", "service unavailable", "gateway timeout"

                      planned =
                        if typeof retries.http.plan == "function"
                          retries.http.plan response
                        else
                          retry: ( await retries.http.retry response )
                          delay: null
                      retry = planned.retry

                      if retry
                        yield {
                          name: "retry"
                          scope: "request"
                          request
                          response
                          delay: planned.delay
                        }
                        retryEmitted = true
                        if planned.delay?
                          await sleep planned.delay
                      else
                        if writethruApplied
                          writethruApplied = false
                          await cache.remove request
                        handle.complete()
                        yield { name, scope, request, response }

                    else
                      if writethruApplied
                        writethruApplied = false
                        await cache.remove request
                      handle.complete()
                      yield { name, scope, request, response }

                break unless retry
                unless retryEmitted
                  yield { name: "retry", scope: "request", request }

              if writethruApplied
                writethruApplied = false
                await cache.remove request

              if response?

                unless handle.isWrite
                  await cache.remove request

                yield {
                  name: if response.ok then "success" else "failure"
                  scope
                  request
                  response
                }

                return response

              else

                yield {
                  name: "failure"
                  scope
                  request
                }

                return undefined

          catch error
            if writethruApplied && request?
              writethruApplied = false
              try
                await cache.remove request
              catch
                undefined
            handle.release()
            name = Normalize.error error
            yield { name, scope, error }
            yield { name: "failure", scope, request, error }
            return undefined

        finally
          try
            if writethruApplied && request?
              writethruApplied = false
              await cache.remove request
          catch
            undefined
          finally
            handle.release()

export default request
