# Filters the item feed. The team feed (ItemsController) and the MCP tools share it, so both see the
# same items for the same filters.
#
#   ItemsQuery.new(product: "cora", sentiment: "complaint", range: "7d").call  # => Item relation
#   ItemsQuery.from_params(params)                                          # request params, extra keys ignored
#
# Every filter is optional and a blank value means "no filter". List filters take one value or an array
# and match any of them.
#
#   product       product id or slug, or "none" for items with no product (list)
#   sentiment     complaint, praise, question, neutral (list)
#   category      category id or name (list)
#   status        new, claimed, in_progress, handled, dismissed (list)
#   source        source id (list)
#   source_kind   slack, discord, intercom, email, x, custom (list)
#   range         last message within 24h, 7d, 30d, or 90d
#   since, until  last message at or after / before an ISO 8601 time
#   needs_review  true for items flagged for human review
#   overdue       true for claimed items past the report-back window
#   relevance     relevant (default), not_relevant, or all
#   anomaly       "active" for items behind any active anomaly, or one anomaly id
#   actionability act_now, should_reply, fyi, noise (list); asking for noise widens the default relevance
#   min_actionability  items scoring at least this, from 0 to 1
#   sort          recent (default, most recent message first) or actionability (most actionable first)
#
# Results are ordered by `sort`. Unknown filters and invalid values raise InvalidFilter
# at construction, so callers can report the problem instead of silently widening the feed.
class ItemsQuery
  class InvalidFilter < ArgumentError
    attr_reader :filter

    def initialize(filter, message)
      @filter = filter
      super("#{filter}: #{message}")
    end
  end

  LIST_FILTERS = %i[product sentiment category status source source_kind actionability].freeze
  SCALAR_FILTERS = %i[range since until needs_review overdue relevance anomaly min_actionability sort].freeze
  FILTERS = (LIST_FILTERS + SCALAR_FILTERS).freeze
  RANGES = { "24h" => 24.hours, "7d" => 7.days, "30d" => 30.days, "90d" => 90.days }.freeze
  RELEVANCE = %w[relevant not_relevant all].freeze
  SORTS = %w[recent actionability].freeze
  NO_PRODUCT = "none"
  ACTIVE_ANOMALIES = "active"
  TRUE_VALUES = [ true, "true", "1" ].freeze
  FALSE_VALUES = [ false, "false", "0" ].freeze
  # Filters whose value is compared with one column as it is.
  COLUMNS = { sentiment: :sentiment, status: :status, source: :source_id, source_kind: :source_kind,
              actionability: :actionability_band, needs_review: :needs_review, overdue: :overdue }.freeze
  private_constant :COLUMNS

  def self.from_params(params)
    new(**params.permit(*SCALAR_FILTERS, *LIST_FILTERS, **LIST_FILTERS.index_with { [] }).to_h.symbolize_keys)
  end

  # The filters that will be applied, normalized: lists are arrays of strings, flags are true, blanks are
  # dropped, and relevance is always present.
  attr_reader :filters

  def initialize(**filters)
    unknown = filters.keys.map(&:to_sym) - FILTERS
    raise InvalidFilter.new(unknown.first, "is not a filter") if unknown.any?

    @filters = normalize(filters.transform_keys(&:to_sym))
  end

  def call
    scope = filters[:sort] == "actionability" ? Item.by_actionability : Item.recent_first
    scope = by_relevance(scope)
    scope = scope.where(column_conditions)
    scope = by_product(scope, filters[:product]) if filters[:product]
    scope = by_category(scope, filters[:category]) if filters[:category]
    scope = scope.where(actionability: filters[:min_actionability]..) if filters[:min_actionability]
    scope = by_last_message(scope)
    scope = scope.where(id: anomaly_item_ids) if filters[:anomaly]
    scope
  end

  private

  # Keys are in the order `filters` lists them, and values are checked in that order, so the first invalid one
  # is the one reported. Relevance is last because its default depends on the other filters.
  def normalize(raw)
    normalized = {
      **normalize_lists(raw),
      range: if_present(raw[:range]) { |value| validate_range(value) },
      since: if_present(raw[:since]) { |value| parse_time(:since, value) },
      until: if_present(raw[:until]) { |value| parse_time(:until, value) },
      needs_review: flag(:needs_review, raw[:needs_review]),
      overdue: flag(:overdue, raw[:overdue]),
      anomaly: if_present(raw[:anomaly]) { |value| validate_anomaly(value) },
      min_actionability: if_present(raw[:min_actionability]) { |value| parse_score(value) },
      sort: if_present(raw[:sort]) { |value| validate_sort(value) }
    }.compact
    normalized[:relevance] = validate_relevance(raw[:relevance].presence || default_relevance(normalized))
    normalized
  end

  def normalize_lists(raw)
    LIST_FILTERS.each_with_object({}) do |name, lists|
      values = Array(raw[name]).map { |value| value.to_s.strip }.compact_blank.uniq
      lists[name] = validate_list(name, values) if values.any?
    end
  end

  def if_present(value)
    yield value if value.present?
  end

  def validate_list(name, values)
    allowed = { sentiment: Item.sentiments.values, status: Item.statuses.values, source_kind: Source.kinds.values,
                actionability: Actionability::BANDS }[name]
    if allowed
      invalid = values - allowed
      raise InvalidFilter.new(name, "#{invalid.first.inspect} is not one of #{allowed.join(', ')}") if invalid.any?
    elsif name == :source && (invalid = values.grep_v(/\A\d+\z/)).any?
      raise InvalidFilter.new(name, "#{invalid.first.inspect} is not a source id")
    end

    values
  end

  def validate_range(value)
    RANGES.key?(value.to_s) ? value.to_s : raise(InvalidFilter.new(:range, "must be one of #{RANGES.keys.join(', ')}"))
  end

  # Noise is exactly the items that are not relevant, so asking for it looks at every item.
  def default_relevance(normalized)
    Array(normalized[:actionability]).include?("noise") ? "all" : "relevant"
  end

  def validate_sort(value)
    SORTS.include?(value.to_s) ? value.to_s : raise(InvalidFilter.new(:sort, "must be one of #{SORTS.join(', ')}"))
  end

  def parse_score(value)
    score = Float(value.to_s)
    raise ArgumentError unless score.between?(0, 1)

    score
  rescue ArgumentError
    raise InvalidFilter.new(:min_actionability, "must be a number from 0 to 1")
  end

  def validate_relevance(value)
    RELEVANCE.include?(value.to_s) ? value.to_s : raise(InvalidFilter.new(:relevance, "must be one of #{RELEVANCE.join(', ')}"))
  end

  def validate_anomaly(value)
    value = value.to_s.strip
    return value if value == ACTIVE_ANOMALIES || value.match?(/\A\d+\z/)

    raise InvalidFilter.new(:anomaly, "must be #{ACTIVE_ANOMALIES} or an anomaly id")
  end

  def parse_time(name, value)
    value.is_a?(Time) ? value : Time.zone.iso8601(value.to_s)
  rescue ArgumentError
    raise InvalidFilter.new(name, "must be an ISO 8601 time")
  end

  # true, or nil when the flag is off and so not a filter.
  def flag(name, value)
    return if value.nil? || value == "" || FALSE_VALUES.include?(value)
    return true if TRUE_VALUES.include?(value)

    raise InvalidFilter.new(name, "must be true or false")
  end

  def column_conditions
    filters.slice(*COLUMNS.keys).transform_keys(COLUMNS)
  end

  def by_last_message(scope)
    start = range_start
    scope = scope.where(last_message_at: start..) if start
    scope = scope.where(last_message_at: ...filters[:until]) if filters[:until]
    scope
  end

  def range_start
    [ filters[:range] && RANGES.fetch(filters[:range]).ago, filters[:since] ].compact.max
  end

  def anomaly_item_ids
    anomalies = filters[:anomaly] == ACTIVE_ANOMALIES ? DetectedAnomaly.active : DetectedAnomaly.where(id: filters[:anomaly])
    anomalies.pluck(:item_ids).flatten.uniq
  end

  def by_relevance(scope)
    case filters[:relevance]
    when "relevant" then scope.where(relevant: true)
    when "not_relevant" then scope.where(relevant: false)
    else scope
    end
  end

  def by_product(scope, values)
    ids, slugs = values.without(NO_PRODUCT).partition { |value| value.match?(/\A\d+\z/) }
    matching = Item.where(product_id: ids).or(Item.where(product_id: Product.where(slug: slugs).select(:id)))
    matching = matching.or(Item.where(product_id: nil)) if values.include?(NO_PRODUCT)
    scope.and(matching)
  end

  def by_category(scope, values)
    ids, names = values.partition { |value| value.match?(/\A\d+\z/) }
    scope.and(Item.where(category_id: ids).or(Item.where(category_id: Category.where(name: names).select(:id))))
  end
end
