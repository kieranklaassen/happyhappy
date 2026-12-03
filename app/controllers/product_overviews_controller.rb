class ProductOverviewsController < InertiaController
  include ItemProps

  DAYS = 30
  NOTABLE_LIMIT = 3
  ANOMALY_LIMIT = 50

  def show
    product = Product.find_by(slug: params[:product_id]) || Product.find(params[:product_id])
    first_day = (DAYS - 1).days.ago.to_date
    items = product.items.relevant.where(created_at: first_day.beginning_of_day..)
    days, totals = arrival_counts(items, first_day..Date.current)

    render inertia: "products/overview", props: {
      product: product_props(product),
      days: days,
      totals: totals,
      notable_complaints: item_rows(items.complaint.order(anger_probability: :desc, id: :desc).limit(NOTABLE_LIMIT)),
      notable_praise: item_rows(items.praise.order(sentiment_probability: :desc, id: :desc).limit(NOTABLE_LIMIT)),
      products: Product.ordered.map { |other| product_props(other) },
      anomalies: product.anomalies.includes(:source).where(window_end: first_day.beginning_of_day..)
        .recent_first.limit(ANOMALY_LIMIT).map(&:to_props)
    }
  end

  private

  def arrival_counts(items, dates)
    empty_counts = Item.sentiments.values.index_with(0).merge("total" => 0)
    totals = empty_counts.dup
    days = dates.map(&:iso8601).index_with { |date| { date: date }.merge(empty_counts) }

    items.group(local_arrival_date(dates), :sentiment).count.each do |(date, sentiment), count|
      [ totals, days[date] ].compact.each do |counts|
        counts["total"] += count
        counts[sentiment] += count if sentiment
      end
    end
    [ days.values, totals ]
  end

  def local_arrival_date(dates)
    # Past this UTC midnight, every local date is beyond the chart. Keep those rows in totals.
    cutoff = (dates.last + 2).to_time(:utc)
    start = dates.first.beginning_of_day
    transitions = Time.zone.tzinfo.transitions_up_to(cutoff, start)
    offset = transitions.reduce(start.utc_offset) do |earlier_offset, transition|
      Arel::Nodes::Case.new.when(Item.arel_table[:created_at].gteq(transition.at.to_time))
        .then(transition.offset.observed_utc_offset).else(earlier_offset)
    end

    # SQLite rounds fractional seconds in date(); discard them before applying the zone offset.
    Arel.sql("CASE WHEN created_at < ? THEN date(substr(created_at, 1, 19), (?) || ' seconds') END", cutoff, offset)
  end
end
