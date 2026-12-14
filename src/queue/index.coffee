WRITE_METHODS = new Set [
  "post"
  "put"
  "delete"
  "patch"
]

# Microtask grace window after a write settles before releasing waiting
# cache-miss reads, allowing chained writes (such as a follow-up PUT
# initiated inside EventCoroutine `.when("created")` / `.when("success")`
# or immediately after `await co.start()`) to enter `preparing` first.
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
unresolvedWaiters = []
nextSeq = 0

getOriginQueue = ( origin ) ->
  q = origins.get origin
  unless q?
    q =
      origin: origin
      preparing: new Set
      preparedWaiters: []
      entries: []
      releasingCount: 0
      idleWaiters: []
    origins.set origin, q
  q

cleanupOriginQueue = ( q ) ->
  if q.preparing.size == 0 &&
     q.preparedWaiters.length == 0 &&
     q.entries.length == 0 &&
     q.releasingCount == 0 &&
     q.idleWaiters.length == 0
    origins.delete q.origin
  return

insertOrdered = ( entries, handle ) ->
  index = entries.findIndex ( entry ) -> entry.order > handle.order
  if index == -1
    entries.push handle
  else
    entries.splice index, 0, handle
  return

removeEntry = ( entries, handle ) ->
  index = entries.indexOf handle
  entries.splice index, 1 if index >= 0
  return

hasEarlierUnresolved = ( order ) ->
  for entry from unresolvedPreparing
    return true if entry.order < order
  false

flushWaiters = ( list ) ->
  if list.length > 0
    waiters = list.splice 0
    waiter() for waiter in waiters
  return

isOriginIdle = ( q ) ->
  q.preparing.size == 0 &&
  q.entries.length == 0 &&
  q.releasingCount == 0 &&
  unresolvedPreparing.size == 0

canRunNow = ( q, handle ) ->
  q.entries[ 0 ] == handle &&
  handle.phase == "draining" &&
  !hasEarlierUnresolved handle.order

pump = ( q ) ->
  head = q.entries[ 0 ]
  if head? && canRunNow( q, head ) && head.turnResolver?
    resolver = head.turnResolver
    head.turnResolver = null
    resolver()
  return

checkOriginIdle = ( q ) ->
  if isOriginIdle q
    flushWaiters q.idleWaiters
    cleanupOriginQueue q
  return

checkAllOriginsAfterUnresolved = ->
  if unresolvedPreparing.size == 0
    flushWaiters unresolvedWaiters
  for q in Array.from origins.values()
    pump q
    if q.preparing.size == 0 && unresolvedPreparing.size == 0
      flushWaiters q.preparedWaiters
    checkOriginIdle q
  return

begin = ( preliminaryOrigin ) ->
  seq = ++nextSeq
  handle =
    seq: seq
    order: seq
    origin: preliminaryOrigin
    phase: "preparing"
    holdingIdle: false
    turnResolver: null

    finishPreparing: ( resolvedOrigin ) ->
      return unless handle.phase == "preparing"
      if resolvedOrigin? && handle.origin == resolvedOrigin
        q = getOriginQueue resolvedOrigin
        q.preparing.delete handle
        handle.phase = "draining"
        if q.preparing.size == 0 && unresolvedPreparing.size == 0
          flushWaiters q.preparedWaiters
        pump q
      else
        oldOrigin = handle.origin
        handle.origin = resolvedOrigin
        handle.phase = "draining"

        if resolvedOrigin?
          newQ = getOriginQueue resolvedOrigin
          insertOrdered newQ.entries, handle

        if oldOrigin?
          if ( oldQ = origins.get oldOrigin )?
            oldQ.preparing.delete handle
            removeEntry oldQ.entries, handle
            if oldQ.preparing.size == 0 && unresolvedPreparing.size == 0
              flushWaiters oldQ.preparedWaiters
            pump oldQ
            checkOriginIdle oldQ
        else
          unresolvedPreparing.delete handle
          checkAllOriginsAfterUnresolved()

        pump newQ if newQ?
      return

    waitForTurn: ->
      return Promise.resolve() unless handle.origin? && handle.phase == "draining"
      q = getOriginQueue handle.origin
      if canRunNow q, handle
        Promise.resolve()
      else
        new Promise ( resolve ) ->
          handle.turnResolver = resolve

    completeNetwork: ->
      return unless handle.phase == "draining"
      if handle.origin? && ( q = origins.get handle.origin )?
        unless handle.holdingIdle
          q.releasingCount++
          handle.holdingIdle = true
        handle.phase = "completing"
        removeEntry q.entries, handle
        pump q
      else
        handle.phase = "completing"
      return

    suspend: ->
      return if handle.phase == "released" || handle.phase == "suspended" || handle.phase == "completing"
      oldOrigin = handle.origin
      handle.phase = "suspended"
      if handle.turnResolver?
        resolver = handle.turnResolver
        handle.turnResolver = null
        resolver()
      if oldOrigin?
        if ( q = origins.get oldOrigin )?
          q.preparing.delete handle
          removeEntry q.entries, handle
          if q.preparing.size == 0 && unresolvedPreparing.size == 0
            flushWaiters q.preparedWaiters
          pump q
          checkOriginIdle q
      else
        if unresolvedPreparing.delete handle
          checkAllOriginsAfterUnresolved()
      return

    resume: ->
      return unless handle.phase == "suspended"
      handle.order = ++nextSeq
      handle.phase = "draining"
      if handle.origin?
        q = getOriginQueue handle.origin
        insertOrdered q.entries, handle
        pump q
      return

    release: ->
      return if handle.phase == "released"
      prevPhase = handle.phase
      wasHoldingIdle = handle.holdingIdle
      handle.holdingIdle = false
      oldOrigin = handle.origin
      handle.phase = "released"
      if handle.turnResolver?
        resolver = handle.turnResolver
        handle.turnResolver = null
        resolver()

      if oldOrigin?
        if ( q = origins.get oldOrigin )?
          wasPreparing = q.preparing.delete handle
          wasQueued = q.entries.includes handle
          removeEntry q.entries, handle
          if wasPreparing && q.preparing.size == 0 && unresolvedPreparing.size == 0
            flushWaiters q.preparedWaiters
          pump q
          if wasHoldingIdle
            deferMicrotasks GRACE_MICROTASK_TICKS, ->
              q.releasingCount--
              checkOriginIdle q
          else if wasQueued || prevPhase == "draining"
            q.releasingCount++
            deferMicrotasks GRACE_MICROTASK_TICKS, ->
              q.releasingCount--
              checkOriginIdle q
          else
            checkOriginIdle q
      else
        if unresolvedPreparing.delete handle
          checkAllOriginsAfterUnresolved()
      return

  if preliminaryOrigin?
    q = getOriginQueue preliminaryOrigin
    q.preparing.add handle
    insertOrdered q.entries, handle
  else
    unresolvedPreparing.add handle

  handle

waitForUnresolved = ->
  return Promise.resolve() if unresolvedPreparing.size == 0
  new Promise ( resolve ) ->
    unresolvedWaiters.push resolve

waitForPrepared = ( origin ) ->
  await waitForUnresolved() if unresolvedPreparing.size > 0
  return unless origin?
  while ( q = origins.get origin )? && ( q.preparing.size > 0 || unresolvedPreparing.size > 0 )
    if unresolvedPreparing.size > 0
      await waitForUnresolved()
    else
      await new Promise ( resolve ) ->
        q.preparedWaiters.push resolve
  return

waitForIdle = ( origin ) ->
  await waitForUnresolved() if unresolvedPreparing.size > 0
  return unless origin?
  while ( q = origins.get origin )? && !isOriginIdle q
    if unresolvedPreparing.size > 0
      await waitForUnresolved()
    else
      await new Promise ( resolve ) ->
        q.idleWaiters.push resolve
  return

WriteQueue = {
  isWrite
  extractOrigin
  extractRequestOrigin
  begin
  waitForPrepared
  waitForIdle
}

export default WriteQueue
