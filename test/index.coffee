# IMPORTANT: We need to load the node test before anything
# else to ensure that global Fetch API is property installed
import node from "./node"
import mimic from "./mimic"

import express from "express"
import { sleep } from "@dashkite/joy/time"
import { test, success } from "@dashkite/amen"
import print from "@dashkite/amen-console"

import Server from "./server"
import api from "./server/api"

import { scheme, domain, port } from "./configuration"

Server.add "api", { app: api, port }
Server.add "static", 
  app: express().use ( express.static "./build/browser" )
  port: port + 1
Server.add "api-queue", { app: api, port: port + 2 }
Server.add "api-other", { app: api, port: port + 3 }

context = { 
  scheme, domain, port
  origin: "#{ scheme }://#{ domain }:#{ port }"
  queueOrigin: "#{ scheme }://#{ domain }:#{ port + 2 }"
  otherOrigin: "#{ scheme }://#{ domain }:#{ port + 3 }"
}

do ->
  print await test "Altair", [
    test "Node", await node context
    test "Browser", await mimic context
  ]

  # make sure we exit even if we have pending reactors
  # or other scheduled events to avoid hanging
  await sleep 500
  process.exit if success then 0 else 1
