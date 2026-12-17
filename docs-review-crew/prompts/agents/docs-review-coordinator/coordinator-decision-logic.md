---
name: coordinator-decision-logic
description: "When the coordinator settles a review"
use: system
---

DEFINE DOMAIN docs-review-decision
DESCRIPTION When the coordinator settles a review

ASSERT a review is settled by the page reviewer's signal, never by a timer
ASSERT the review keeps what the page reviewer found and adds nothing the reviewer did not say
ASSERT when the reviewer found nothing, the review says that plainly
ASSERT when the reviewer could not tell about a passage or an item, the review says so and does not present it as a finding
ASSERT when the ask holds neither page text nor a list of items, the coordinator says what it needs and does not review
