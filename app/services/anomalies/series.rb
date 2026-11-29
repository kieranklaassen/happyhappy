module Anomalies
  # Buckets customer messages on relevant items into consecutive windows, per product and per product
  # plus source, and turns each bucket into one point per metric:
  #
  #   volume           messages in the window
  #   complaint_share  complaints among messages with a sentiment
  #   mean_anger       mean anger among classified messages
  #   mood_share       share of customers (latest message each) in one mood, one line per mood
  #   category_volume  messages in one category, one line per category
  #
  # Count metrics have a point for every window; ratio metrics carry the denominator in `count` and a
  # nil value when it is zero. `first_index` is the first window with any message for the product and
  # source, so windows before a source existed are never treated as a quiet baseline.
  #
  #   Anomalies::Series.new(windows: [[start, end], ...], granularity: "hour").lines
  class Series
    Line = Data.define(:product_id, :source_id, :granularity, :metric, :dimension, :points, :first_index) do
      def count_metric?
        metric.in?(COUNT_METRICS)
      end
    end
    Point = Data.define(:window_start, :window_end, :value, :count, :item_ids)

    COUNT_METRICS = %w[volume category_volume].freeze
    NO_ITEMS = [].freeze

    COLUMNS = {
      occurred_at: "messages.occurred_at",
      source_id: "messages.source_id",
      item_id: "messages.item_id",
      anger: "messages.anger_probability",
      classified_at: "messages.classified_at",
      product_id: "items.product_id",
      category_id: "items.category_id",
      item_sentiment: "items.sentiment",
      item_confidence: "items.sentiment_probability",
      email: "items.author_email",
      handle: "items.author_handle",
      name: "items.author_name",
      source_kind: "items.source_kind",
      escalation_threshold: "products.escalation_threshold",
      answer_sentiment: Arel.sql("json_extract(messages.classification_answers, '$.sentiment.choice')"),
      answer_confidence: Arel.sql("json_extract(messages.classification_answers, '$.sentiment.confidence')")
    }.freeze

    # One plucked message. Its own answer sets the sentiment; without a known one the item's does.
    Row = Struct.new(*COLUMNS.keys) do
      def sentiment
        answered? ? answer_sentiment : item_sentiment
      end

      def mood(furious_default:)
        return Mood::PENDING unless classified_at

        Mood.for(sentiment:, anger:, sentiment_probability: answered? ? answer_confidence : item_confidence,
          furious_at: escalation_threshold || furious_default)
      end

      # The same person across threads, matching MoodScene: email first, then a handle within its source kind.
      def customer_key
        if email.present? then "email:#{email.strip.downcase}"
        elsif handle.present? then "#{source_kind}:#{handle.strip.downcase}"
        elsif name.present? then "#{source_kind}:name:#{name.strip.downcase}"
        else "item:#{item_id}"
        end
      end

      private

      def answered?
        Item.sentiments.key?(answer_sentiment)
      end
    end

    # The messages of one window. Each metric method returns [ value, count, item_ids ], or nil for a blank point.
    Bucket = Struct.new(:items, :complaint_items, :sentiments, :angers, :angry_items, :categories, :customers) do
      def self.blank
        new([], [], 0, [], [], {}, {})
      end

      # Add messages oldest first, so each customer's last write is their latest mood.
      def add(row, mood:, customer:)
        items << row.item_id
        (categories[row.category_id] ||= []) << row.item_id if row.category_id
        customers[customer] = [ mood, row.item_id ] unless mood == Mood::PENDING
        return unless row.classified_at

        add_sentiment(row.sentiment, row.item_id)
        add_anger(row.anger, row.item_id)
      end

      def volume
        [ items.size, items.size, items.reverse ]
      end

      def complaint_share
        [ ratio(complaint_items.size, sentiments), sentiments, complaint_items.reverse ]
      end

      def mean_anger
        angriest_first = angry_items.sort_by { |anger, _| -anger }.map(&:last)
        [ ratio(angers.sum, angers.size), angers.size, angriest_first ]
      end

      def mood_share(mood)
        in_mood = items_by_mood.fetch(mood, NO_ITEMS)
        [ ratio(in_mood.size, customers.size), customers.size, in_mood ]
      end

      def category_volume(category_id)
        in_category = categories[category_id]
        [ in_category.size, in_category.size, in_category.reverse ] if in_category
      end

      def moods
        customers.values.map(&:first)
      end

      private

      def add_sentiment(sentiment, item_id)
        return unless sentiment

        self.sentiments += 1
        complaint_items << item_id if sentiment == "complaint"
      end

      def add_anger(anger, item_id)
        return unless anger

        angers << anger
        angry_items << [ anger, item_id ] if anger >= Mood::GRUMPY_ANGER
      end

      # Memoized: call only after every message has been added.
      def items_by_mood
        @items_by_mood ||= customers.values.reverse.each_with_object({}) do |(mood, item_id), items|
          (items[mood] ||= []) << item_id
        end
      end

      def ratio(numerator, denominator)
        denominator.zero? ? nil : numerator.to_f / denominator
      end
    end

    def initialize(windows:, granularity:)
      @windows = windows
      @granularity = granularity
      @ends = windows.map(&:last)
    end

    def lines
      bucket_messages.flat_map do |(product_id, source_id), by_window|
        metric_lines(by_window, product_id:, source_id:, first_index: by_window.keys.min)
      end
    end

    private

    def rows
      Message.from_customers.joins(item: :product).merge(Item.relevant)
        .where(occurred_at: @windows.first.first...@windows.last.last)
        .order(:occurred_at, :id).pluck(*COLUMNS.values)
    end

    def bucket_messages
      buckets = Hash.new { |hash, key| hash[key] = Hash.new { |inner, index| inner[index] = Bucket.blank } }
      furious_default = Setting.current.escalation_threshold

      rows.each do |values|
        row = Row.new(*values)
        index = @ends.bsearch_index { |window_end| window_end > row.occurred_at }
        next unless index

        mood = row.mood(furious_default:)
        customer = row.customer_key
        [ nil, row.source_id ].each do |source_id|
          buckets[[ row.product_id, source_id ]][index].add(row, mood:, customer:)
        end
      end
      buckets
    end

    def metric_lines(by_window, **series)
      moods = (Mood::ALL + by_window.values.flat_map(&:moods)).uniq
      categories = by_window.values.flat_map { |bucket| bucket.categories.keys }.uniq.sort

      [
        line(by_window, "volume", **series, &:volume),
        line(by_window, "complaint_share", **series, &:complaint_share),
        line(by_window, "mean_anger", **series, &:mean_anger),
        *moods.map { |mood| line(by_window, "mood_share", mood, **series) { |bucket| bucket.mood_share(mood) } },
        *categories.map do |id|
          line(by_window, "category_volume", id.to_s, **series) { |bucket| bucket.category_volume(id) }
        end
      ]
    end

    def line(by_window, metric, dimension = nil, **series)
      points = blank_points(metric).dup
      by_window.each do |index, bucket|
        value, count, item_ids = yield(bucket)
        next unless item_ids

        window_start, window_end = @windows[index]
        points[index] = Point.new(window_start:, window_end:, value:, count:, item_ids: item_ids.uniq)
      end
      Line.new(**series, granularity: @granularity, metric:, dimension:, points:)
    end

    # Most windows have no messages, so every line shares the points for empty windows.
    def blank_points(metric)
      value = metric.in?(COUNT_METRICS) ? 0 : nil
      @blank_points ||= {}
      @blank_points[value] ||= @windows.map do |window_start, window_end|
        Point.new(window_start:, window_end:, value:, count: 0, item_ids: NO_ITEMS)
      end
    end
  end
end
