require "test_helper"

class ItemsQueryTest < ActiveSupport::TestCase
  include AnomalyHelper

  def results(**filters)
    ItemsQuery.new(**filters).call.to_a
  end

  test "with no filters returns relevant items, most recent first" do
    items = results

    assert_equal Item.relevant.recent_first.to_a, items
    assert_not_includes items, items(:not_relevant_slack)
  end

  test "filters by actionability band and score, and sorts by actionability" do
    items(:angry_slack).update!(actionability: 0.95, actionability_band: "act_now")
    items(:claimed_intercom).update!(actionability: 0.6, actionability_band: "should_reply")
    items(:praise_discord).update!(actionability: 0.1, actionability_band: "fyi")

    assert_equal [ items(:angry_slack) ], results(actionability: "act_now")
    assert_equal [ items(:angry_slack), items(:claimed_intercom) ].to_set, results(min_actionability: "0.5").to_set
    sorted = results(sort: "actionability")
    assert_equal [ items(:angry_slack), items(:claimed_intercom), items(:praise_discord) ], sorted.first(3)
  end

  test "asking for noise looks past the default relevance" do
    items(:not_relevant_slack).update!(actionability: 0.02, actionability_band: "noise")

    assert_equal [ items(:not_relevant_slack) ], results(actionability: "noise")
    assert_empty results(actionability: "noise", relevance: "relevant")
  end

  test "an unknown band, sort, or score is an invalid filter" do
    assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(actionability: "urgent") }
    assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(sort: "angriest") }
    assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(min_actionability: "2") }
  end

  test "filtering by product and complaint returns only matching items" do
    items = results(product: products(:cora).id, sentiment: "complaint")

    assert_equal [ items(:angry_slack), items(:claimed_intercom) ], items
  end

  test "product accepts a slug and a list" do
    assert_equal [ items(:praise_discord) ], results(product: "spiral")
    assert_equal [ items(:needs_review_x), items(:praise_discord) ].to_set,
      results(product: [ "spiral", products(:sparkle).id.to_s ]).to_set
  end

  test "product none returns items with no product" do
    items(:angry_slack).update!(product: nil)

    assert_equal [ items(:angry_slack) ], results(product: "none")
  end

  test "filters by category id or name, status, and source" do
    assert_equal [ items(:claimed_intercom) ], results(category: categories(:billing).id)
    assert_equal [ items(:claimed_intercom) ], results(category: "billing")
    assert_equal [ items(:handled_email) ], results(status: "handled")
    assert_equal [ items(:praise_discord) ], results(source: sources(:discord_spiral).id)
    assert_equal [ items(:angry_slack), items(:retired_product_slack) ], results(source_kind: "slack")
  end

  test "filters by time range preset and explicit bounds" do
    assert_equal [ items(:needs_review_x), items(:angry_slack), items(:claimed_intercom) ], results(range: "24h")
    assert_includes results(range: "7d"), items(:handled_email)
    assert_equal [ items(:praise_discord) ],
      results(since: 26.hours.ago.iso8601, until: 20.hours.ago.iso8601)
  end

  test "time bounds accept times as well as ISO 8601 text" do
    assert_equal [ items(:praise_discord) ], results(since: 26.hours.ago, until: 20.hours.ago)
  end

  test "filters by needs review and overdue" do
    items(:claimed_intercom).update!(overdue: true)

    assert_equal [ items(:needs_review_x) ], results(needs_review: "true")
    assert_equal [ items(:claimed_intercom) ], results(overdue: true)
  end

  test "not relevant items are hidden by default and shown with the relevance filter" do
    assert_not_includes results, items(:not_relevant_slack)
    assert_equal [ items(:not_relevant_slack) ], results(relevance: "not_relevant")
    assert_includes results(relevance: "all"), items(:not_relevant_slack)
    assert_equal Item.count, results(relevance: "all").size
  end

  test "blank filters are ignored" do
    assert_equal results, results(product: "", sentiment: nil, status: [ "" ], range: "", needs_review: "0")
  end

  test "filters reports the normalized filters that were applied" do
    query = ItemsQuery.new(product: "cora", sentiment: "complaint", needs_review: "1", status: "", range: "7d")

    assert_equal({ product: [ "cora" ], sentiment: [ "complaint" ], range: "7d", needs_review: true, relevance: "relevant" },
      query.filters)
  end

  test "from_params reads the known filters from request parameters and ignores the rest" do
    params = ActionController::Parameters.new(sentiment: "praise", product: [ "spiral" ], page: "2", controller: "items")

    assert_equal [ items(:praise_discord) ], ItemsQuery.from_params(params).call.to_a
  end

  test "invalid values raise InvalidFilter naming the filter" do
    { sentiment: "furious", status: "open", range: "1y", relevance: "some", since: "yesterday", source: "7x",
      needs_review: "maybe" }.each do |filter, value|
      error = assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(filter => value) }
      assert_equal filter, error.filter
      assert_match filter.to_s, error.message
    end
  end

  test "unknown filters raise InvalidFilter" do
    error = assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(colour: "red") }

    assert_equal :colour, error.filter
  end

  test "anomaly narrows to the items behind active anomalies, or behind one anomaly" do
    active = create_anomaly!(item_ids: [ items(:angry_slack).id, items(:claimed_intercom).id ])
    ended = create_anomaly!(item_ids: [ items(:praise_discord).id ], status: :ended, ended_at: Time.current)

    assert_equal [ items(:angry_slack), items(:claimed_intercom) ], results(anomaly: "active")
    assert_equal [ items(:praise_discord) ], results(anomaly: ended.id.to_s)
    assert_equal [ items(:angry_slack) ], results(anomaly: active.id, sentiment: "complaint", source_kind: "slack")
    assert_empty results(anomaly: "0")
  end

  test "an anomaly filter that is neither active nor an id is invalid" do
    error = assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(anomaly: "spiky") }
    assert_equal :anomaly, error.filter
  end

  test "every filter narrows the feed when combined with the others" do
    item = items(:angry_slack)
    item.update!(actionability: 0.9, actionability_band: "act_now", category: categories(:billing), status: "claimed",
      needs_review: true, overdue: true, last_message_at: 2.hours.ago)
    anomaly = create_anomaly!(item_ids: [ item.id ])
    matching = { product: "cora", sentiment: "complaint", category: "billing", status: "claimed", source: item.source_id,
      source_kind: "slack", actionability: "act_now", range: "24h", since: 3.hours.ago, until: 1.hour.ago,
      needs_review: true, overdue: true, anomaly: anomaly.id, min_actionability: "0.5", sort: "actionability",
      relevance: "relevant" }
    assert_equal ItemsQuery::FILTERS.to_set, matching.keys.to_set
    assert_equal [ item ], results(**matching)

    { product: "spiral", sentiment: "praise", category: "none such", status: "new", source: "0", source_kind: "email",
      actionability: "fyi", since: 1.hour.ago, until: 3.hours.ago, anomaly: "0", min_actionability: "0.95",
      relevance: "not_relevant" }.each do |filter, value|
      assert_empty results(**matching, filter => value), "#{filter} did not narrow the feed"
    end

    item.update!(needs_review: false)
    assert_empty results(**matching)
    item.update!(needs_review: true, overdue: false)
    assert_empty results(**matching)
    item.update!(overdue: true, last_message_at: 26.hours.ago)
    assert_empty results(**matching, since: nil, until: nil)
    assert_empty results(**matching, since: 30.hours.ago, until: nil), "the later of range and since applies"
    assert_equal [ item ], results(**matching, range: nil, since: 30.hours.ago)
  end

  # Invalid values in the order they are reported, which is also the key order of `filters`.
  INVALID_IN_REPORTING_ORDER = { sentiment: "furious", status: "open", source: "7x", source_kind: "fax",
    actionability: "urgent", range: "1y", since: "yesterday", until: "tomorrow", needs_review: "maybe", overdue: "maybe",
    anomaly: "spiky", min_actionability: "2", sort: "angriest", relevance: "some" }.freeze

  test "with two invalid filters the one earlier in the reporting order is reported, whatever order they are given in" do
    INVALID_IN_REPORTING_ORDER.to_a.combination(2) do |first, second|
      error = assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(**[ second, first ].to_h) }
      assert_equal first.first, error.filter, "given #{second.first} and #{first.first}"
    end
  end

  test "an unknown filter is reported before an invalid value" do
    error = assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(sentiment: "furious", colour: "red") }

    assert_equal "colour: is not a filter", error.message
  end

  test "filters lists its keys in a fixed order, whatever order they are given in" do
    valid = { product: "cora", sentiment: "complaint", category: "billing", status: "new", source: "1",
      source_kind: "slack", actionability: "fyi", range: "7d", since: 2.days.ago, until: 1.day.ago, needs_review: true,
      overdue: true, anomaly: "active", min_actionability: "0.5", sort: "recent", relevance: "all" }

    assert_equal valid.keys, ItemsQuery.new(**valid.to_a.reverse.to_h).filters.keys
  end

  test "blank and false values are left out of filters" do
    [ nil, "", "  ", [], false ].each do |blank|
      scalars = ItemsQuery::FILTERS - %i[needs_review overdue]
      scalars -= ItemsQuery::LIST_FILTERS if blank == false
      assert_equal({ relevance: "relevant" }, ItemsQuery.new(**scalars.index_with { blank }).filters, blank.inspect)
    end
    [ nil, "", false, "false", "0" ].each do |off|
      assert_equal({ relevance: "relevant" }, ItemsQuery.new(needs_review: off, overdue: off).filters, off.inspect)
    end
  end

  test "a flag refuses a blank that is not empty text" do
    [ "  ", [] ].each do |value|
      error = assert_raises(ItemsQuery::InvalidFilter) { ItemsQuery.new(overdue: value) }
      assert_equal "overdue: must be true or false", error.message
    end
  end
end
