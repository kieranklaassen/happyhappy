# Hand-written props for a feed search (U25): the ranked items, the search chips, and the Smart run.
# The methods that search are called from prop lambdas, so each runs only when Inertia asks for its prop.
module ItemSearchProps
  extend ActiveSupport::Concern
  include ItemProps

  private

  def search_item_rows(query)
    ids = keystroke_result(query).records.map(&:id)
    rows = item_rows(Item.where(id: ids)).index_by { |row| row[:id] }
    ids.filter_map { |id| rows[id] }
  end

  def search_props(query)
    result = keystroke_result(query)
    {
      query: params[:q].to_s,
      chips: result.chips,
      relaxed_labels: result.relaxed_labels,
      relaxed_notice: result.relaxed_notice,
      removed: removed_chips,
      invite_row: result.invite_row,
      encoding_status: result.encoding_status,
      explicit_action: result.explicit_action,
      run_id: smart_run_id
    }
  end

  # Bucket ids load through the feed filters again, so a run can never show
  # an item the searcher's scope has since dropped.
  def smart_props(query)
    return unless smart_run_id

    smart = FeedSearch.find_run(smart_run_id, user: Current.user).to_h
    visible = query.call.where(id: smart[:buckets].values.flatten.pluck(:id))
    rows = item_rows(visible).index_by { |row| row[:id] }
    buckets = smart[:buckets].transform_values do |entries|
      entries.filter_map { |entry| rows[entry[:id].to_i]&.merge(score: entry[:score]) }
    end
    smart.slice(:run_id, :status, :reserved_slots, :paused, :pending, :collapsed, :no_strong_matches).merge(buckets: buckets)
  end

  # One search for the request, shared by the items and the chips.
  def keystroke_result(query)
    @keystroke_result ||= FeedSearch.keystroke(params[:q], user: Current.user, filters: query.filters, suppressed: removed_chips)
  end

  def removed_chips
    Array(params[:removed]).map(&:to_s)
  end

  def smart_run_id
    params[:run_id].presence
  end
end
