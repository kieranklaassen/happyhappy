# Group dashboard items by product before counting people

The dashboard's `scene,today` poll allocated 9–13% fewer Ruby objects on two seeded SQLite databases. Each poll still issued five SQL queries. All 108 distinct partial-reload responses matched the original bytes.

| Database | Range | Relevant items in window | Objects before | Objects after | Reduction |
| --- | --- | ---: | ---: | ---: | ---: |
| Selection | 24h | 973 | 32,341 | 28,806 | 10.9% |
| Selection | 7d | 2,751 (2,000 read) | 55,972 | 48,514 | 13.3% |
| Holdout | 24h | 484 | 19,696 | 17,891 | 9.2% |
| Holdout | 7d | 1,380 | 40,375 | 35,137 | 13.0% |

Loading the items and preloading their products accounted for 15,693 objects on the original 24h poll and 31,500 on the 7d poll. The scene needs each product's name, retirement status and mood threshold for the whole group. Looking up the distinct products once lets it group the selected items without populating a product association on each item. Within each group, the first thread for an author is still the most recent.

The other version tried `pluck` with a named data object for each row and the same product-first grouping. The estimate was a 5–20% reduction. Despite eliminating all `Item` instances, this version increased allocations to 33,612 on the 24h poll and 61,065 on the 7d poll. Rails casts every requested column during `pluck`, including timestamps for people outside the drawing limit. The retained version keeps the existing column selection and lazy attribute casting.

## Measurement

The baseline was `138130736c08db3463299f147ac1bb0dc710c3f3`. The benchmark sent signed-in Rails integration requests to `/?range=24h` and `/?range=7d` with the Inertia partial component `home/index` and partial data `scene,today`. It fixed the clock and asset version and set logging to WARN. Each side had four warmup requests followed by five measurements of `GC.stat(:total_allocated_objects)` with GC disabled during the request. Query counting ran separately and excluded cache hits. The [earlier poll report](home-poll-cost-report.md#how-it-was-measured) includes the request headers and runner instructions.

Three interleaved before/after pairs per database gave identical five-request medians in every pair. Both databases cleared the 5% threshold for both windows. The selection database had 2,850 items and the holdout used a different seed and 1,430 items. Wall time and production traffic were outside this measurement.

Each database supplied 54 byte comparisons across three range values, six product choices and three combinations of `scene` and `today`. Cases included product and default thresholds, retired and missing products, missing classification values, normalized and anonymous authors, handled complaints, both caps, timestamp ties and excerpts from the latest customer or unknown-author message. Clearing every displayed excerpt changed the response digest. The focused MoodScene suite passed all 19 tests and 68 assertions.
