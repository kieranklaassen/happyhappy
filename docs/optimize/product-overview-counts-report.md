# Product overview allocations

At 3,459 matching items, a signed-in request for the 30-day product overview allocated 44,049 fewer Ruby objects after SQLite grouped arrivals by local date and sentiment. All 30 response bodies in the comparison matched byte for byte.

| Matching items | Time zone and clock change | Objects before | Objects after | Reduction | Queries before and after |
| ---: | --- | ---: | ---: | ---: | ---: |
| 3,459 | Los Angeles, fall back | 52,794 | 8,745 | 83.4% | 10 |
| 1,691 | New York, spring forward, separate seed | 28,630 | 8,745 | 69.5% | 10 |

The earlier dashboard profile attributed 40,457 objects to reading and counting 3,459 arrivals outside a request. That estimate motivated the change. The numbers above cover the full request, including the other overview props. [Earlier profile](home-poll-cost-report.md)

## Measurement

An integration session requested the full Inertia response from `/products/main/overview` against disposable SQLite databases. Each run used a fixed clock and asset version, a signed-in user, four warm-up requests, then five samples of `GC.stat(:total_allocated_objects)` around one request. The table gives the medians. Each set of five spanned at most two objects. Query counts came from a separate request excluding cache hits.

The original controller at `3c3f88f` and the final controller each ran on both seeds in an exclusive machine turn. The first candidate cleared the 10% threshold on both sizes. The final comparison met the target of at most 30,000 objects on the larger input. Further costs on the page were outside this measurement.

## Response checks

Each database contained a populated product, a second product and an empty product. Inputs included all five sentiments, unclassified items, irrelevant items, tied notable-item scores, future arrivals, and rows one microsecond either side of local midnight. Each product was requested in five time zones, including UTC, Kathmandu and Lord Howe. An independent count from the seeded rows checked each day's totals and sentiment bins. Hashes of the complete responses also checked prop and list ordering.

SQLite rounds fractional seconds in its date function. The query truncates to whole seconds before applying the UTC offset that was in effect at arrival. This preserves the local date immediately before midnight. Future days contribute to overall totals, and a missing sentiment contributes only to the count of all items.
