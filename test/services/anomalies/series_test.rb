require "test_helper"

class Anomalies::SeriesTest < ActiveSupport::TestCase
  include AnomalyHelper

  setup do
    @windows = Anomalies::Detect.windows("hour", now: anomaly_now).last(3)
    @last = @windows.last.first
  end

  def lines
    Anomalies::Series.new(windows: @windows, granularity: "hour").lines
  end

  def line(metric, source: nil, dimension: nil, product: products(:cora))
    lines.find do |candidate|
      candidate.product_id == product.id && candidate.source_id == source&.id &&
        candidate.metric == metric && candidate.dimension == dimension
    end
  end

  test "builds every metric per product and per product plus source" do
    complaint = customer_message!(at: @last + 1.minute, sentiment: "complaint", anger: 0.9, category: categories(:bug),
      author: "ana")
    customer_message!(at: @last + 2.minutes, sentiment: "praise", anger: 0.1, author: "bo", source: sources(:intercom_inbox))
    customer_message!(at: @last + 3.minutes, sentiment: "question", anger: 0.2, author: "cy")

    volume = line("volume").points.last
    assert_equal 3, volume.value
    assert_equal 3, volume.item_ids.size

    complaints = line("complaint_share").points.last
    assert_in_delta 1.0 / 3, complaints.value
    assert_equal 3, complaints.count
    assert_equal [ complaint.item_id ], complaints.item_ids

    anger = line("mean_anger").points.last
    assert_in_delta 0.4, anger.value
    assert_equal [ complaint.item_id ], anger.item_ids

    furious = line("mood_share", dimension: "furious").points.last
    assert_in_delta 1.0 / 3, furious.value
    assert_equal 3, furious.count

    bugs = line("category_volume", dimension: categories(:bug).id.to_s).points.last
    assert_equal 1, bugs.value
    assert_equal [ complaint.item_id ], bugs.item_ids

    assert_equal 1, line("volume", source: sources(:intercom_inbox)).points.last.value
    assert_equal 2, line("volume", source: sources(:slack_community)).points.last.value
  end

  test "counts zero volume in empty windows and a nil ratio with no data" do
    customer_message!(at: @last + 1.minute)

    first = line("volume").points.first
    assert_equal 0, first.value
    assert_nil line("complaint_share").points.first.value
    assert_equal 2, line("volume").first_index
  end

  test "sparse messages leave empty windows blank and occupied windows in place" do
    first = @windows.first.first
    bug = customer_message!(at: first + 1.minute, sentiment: "complaint", anger: 0.9, category: categories(:bug), author: "ana")
    older = customer_message!(at: @last + 1.minute, sentiment: "praise", anger: 0.1, category: categories(:praise), author: "bo")
    newer = customer_message!(at: @last + 2.minutes, sentiment: "praise", anger: 0.1, category: categories(:praise), author: "cy")

    lines.each do |candidate|
      assert_equal @windows, candidate.points.map { |point| [ point.window_start, point.window_end ] },
        [ candidate.metric, candidate.dimension ].inspect
      empty = candidate.points.second
      assert_equal [ candidate.count_metric? ? 0 : nil, 0, [] ], [ empty.value, empty.count, empty.item_ids ]
    end

    assert_equal [ 1, 0, 0 ], line("category_volume", dimension: categories(:bug).id.to_s).points.map(&:value)
    praise = line("category_volume", dimension: categories(:praise).id.to_s).points
    assert_equal [ 0, 0, 2 ], praise.map(&:value)
    assert_equal [ 0, [] ], [ praise.first.count, praise.first.item_ids ]
    assert_equal [ 1, 0, 2 ], line("volume").points.map(&:count)
    assert_equal [ 1.0, nil, 0.0 ], line("mood_share", dimension: "furious").points.map(&:value)
    assert_equal [ 0.0, nil, 1.0 ], line("mood_share", dimension: "beaming").points.map(&:value)
    assert_equal [ [ bug.item_id ], [], [] ], line("mood_share", dimension: "furious").points.map(&:item_ids)
    assert_equal [ newer.item_id, older.item_id ], line("mood_share", dimension: "beaming").points.last.item_ids
  end

  test "each customer counts once, by their latest message in the window" do
    customer_message!(at: @last + 1.minute, sentiment: "complaint", anger: 0.95, author: "ana")
    customer_message!(at: @last + 5.minutes, sentiment: "praise", anger: 0.0, author: "ana")

    assert_equal 1, line("mood_share", dimension: "beaming").points.last.count
    assert_in_delta 1.0, line("mood_share", dimension: "beaming").points.last.value
    assert_in_delta 0.0, line("mood_share", dimension: "furious").points.last.value
  end

  test "leaves out unclassified messages from ratios, not relevant items, and items with no product" do
    customer_message!(at: @last + 1.minute, classified: false, sentiment: nil, anger: nil)
    customer_message!(at: @last + 2.minutes).item.update!(relevant: false)
    customer_message!(at: @last + 3.minutes, product: products(:cora)).item.update!(product: nil)

    assert_equal 1, line("volume").points.last.value
    assert_equal 0, line("complaint_share").points.last.count
  end

  test "an unknown mood becomes its own mood share" do
    customer_message!(at: @last + 1.minute, author: "ana")
    original = Mood.method(:for)
    Mood.define_singleton_method(:for) { |**| "relieved" }

    assert_in_delta 1.0, line("mood_share", dimension: "relieved").points.last.value
    assert_in_delta 0.0, line("mood_share", dimension: "beaming").points.last.value
  ensure
    Mood.define_singleton_method(:for, original)
  end

  test "counts customer messages and authors nobody has placed yet, never the team" do
    customer_message!(at: @last + 1.minute, author_role: "customer")
    customer_message!(at: @last + 2.minutes, author_role: "team")
    customer_message!(at: @last + 3.minutes, author_role: "unknown")

    assert_equal 2, line("volume").points.last.value
  end

  test "a message's own answer sets its mood, and an answer that is no sentiment falls back to the item's" do
    customer_message!(at: @last + 1.minute, sentiment: "praise", anger: 0.0, author: "ana",
      classification_answers: FakeClassifier.answers(sentiment: "complaint", anger: 0.0))
    customer_message!(at: @last + 2.minutes, sentiment: "complaint", anger: 0.0, author: "bo",
      classification_answers: FakeClassifier.answers(sentiment: "praise", sentiment_probability: 0.5, anger: 0.0))
    customer_message!(at: @last + 3.minutes, sentiment: "praise", anger: 0.0, author: "cy",
      classification_answers: FakeClassifier.answers(sentiment: "unheard_of", sentiment_probability: 0.5, anger: 0.0))

    shares = %w[grumpy content beaming].index_with { |mood| line("mood_share", dimension: mood).points.last.value }
    shares.each_value { |share| assert_in_delta 1.0 / 3, share }
    assert_in_delta 1.0 / 3, line("complaint_share").points.last.value
  end

  test "customers without a handle count once by email, then by name within a source kind, then per item" do
    identify = ->(minute, source: sources(:slack_community), **author) do
      customer_message!(at: @last + minute.minutes, source: source).item.update!(author_handle: nil, **author)
    end
    identify.(1, author_email: "Ana@example.com", author_name: "Ana")
    identify.(2, author_email: " ana@example.com", author_name: "Ana C", source: sources(:intercom_inbox))
    identify.(3, author_name: "Bo Billing")
    identify.(4, author_name: " bo billing ")
    identify.(5, author_name: "Bo Billing", source: sources(:intercom_inbox))
    identify.(6)
    identify.(7)

    assert_equal 5, line("mood_share", dimension: "meh").points.last.count
  end

  test "lines come product first, then per source, each in metric order with categories by id" do
    customer_message!(at: @last + 1.minute, category: categories(:praise))
    customer_message!(at: @last + 2.minutes, category: categories(:bug), source: sources(:intercom_inbox))

    all = lines
    assert_equal [ nil, sources(:slack_community).id, sources(:intercom_inbox).id ], all.map(&:source_id).uniq
    category_lines = [ categories(:praise).id, categories(:bug).id ].sort.map { |id| [ "category_volume", id.to_s ] }
    assert_equal [ [ "volume", nil ], [ "complaint_share", nil ], [ "mean_anger", nil ] ] +
      Mood::ALL.map { |mood| [ "mood_share", mood ] } + category_lines,
      all.select { |candidate| candidate.source_id.nil? }.map { |candidate| [ candidate.metric, candidate.dimension ] }
  end

  test "item ids are unique, newest first, and angriest first for anger" do
    older = customer_message!(at: @last + 1.minute, sentiment: "complaint", anger: 0.5, category: categories(:bug), author: "ana")
    newer = customer_message!(at: @last + 2.minutes, sentiment: "complaint", anger: 0.45, category: categories(:bug), author: "bo")
    cy = customer_message!(at: @last + 3.minutes, sentiment: "complaint", anger: 0.44, category: categories(:other), author: "cy")
    follow_up!(older, at: @last + 4.minutes, anger: 0.6)

    ids = [ older.item_id, newer.item_id ]
    assert_equal ids, line("category_volume", dimension: categories(:bug).id.to_s).points.last.item_ids
    assert_equal 3, line("category_volume", dimension: categories(:bug).id.to_s).points.last.value
    assert_equal ids, line("mean_anger").points.last.item_ids
    assert_equal 4, line("mean_anger").points.last.count
    assert_equal [ older.item_id, cy.item_id, newer.item_id ], line("volume").points.last.item_ids
    assert_equal [ older.item_id, cy.item_id, newer.item_id ], line("complaint_share").points.last.item_ids
  end

  test "furious follows the product's own escalation threshold, else the setting's" do
    customer_message!(at: @last + 1.minute, anger: 0.5)
    furious = -> { line("mood_share", dimension: "furious").points.last.value }

    products(:cora).update!(escalation_threshold: nil)
    Setting.current.update!(escalation_threshold: 0.6)
    assert_equal 0.0, furious.call
    products(:cora).update!(escalation_threshold: 0.4)
    assert_equal 1.0, furious.call
  end

  test "an unclassified message counts for volume and category but never for sentiment, anger, or mood" do
    first = customer_message!(at: @last + 1.minute, sentiment: "praise", anger: 0.0, category: categories(:bug))
    follow_up!(first, at: @last + 2.minutes, anger: 0.95, classified_at: nil)
    follow_up!(first, at: @last + 3.minutes, anger: nil)

    assert_equal 3, line("volume").points.last.value
    assert_equal 3, line("category_volume", dimension: categories(:bug).id.to_s).points.last.value
    assert_equal 2, line("complaint_share").points.last.count
    assert_equal [ 0.0, 1 ], line("mean_anger").points.last.then { |point| [ point.value, point.count ] }
    assert_equal 1.0, line("mood_share", dimension: "beaming").points.last.value
  end

  test "a classified message with neither sentiment nor anger keeps the customer's earlier mood" do
    first = customer_message!(at: @last + 1.minute, sentiment: nil, anger: 0.5)
    follow_up!(first, at: @last + 2.minutes, anger: nil)

    assert_equal [ 1.0, 1 ], line("mood_share", dimension: "grumpy").points.last.then { |point| [ point.value, point.count ] }
    assert_equal 0, line("complaint_share").points.last.count
  end

  test "every line of a kind shares its empty points" do
    customer_message!(at: @last + 1.minute, category: categories(:bug))

    lines.group_by(&:count_metric?).each_value do |group|
      assert_equal 1, group.map { |candidate| candidate.points.first.object_id }.uniq.size
    end
  end

  private

  def follow_up!(message, at:, anger:, classified_at: at)
    message.item.messages.create!(source: message.source, external_id: SecureRandom.uuid, body: "Again",
      occurred_at: at, anger_probability: anger, classified_at: classified_at)
  end
end
