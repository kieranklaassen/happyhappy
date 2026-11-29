module Slack
  # Block Kit payload for the one daily overview of every product, posted to the
  # Settings Slack channel: who wrote in, how they feel per product, who needs
  # someone at Every (actionability), unusual activity worded by polarity, and
  # standout praise. A day with no items says it was quiet.
  #
  #   Slack::OverviewMessage.new(Date.new(2026, 9, 24), time_zone: "America/Los_Angeles").to_h # => { text:, blocks: }
  class OverviewMessage
    include Formatting
    include AnomalyWording

    ATTENTION_COUNT = 5
    PRAISE_COUNT = 3
    ANOMALY_COUNT = 8
    POLARITY_ORDER = { "negative" => 0, "positive" => 1, "neutral" => 2 }.freeze

    def initialize(date, time_zone:)
      @date = date
      @window = date.in_time_zone(time_zone).all_day
    end

    def to_h
      { text: title, blocks: items.none? ? quiet_blocks : busy_blocks }
    end

    private

    def title
      "happyhappy daily overview for #{@date.to_fs(:long)}"
    end

    def quiet_blocks
      [
        section("*#{escape(title)}*\nQuiet day: no new customer feedback."),
        (section("*Unusual activity*\n#{anomalies_text}") if anomalies.any?)
      ].compact
    end

    def busy_blocks
      [
        section("*#{escape(title)}*\n#{pluralize(items.count, "item")} with new customer messages\n#{sentiment_text}"),
        section("*By product*\n#{products_text}"),
        section("*Needs attention*\n#{attention_text}"),
        section("*Unusual activity*\n#{anomalies_text}"),
        section("*Standout praise*\n#{praise_text}"),
        context(handled_text)
      ]
    end

    # Relevant items with at least one customer message received in the window.
    def items
      @items ||= Item.relevant.where(id: Message.from_customers.where(occurred_at: @window).select(:item_id))
    end

    def sentiment_text
      counts = items.group(:sentiment).count
      Item.sentiments.keys.map { |sentiment| "#{sentiment.humanize}: #{counts.fetch(sentiment, 0)}" }.join("  |  ")
    end

    # One line per product with items, most items first, then the products with none.
    def products_text
      totals = count_by_product(items)
      complaints = count_by_product(items.complaint)
      praise = count_by_product(items.praise)
      act_now = count_by_product(items.merge(Item.needing_attention).where(actionability_band: "act_now"))
      busy_ids = totals.keys.compact
      names = Product.where(id: busy_ids).pluck(:id, :name).to_h

      lines = totals.sort_by { |id, total| [ -total, names[id].to_s ] }.map do |id, total|
        product_line(names[id], total:, complaints: complaints[id], praise: praise[id], act_now: act_now[id])
      end
      [ *lines, quiet_products_line(busy_ids) ].compact.join("\n")
    end

    # A product with no matching items has no entry, so looking it up gives nil, never zero.
    def count_by_product(scope)
      scope.group(:product_id).count
    end

    def product_line(name, total:, complaints:, praise:, act_now:)
      counts = [
        pluralize(total, "item"),
        (pluralize(complaints, "complaint") if complaints),
        ("#{praise} praise" if praise),
        ("#{act_now} act now" if act_now)
      ].compact
      "*#{escape(name || "No product")}*: #{counts.join(" · ")}"
    end

    def quiet_products_line(busy_ids)
      names = Product.active.where.not(id: busy_ids).order(:name).pluck(:name)
      "Quiet: #{names.map { |name| escape(name) }.join(", ")}" if names.any?
    end

    # The customers who most need someone at Every, act-now first, as of posting:
    # an item handled here or closed or snoozed in Intercom is left out.
    def attention_text
      scope = items.merge(Item.needing_attention).where(actionability_band: Actionability::ACTIONABLE_BANDS)
        .order(Arel.sql("CASE actionability_band WHEN 'act_now' THEN 0 ELSE 1 END"))
        .merge(Item.by_actionability).includes(:product).limit(ATTENTION_COUNT)
      lines = scope.map do |item|
        band = item.actionability_band == "act_now" ? "act now" : "should reply"
        "#{link(item_url(item), customer_handle(item))} · #{escape(item.product&.name || "No product")} " \
          "(#{band}, #{percent(item.actionability)})\n#{quote(latest_body(item))}"
      end
      lines.presence&.join("\n") || "Nothing waiting on us."
    end

    # Live spikes that touch the day, across all sources (the per-source rows
    # repeat them), bad news first, leaving out resolved incidents. Windows are
    # half-open, so one ending at the day's start belongs to the day before.
    def anomalies
      @anomalies ||= DetectedAnomaly.where(historical: false, source_id: nil, resolved_at: nil)
        .where(window_start: ...@window.end)
        .where("anomalies.window_end > ?", @window.begin)
        .includes(:product, :source).to_a
        .sort_by { |anomaly| [ POLARITY_ORDER.fetch(anomaly.polarity, 3), -anomaly.strength, -anomaly.z_score ] }
        .first(ANOMALY_COUNT)
    end

    def anomalies_text
      anomalies.map { |anomaly| anomaly_line(anomaly) }.presence&.join("\n") || "Nothing unusual."
    end

    def praise_text
      lines = items.praise.order(sentiment_probability: :desc).includes(:product).limit(PRAISE_COUNT).map do |item|
        "#{link(item_url(item), customer_handle(item))} · #{escape(item.product&.name || "No product")}\n#{quote(latest_body(item))}"
      end
      lines.presence&.join("\n") || "None"
    end

    def latest_body(item)
      Message.quotable(item.messages.from_customers.where(occurred_at: @window))&.body
    end

    def handled_text
      count = ItemEvent.reported.where(actor_type: "Agent", created_at: @window)
        .where("json_extract(item_events.data, '$.status') = ?", "handled")
        .distinct.count(:item_id)
      count.zero? ? "Agents handled nothing." : "Agents handled #{pluralize(count, "item")}."
    end

    def pluralize(count, noun)
      "#{count} #{noun.pluralize(count)}"
    end
  end
end
