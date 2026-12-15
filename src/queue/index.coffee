WRITE_METHODS = new Set [
  "post"
  "put"
  "delete"
  "patch"
]

# Microtask handoff window after a write settles before draining `reads`,
# allowing chained writes (such as a follow-up PUT initiated inside
# EventCoroutine `.when("created")` / `.when("success")`) to enter `writes`
# ahead of queued `cache-miss` reads.
GRACE_MICROTASK_TICKS = 8

parseOrigin = ( value ) ->
  return undefined unless value?
  try
    if value instanceof URL
      if value.origin? && value.origin != "null"
        return value.origin
      return undefined
    if ( typeof value == "string" ) && /^https?:\/\//i.test value
      parsed = new URL value
      if parsed.origin? && parsed.origin != "null"
        return parsed.origin
  catch
    undefined
  undefined

extractOrigin = ( specifier ) ->
  parseOrigin( specifier?.origin ) ?
    parseOrigin( specifier?.resource?.origin ) ?
    parseOrigin( specifier?.url )

extractRequestOrigin = ( request, fallback ) ->
  resolved =
    try
      parseOrigin request?.url
    catch
      undefined
  resolved ?
    parseOrigin( request?.data?.url ) ?
    parseOrigin( request?.data?.origin ) ?
    fallback

isWrite = ( method ) ->
  ( typeof method == "string" ) && WRITE_METHODS.has method.toLowerCase()

deferMicrotasks = ( ticks, fn ) ->
  step = ( remaining ) ->
    if remaining <= 0
      fn()
    else
      queueMicrotask -> step remaining - 1
  step ticks
  return

origins = new Map
unresolvedPreparing = new Set
unresolvedBeforeCache = []
nextSeq = 0

getOriginQueue = ( origin ) ->
  q = origins.get origin
  unless q?
    q =
      origin: origin
      preparing: new Set
      beforeCache: []
      writes: []
      reads: []
      graceCount: 0
    origins.set origin, q
  q

isQueueEmpty = ( q ) ->
  q.preparing.size == 0 &&
    q.beforeCache.length == 0 &&
    q.writes.length == 0 &&
    q.reads.length == 0 &&
    q.graceCount == 0

cleanupOriginQueue = ( q ) ->
  origins.delete q.origin if isQueueEmpty q
  return

insertWriteOrdered = ( writes, handle ) ->
  index = writes.findIndex ( entry ) -> entry.order > handle.order
  if index == -1
    writes.push handle
  else
    writes.splice index, 0, handle
  return

removeItem = ( list, target ) ->
  index = list.indexOf target
  list.splice index, 1 if index >= 0
  return

hasEarlierUnresolved = ( order ) ->
  for entry from unresolvedPreparing
    return true if entry.order < order
  false

flushCallbacks = ( list ) ->
  while list.length > 0
    callback = list.shift()
    callback()
  return

drainReadQueue = ( q ) ->
  while q.reads.length > 0
    entry = q.reads.shift()
    if entry.queued
      entry.queued = false
      entry.resolve()
  return

canFlushBeforeCache = ( q ) ->
  q.preparing.size == 0 && unresolvedPreparing.size == 0

hasWriteActivity = ( q ) ->
  q.preparing.size > 0 ||
    q.writes.length > 0 ||
    q.graceCount > 0 ||
    unresolvedPreparing.size > 0

canRunHeadWrite = ( head ) ->
  head? &&
    ( head.phase == "queued" || head.phase == "active" ) &&
    !( hasEarlierUnresolved head.order )

# Single per-origin scheduler:
# 1. Flush any readers waiting solely on local `Cache.writethru` preparation.
# 2. If `writes` has a ready head entry, dispatch it serially (FIFO, 1 at a time).
# 3. Otherwise, once `writes` (and any chained-write grace window) is empty,
#    drain `reads` concurrently in FIFO order.
pump = ( q ) ->
  flushCallbacks q.beforeCache if canFlushBeforeCache q
  head = q.writes[ 0 ]
  if ( canRunHeadWrite head ) && head.turnResolver?
    head.phase = "active"
    resolver = head.turnResolver
    head.turnResolver = null
    resolver()
  else unless hasWriteActivity q
    drainReadQueue q
    cleanupOriginQueue q
  return

pumpAll = ->
  flushCallbacks unresolvedBeforeCache if unresolvedPreparing.size == 0
  for q in Array.from origins.values()
    pump q
  return

beginWrite = ( preliminaryOrigin ) ->
  seq = ++nextSeq
  handle =
    isWrite: true
    seq: seq
    order: seq
    origin: preliminaryOrigin
    phase: "preparing"
    holdingGrace: false
    turnResolver: null

    beforeCache: -> Promise.resolve()

    ready: ( request ) ->
      return unless handle.phase == "preparing"
      resolvedOrigin = extractRequestOrigin request, handle.origin
      oldOrigin = handle.origin
      handle.origin = resolvedOrigin
      handle.phase = "queued"

      if resolvedOrigin? && oldOrigin == resolvedOrigin
        q = getOriginQueue resolvedOrigin
        q.preparing.delete handle
        pump q
      else
        if resolvedOrigin?
          newQ = getOriginQueue resolvedOrigin
          insertWriteOrdered newQ.writes, handle

        if oldOrigin?
          if ( oldQ = origins.get oldOrigin )?
            oldQ.preparing.delete handle
            removeItem oldQ.writes, handle
            pump oldQ
        else
          unresolvedPreparing.delete handle
          pumpAll()

        pump newQ if newQ?
      return

    turn: ->
      return Promise.resolve() unless handle.origin?
      return Promise.resolve() unless handle.phase in [ "queued", "active" ]
      q = getOriginQueue handle.origin
      if q.writes[ 0 ] == handle && ( canRunHeadWrite handle )
        handle.phase = "active"
        Promise.resolve()
      else
        new Promise ( resolve ) ->
          handle.turnResolver = resolve
          return

    complete: ->
      return unless handle.phase in [ "queued", "active" ]
      if handle.origin? && ( q = origins.get handle.origin )?
        unless handle.holdingGrace
          q.graceCount += 1
          handle.holdingGrace = true
        handle.phase = "completing"
        removeItem q.writes, handle
        pump q
      else
        handle.phase = "completing"
      return

    suspend: ->
      return if handle.phase in [ "released", "suspended", "completing" ]
      oldOrigin = handle.origin
      handle.phase = "suspended"
      if handle.turnResolver?
        resolver = handle.turnResolver
        handle.turnResolver = null
        resolver()
      if oldOrigin?
        if ( q = origins.get oldOrigin )?
          q.preparing.delete handle
          removeItem q.writes, handle
          pump q
      else if unresolvedPreparing.delete handle
        pumpAll()
      return

    resume: ->
      return unless handle.phase == "suspended"
      handle.order = ++nextSeq
      handle.phase = "queued"
      if handle.origin?
        q = getOriginQueue handle.origin
        insertWriteOrdered q.writes, handle
        pump q
      return

    release: ->
      return if handle.phase == "released"
      prevPhase = handle.phase
      wasHoldingGrace = handle.holdingGrace
      handle.holdingGrace = false
      oldOrigin = handle.origin
      handle.phase = "released"
      if handle.turnResolver?
        resolver = handle.turnResolver
        handle.turnResolver = null
        resolver()

      if oldOrigin?
        if ( q = origins.get oldOrigin )?
          q.preparing.delete handle
          removeItem q.writes, handle
          pump q
          if wasHoldingGrace
            deferMicrotasks GRACE_MICROTASK_TICKS, ->
              q.graceCount -= 1
              pump q
          else if prevPhase == "active"
            q.graceCount += 1
            deferMicrotasks GRACE_MICROTASK_TICKS, ->
              q.graceCount -= 1
              pump q
      else if unresolvedPreparing.delete handle
        pumpAll()
      return

  if preliminaryOrigin?
    q = getOriginQueue preliminaryOrigin
    q.preparing.add handle
    insertWriteOrdered q.writes, handle
  else
    unresolvedPreparing.add handle

  handle

beginRead = ( preliminaryOrigin ) ->
  handle =
    isWrite: false
    origin: preliminaryOrigin
    pendingRead: null

    beforeCache: ( request ) ->
      handle.origin = extractRequestOrigin request, handle.origin
      if unresolvedPreparing.size > 0
        await new Promise ( resolve ) ->
          unresolvedBeforeCache.push resolve
          return
      if handle.origin? &&
          ( q = origins.get handle.origin )? &&
          q.preparing.size > 0
        await new Promise ( resolve ) ->
          q.beforeCache.push resolve
          return
      return

    ready: ( request ) ->
      handle.origin = extractRequestOrigin request, handle.origin
      return

    turn: ->
      return Promise.resolve() unless handle.origin?
      existingQ = origins.get handle.origin
      if ( !existingQ? ) && ( unresolvedPreparing.size == 0 )
        return Promise.resolve()
      q = existingQ ? ( getOriginQueue handle.origin )
      unless hasWriteActivity q
        cleanupOriginQueue q
        return Promise.resolve()
      new Promise ( resolve ) ->
        entry = { resolve, queued: true }
        handle.pendingRead = entry
        q.reads.push entry
        return

    complete: -> return
    suspend: -> return
    resume: -> return

    release: ->
      if handle.pendingRead?.queued && handle.origin?
        handle.pendingRead.queued = false
        if ( q = origins.get handle.origin )?
          removeItem q.reads, handle.pendingRead
          cleanupOriginQueue q
      handle.pendingRead = null
      return

  handle

begin = ( specifier ) ->
  preliminaryOrigin = extractOrigin specifier
  if isWrite specifier?.method
    beginWrite preliminaryOrigin
  else
    beginRead preliminaryOrigin

inspect = ( origin ) ->
  q = if origin? then origins.get origin else undefined
  preparing: q?.preparing.size ? 0
  writes: q?.writes.length ? 0
  reads: q?.reads.length ? 0
  graceCount: q?.graceCount ? 0
  unresolvedPreparing: unresolvedPreparing.size

Queue = {
  isWrite
  extractOrigin
  extractRequestOrigin
  begin
  inspect
}

export default Queue
