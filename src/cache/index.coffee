import * as Type from "@dashkite/joy/type"
import { Accept, ContentType } from "@dashkite/http-headers"
import convert from "@dashkite/sublime/convert"

isConcrete = ( mediaType ) ->
  mediaType? &&
  mediaType.type? &&
  mediaType.subtype? &&
  mediaType.type != "*" &&
  mediaType.subtype != "*"

parseContentType = ( value ) ->
  if value instanceof ContentType
    value
  else if Type.isString value
    ContentType.make value if value.trim().length > 0
  else if Type.isObject value
    ContentType.make value

parseAccept = ( value ) ->
  if value instanceof Accept
    value
  else if Type.isString value
    Accept.make value if value.trim().length > 0
  else if Type.isArray value
    Accept.make value

formatMediaType = ( mediaType ) ->
  if mediaType.parameters?.q?
    entries = Object.entries( mediaType.parameters ).filter ([ key ]) -> key != "q"
    next = { mediaType... }
    if entries.length > 0
      next.parameters = Object.fromEntries entries
    else
      delete next.parameters
    ContentType.format next
  else
    ContentType.format mediaType

resolveContentType = ( request ) ->
  contentType = parseContentType (
    request.headers?.get?( "content-type" ) ?
      request.data?.headers?[ "content-type" ]
  )
  accept = parseAccept (
    request.headers?.get?( "accept" ) ?
      request.data?.headers?[ "accept" ]
  )

  selected =
    if isConcrete( contentType ) && ( !accept? || accept.supported contentType )
      contentType
    else if accept?
      accept.candidates?.find isConcrete

  if selected?
    formatMediaType selected

fallbackCaches = new Map

isGetRequest = ( request ) ->
  if Type.isString( request ) || ( request instanceof URL )
    true
  else
    ( request?.method ? "GET" ).toUpperCase() == "GET"

requestKey = ( request ) ->
  if Type.isString request
    request
  else if request instanceof URL
    request.toString()
  else
    request?.url

class FallbackCache

  @make: ->
    Object.assign ( new @ ), entries: new Map

  match: ( request ) ->
    return undefined unless isGetRequest request
    stored = @entries.get requestKey request
    stored?.clone()

  put: ( request, response ) ->
    return undefined unless isGetRequest request
    key = requestKey request
    @entries.set key, response.clone() if key? && response?
    undefined

  delete: ( request ) ->
    return false unless isGetRequest request
    @entries.delete requestKey request

openCacheStore = ( name ) ->
  if globalThis.caches?
    await globalThis.caches.open name
  else
    store = fallbackCaches.get name
    unless store?
      store = FallbackCache.make()
      fallbackCaches.set name, store
    store

cache = ({ Request, Response }) ->

  Synthetic =

    request: ( request ) ->
      { content, method, specifier... } = request.data
      convert to: "fetch",
        Request.Builder.make { specifier..., method: "get" }
    
    response: ( request ) ->
      headers = if ( contentType = resolveContentType request )?
        { "content-type": contentType }
      else
        {}

      convert to: "fetch",
        Response.Builder.make {
          request: request.data
          status: 200
          headers
          content: request.content
        }

  class Cache

    @make: ( name ) ->
      cache = await openCacheStore name
      Object.assign ( new @ ), { name, cache }

    match: ( request ) ->
      _request = await convert to: "fetch", request
      _response = await @cache.match _request

      if _response?
        convert to: "sublime", _response

    writethru: ( request ) ->
      switch request.method
        when "put"
          _request = await Synthetic.request request
          _response = await Synthetic.response request
          await @cache.put _request, _response
        when "delete"
          await @cache.delete await Synthetic.request request

    remove: ( request ) ->
      _request = await convert to: "fetch", request
      await @cache.delete _request
      switch request.method
        when "put", "delete"
          await @cache.delete await Synthetic.request request


export default cache
