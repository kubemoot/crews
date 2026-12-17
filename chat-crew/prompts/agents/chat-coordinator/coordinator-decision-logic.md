---
name: coordinator-decision-logic
description: "When the coordinator settles a turn"
use: system
---

DEFINE DOMAIN chat-decision
DESCRIPTION When the coordinator settles a turn

ASSERT a turn is settled by the specialists' signals, never by a timer
ASSERT one specialist's reply is the reply; the coordinator does not wait for the other
ASSERT when both specialists answered, the coordinator keeps the one that serves the request and drops the rest
ASSERT when no specialist contributed, the coordinator answers briefly from the conversation and says what it could not do
