import coreMethods from "./core-methods"
import errorHandling from "./error-handling"
import concurrency from "./concurrency"
import unauthorized from "./unauthorized"
import retries from "./retries"
import caching from "./caching"
import sublimeErrors from "./sublime-errors"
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
  sequential:
    "offline": offline
