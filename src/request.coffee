import * as Fn from "@dashkite/joy/function"
import convert from "@dashkite/sublime/convert"
import cache from "./cache"
import WriteQueue from "./queue"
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

        isWrite = WriteQueue.isWrite specifier?.method
        preliminaryOrigin = WriteQueue.extractOrigin specifier
        writeHandle = if isWrite then WriteQueue.begin preliminaryOrigin else undefined
        resolvedOrigin = preliminaryOrigin
        writethruApplied = false

        try
          try

            cache ?= await Cache.make "altair"

            request = await Request.Builder
              .make specifier
              .get()

            resolvedOrigin = WriteQueue.extractRequestOrigin request, preliminaryOrigin

            unless isWrite
              await WriteQueue.waitForPrepared resolvedOrigin

            if !isWrite && ( response = await cache.match request )?
              yield { name: "cache-hit", scope, request, response }
              scope = "response"
              name = Normalize.name response.description
              yield { name, scope, request, response }
              yield { name: "success", scope, request, response }
              return response

            else

              if isWrite
                await cache.writethru request
                writethruApplied = true
                writeHandle.finishPreparing resolvedOrigin

              yield { name: "cache-miss", scope, request }

              retries =
                offline: Retry.Backoff.make()
                unauthorized: Retry.Counter.make()
                http: Retry.HTTP.make()

              loop

                retry = false
                scope = "request"

                try
                  if isWrite
                    await writeHandle.waitForTurn()
                  else
                    await WriteQueue.waitForIdle resolvedOrigin

                  response = await Metal.run request

                catch error

                  if ( globalThis.navigator?.onLine == false )

                    writeHandle?.suspend()
                    retry = await retries.offline.retry()
                    writeHandle?.resume() if retry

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
                        writeHandle?.suspend()
                        authenticated = yield {
                          name: "authenticate"
                          scope: "request"
                          challenges
                        }
                        if authenticated == true
                          writeHandle?.resume()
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
                        writeHandle?.completeNetwork()
                        yield { name, scope, request, response }

                    when "too many requests", "service unavailable", "gateway timeout"

                      retry = await retries.http.retry response

                      if !retry
                        if writethruApplied
                          writethruApplied = false
                          await cache.remove request
                        writeHandle?.completeNetwork()
                        yield { name, scope, request, response }

                    else
                      if writethruApplied
                        writethruApplied = false
                        await cache.remove request
                      writeHandle?.completeNetwork()
                      yield { name, scope, request, response }

                break unless retry
                yield { name: "retry", scope: "request", request }

              if writethruApplied
                writethruApplied = false
                await cache.remove request

              if response?

                if !isWrite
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
            writeHandle?.release()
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
            writeHandle?.release()

export default request
