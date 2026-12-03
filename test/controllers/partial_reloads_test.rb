require "test_helper"

# What the pages send, and which queries they skip, when Inertia reloads only some of their props.
class PartialReloadsTest < ActionDispatch::IntegrationTest
  include AnomalyHelper

  OPTION_QUERIES = /ORDER BY "(products|categories|sources)"/

  test "a live reload sends the full page's scene and today without querying the other props" do
    sign_in_as users(:one)
    create_anomaly!

    freeze_time do
      unsent = /FROM "anomalies"|"retired_at" IS NULL/
      assert_equal 2, matching_queries(unsent) { get root_path, params: { range: "7d" } }.size
      full = inertia.props.to_h.as_json

      props = nil
      assert_empty matching_queries(unsent) { props = partial_reload(only: %w[scene today]) }

      assert_equal full.slice("scene", "today"), props.slice("scene", "today")
      assert_empty props.keys & %w[filters options anomalies]
    end
  end

  test "each dashboard prop reloads alone, and is left out alone, with the full page's value" do
    sign_in_as users(:one)
    create_anomaly!
    names = %w[scene today filters options anomalies]

    freeze_time do
      get root_path
      full = inertia.props.to_h.as_json.slice(*names)
      assert_equal names.sort, full.keys.sort

      names.each do |name|
        get root_path
        assert_equal full.slice(name), partial_reload(only: [ name ]).slice(*names)

        get root_path
        assert_equal full.except(name), partial_reload(except: [ name ]).slice(*names)
      end
    end
  end

  test "a reload that leaves out the scene and today reads no items" do
    sign_in_as users(:one)
    unsent = /FROM "items"|FROM "messages"/
    assert_not_empty matching_queries(unsent) { get root_path }

    assert_empty matching_queries(unsent) { partial_reload(only: %w[anomalies]) }
  end

  test "a live reload sends the feed and anomalies without querying the filter options" do
    sign_in_as users(:every_ana)
    create_anomaly!
    assert_equal 3, matching_queries(OPTION_QUERIES) { get items_path }.size
    full = inertia.props.to_h.as_json

    props = nil
    assert_empty matching_queries(OPTION_QUERIES) { props = partial_reload(only: %w[items anomalies]) }

    assert_equal full.slice("items", "anomalies"), props.slice("items", "anomalies")
    assert_not props.key?("options")
  end

  test "a Smart reload during search leaves the filter options alone, and options still reload on request" do
    sign_in_as users(:every_ana)
    get items_path, params: { q: "refund" }
    full = inertia.props.to_h.as_json
    props = nil
    assert_empty matching_queries(OPTION_QUERIES) { props = partial_reload(only: %w[smart]) }
    assert_not props.key?("options")

    get items_path, params: { q: "refund" }
    assert_equal full.fetch("options"), partial_reload(only: %w[options]).fetch("options")
  end

  test "the items and the chips of a search share one search, and a Smart reload runs none" do
    sign_in_as users(:every_ana)
    search = /item_search_documents/
    full = matching_queries(search) { get items_path, params: { q: "refund" } }
    both = matching_queries(search) { partial_reload(only: %w[items search]) }

    get items_path, params: { q: "refund" }
    one = matching_queries(search) { partial_reload(only: %w[items]) }
    assert_not_empty one
    assert_equal one.size, both.size
    assert_equal one.size, full.size

    get items_path, params: { q: "refund", run_id: "unknown" }
    assert_empty matching_queries(search) { partial_reload(only: %w[smart]) }
  end

  private

  # Repeats the last page request as an Inertia partial reload and returns the props it sent. Unlike the
  # gem's inertia_reload_only, it sends the asset version, without which the app answers 409.
  def partial_reload(only: nil, except: nil)
    page = inertia
    headers = { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest,
                "X-Inertia-Partial-Component" => page.component }
    headers["X-Inertia-Partial-Data"] = only.join(",") if only
    headers["X-Inertia-Partial-Except"] = except.join(",") if except
    get request.fullpath, headers: headers

    assert_response :success
    response.parsed_body.fetch("props").to_h
  end

  # Every query the block ran that matches. assert_no_queries_match ignores query cache hits, and in
  # tests the cache outlives a request, so it would miss a query the earlier page load also ran.
  def matching_queries(pattern, &block)
    queries = []
    count = ->(*, payload) { queries << payload[:sql] if pattern.match?(payload[:sql]) }
    ActiveSupport::Notifications.subscribed(count, "sql.active_record", &block)
    queries
  end
end
