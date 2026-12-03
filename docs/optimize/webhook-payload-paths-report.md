# Webhook payload message selection

Three new tests catch regressions in the message that an outbound webhook sends when its event has no matching message ID. The existing fan-out test already checks that an explicit ID can select an older message.

| Simulated regression | Original tests | With new tests |
| --- | --- | --- |
| Ignore an explicit ID and always send the latest message | Caught | Caught |
| Choose the highest message ID when a backfilled reply was written earlier | Missed | Caught |
| Return null when the referenced message belongs to a different item | Missed | Caught |
| Send an empty object when the item has no messages | Missed | Caught |

Each run introduced one change at a time into a test process and ran the payload and fan-out tests with seed 194. On the original code, those tests used the no-ID fallback 12 times. All 12 calls still passed when the fallback sorted by ID. Inserting a backdated message makes the two orderings give different answers.

The original tests detected 1 of 4 regressions. The expanded tests detected all 4. A second before-and-after run reproduced both counts on the same four cases. Each simulated regression caused an assertion failure. With the real implementation, the focused Rails suite including the delivery job passed all 33 tests and 130 assertions.
