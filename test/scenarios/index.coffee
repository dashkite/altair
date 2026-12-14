import coreMethods from "./core-methods"
import errorHandling from "./error-handling"
import concurrency from "./concurrency"
import unauthorized from "./unauthorized"
import retries from "./retries"
import caching from "./caching"
import sublimeErrors from "./sublime-errors"
import writeQueue from "./write-queue"
import fallbackCache from "./fallback-cache"
import offline from "./offline"

export default ->
  parallel:
    "core-methods": coreMethods
    "error-handling": errorHandling
    "concurrency": concurrency
    "unauthorized": unauthorized
    "retries": retries
    "caching": caching
    "sublime-errors": sublimeErrors
    "write-queue": writeQueue
  sequential:
    "fallback-cache": fallbackCache
    "offline": offline
