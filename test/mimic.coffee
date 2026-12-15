import { pipe } from "@dashkite/joy/function"
import * as K from "@dashkite/katana"
import Mimic from "@dashkite/mimic"

import Server from "./server"

export default ( _context ) ->

  atlasOrigin = process.env.ATLAS_URL
  if !atlasOrigin?
    throw new Error "ATLAS_URL is required (run tests via genie test)"

  await Server.start [ "api", "api-queue", "api-other" ]

  results = []

  try
    await do pipe [
      Mimic.browser
      Mimic.page
      if process.env.debug?
        pipe [
          Mimic.console Mimic.report.console
          Mimic.error ( Mimic.report.error process.env.debug? )
        ]
      else
        K.peek ->
      Mimic.goto "#{ atlasOrigin }/test/index.html"
      Mimic.waitFor ( -> window.test? ), timeout: 5000
      Mimic.evaluate ->
        await window.test.parallel.run()
        window.test.results
      K.peek ( _results ) -> results = _results
      K.down
      Mimic.close
    ]

  finally
    await Server.stop [ "api", "api-queue", "api-other" ]

  results
