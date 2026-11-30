module Anomalies
  # Finds spikes in every series (Anomalies::Series) for one granularity and keeps one DetectedAnomaly
  # row per spike:
  #
  # - Each scanned window with enough data trains the anomaly gem's Gaussian detector on the baseline
  #   windows before it. Epsilon is the detector's probability at mean + sensitivity * std, so the
  #   setting reads as a z-score, and a spike also needs MIN_LIFT above the mean so a flat baseline
  #   cannot turn a one-message wobble into an alert. Only upward spikes count.
  # - A spike opens a row, or extends the series' active row; the next normal window ends it. Rows
  #   already recorded for an overlapping window are reused, so rescans never duplicate.
  # - A spike whose window ended before the active window (default 7 days, typically backfilled
  #   history) is recorded as ended history and never alerts.
  # - A row that is new and still active after the scan sends the anomaly.detected webhook, and bad
  #   news joins or opens an incident (Incidents::Correlate).
  # - A resolved row (Incidents::Resolve) keeps its series quiet: spiking windows after it extend it
  #   silently, and only a spike after the next normal window opens a new row that can alert again. A
  #   new row overlapping a resolved row of the same series at the other granularity is born resolved.
  #
  #   Anomalies::Detect.call(granularity: "hour")  # every 15 minutes, trailing hour windows
  #   Anomalies::Detect.call(granularity: "day")   # daily, calendar days
  class Detect
    CONFIG = {
      "hour" => { scan: 48, baseline: 7 * 24, stale_after: 3.hours },
      "day" => { scan: 90, baseline: 28, stale_after: 2.days }
    }.freeze
    MIN_LIFT = { count: 3.0, ratio: 0.15 }.freeze
    MAX_Z = 99.0
    HOUR_ANCHOR = 15.minutes.to_i

    # One line's recorded rows as its windows are scanned: `open` is the row the running spike extends,
    # `quiet` the resolved row keeping the series silent. A new row for old history is open but not active.
    LineState = Struct.new(:rows, :open, :quiet) do
      def self.from(rows)
        open = rows.select(&:active?).max_by(&:window_end)
        quiet = rows.select(&:resolved?).max_by(&:window_end)
        quiet = nil if quiet && open && open.window_end > quiet.window_end
        new(rows, open, quiet)
      end

      def row_for(point)
        overlapping = rows.find { |row| row.window_start < point.window_end && row.window_end > point.window_start }
        overlapping || open || quiet
      end

      def opened(row)
        rows << row
        self.open = row
      end
    end
    private_constant :LineState

    # What one window is compared with: the anomaly gem's Gaussian detector trained on the windows before it.
    Baseline = Data.define(:detector, :mean, :std, :threshold) do
      def self.from(values, sensitivity:)
        detector = ::Anomaly::Detector.new(values.map { |value| [ value, 0 ] }, eps: 1.0)
        mean = detector.mean.first
        std = detector.std.first
        new(detector:, mean:, std:, threshold: detector.probability([ mean + sensitivity * std ]))
      end

      def lift(value)
        value - mean
      end

      def unlikely?(value)
        detector.anomaly?([ value ], threshold)
      end

      def z_score(value)
        [ lift(value) / std, MAX_Z ].min
      end
    end
    private_constant :Baseline

    def self.call(...)
      new(...).call
    end

    def initialize(granularity:, now: Time.current, setting: Setting.current)
      @granularity = granularity
      @config = CONFIG.fetch(granularity)
      @now = now
      @setting = setting
      @created = []
    end

    def call
      windows = self.class.windows(@granularity, now: @now)
      @scan_from = windows.size - @config[:scan]
      rows = existing_rows(windows[@scan_from].first)
      Series.new(windows: windows, granularity: @granularity).lines.each do |line|
        process(line, rows.fetch([ line.product_id, line.source_id, line.metric, line.dimension ], []))
      end
      end_stale
      # A spike found and ended within one scan (say, on the first run) is history by the time we alert.
      # Incidents first: a row that turns out to repeat a resolved spike is ended there and sends nothing.
      Incidents::Correlate.all(@created.select(&:active?), setting: @setting)
      alert_channel = @setting.slack_channel?
      @created.select(&:active?).each do |anomaly|
        Rails.error.handle(context: { anomaly_id: anomaly.id }) { Webhooks::FanOut.anomaly(anomaly) }
        PostAnomalyAlertJob.perform_later(anomaly) if alert_channel && anomaly.slack_alertable?
      end
      @created
    end

    # Consecutive [start, end) windows, oldest first, covering the baseline and the scanned range.
    def self.windows(granularity, now: Time.current)
      config = CONFIG.fetch(granularity)
      total = config[:scan] + config[:baseline]
      if granularity == "hour"
        anchor = Time.zone.at((now.to_i / HOUR_ANCHOR) * HOUR_ANCHOR)
        (1..total).reverse_each.map { |back| [ anchor - back.hours, anchor - (back - 1).hours ] }
      else
        today = now.in_time_zone.to_date
        (1..total).reverse_each.map { |back| [ (today - back).beginning_of_day, (today - back + 1).beginning_of_day ] }
      end
    end

    private

    def existing_rows(scan_start)
      DetectedAnomaly.where(granularity: @granularity)
        .where(window_end: scan_start..).or(DetectedAnomaly.active.where(granularity: @granularity))
        .order(:window_start, :id)
        .group_by { |row| [ row.product_id, row.source_id, row.metric, row.dimension ] }
    end

    def process(line, rows)
      state = LineState.from(rows)

      (@scan_from...line.points.size).each do |index|
        verdict = judge(line, index)
        next if verdict.nil?

        if verdict
          record_spike(line, state, line.points[index], verdict)
        else
          record_normal(state, line.points[index])
        end
      end
    end

    def record_spike(line, state, point, verdict)
      row = state.row_for(point)
      if row.nil?
        state.opened(create_row(line, point, verdict))
      elsif row.resolved?
        extend_quietly(row, point) if row == state.quiet
      elsif row == state.open || row.active?
        extend_row(row, line, point, verdict)
        state.open = row
      end
    end

    def record_normal(state, point)
      if state.open && point.window_end > state.open.window_end
        state.open.end!(at: @now)
        state.open = nil
      end
      state.quiet = nil if state.quiet && point.window_end > state.quiet.window_end
    end

    # nil when the window has too little data or baseline, false when normal, else the detection.
    def judge(line, index)
      point = line.points[index]
      return false if quiet?(line, point)
      return nil unless enough?(line, point)

      values = baseline_values(line, index)
      return nil unless enough_baseline?(values)

      baseline = Baseline.from(values, sensitivity: @setting.anomaly_sensitivity)
      return false unless spike?(line, point, baseline)

      z = baseline.z_score(point.value)
      { expected: baseline.mean, actual: point.value.to_f, z_score: z, level: level(z) }
    end

    # A count this low is normal, while a ratio of too few messages says nothing (enough?).
    def quiet?(line, point)
      line.count_metric? && point.value < @setting.anomaly_min_count
    end

    def enough_baseline?(values)
      values.size >= @setting.anomaly_min_baseline_windows
    end

    def spike?(line, point, baseline)
      min_lift = MIN_LIFT[line.count_metric? ? :count : :ratio]
      baseline.lift(point.value) >= min_lift && baseline.unlikely?(point.value)
    end

    def enough?(line, point)
      line.count_metric? || (point.count >= @setting.anomaly_min_count && !point.value.nil?)
    end

    def baseline_values(line, index)
      from = [ index - @config[:baseline], line.first_index ].max
      return [] if from >= index

      line.points[from...index].filter_map { |point| point.value.to_f if enough?(line, point) }
    end

    # 0 to 2 at 1, 1.5, and 2 times the sensitivity; DetectedAnomaly.grade turns it into a severity or highlight.
    def level(z)
      sensitivity = @setting.anomaly_sensitivity
      if z >= sensitivity * 2 then 2
      elsif z >= sensitivity * 1.5 then 1
      else 0
      end
    end

    def graded(line, verdict, item_ids)
      verdict.except(:level)
        .merge(DetectedAnomaly.grade(metric: line.metric, dimension: line.dimension, item_ids: item_ids, level: verdict[:level]))
    end

    def create_row(line, point, verdict)
      historical = historical?(point)
      item_ids = point.item_ids.first(DetectedAnomaly::ITEM_LIMIT)
      anomaly = DetectedAnomaly.create!(
        product_id: line.product_id, source_id: line.source_id, metric: line.metric, dimension: line.dimension,
        granularity: @granularity, window_start: point.window_start, window_end: point.window_end,
        item_ids: item_ids,
        status: historical ? :ended : :active, historical: historical, ended_at: (@now if historical),
        first_seen_at: @now, last_seen_at: @now, **graded(line, verdict, item_ids)
      )
      @created << anomaly unless historical
      anomaly
    end

    def extend_row(row, line, point, verdict)
      attributes = { last_seen_at: @now }
      if point.window_end >= row.window_end
        item_ids = (point.item_ids + row.item_ids).uniq.first(DetectedAnomaly::ITEM_LIMIT)
        attributes.merge!(graded(line, verdict, item_ids), window_end: point.window_end, item_ids: item_ids)
        # A spike that runs from old history into the active window is live after all.
        if row.historical? && !historical?(point)
          attributes.merge!(status: :active, historical: false, ended_at: nil)
          @created << row
        end
      end
      row.update!(attributes)
    end

    def extend_quietly(row, point)
      return unless point.window_end > row.window_end

      item_ids = (point.item_ids + row.item_ids).uniq.first(DetectedAnomaly::ITEM_LIMIT)
      row.update!(window_end: point.window_end, last_seen_at: @now, item_ids: item_ids)
    end

    def historical?(point)
      point.window_end < @now - @setting.anomaly_active_days.days
    end

    def end_stale
      # Rows created by this scan are ended through their in-memory copy so the webhook filter sees it.
      created = @created.index_by(&:id)
      DetectedAnomaly.active.where(granularity: @granularity)
        .where(window_end: ...(@now - @config[:stale_after]))
        .find_each { |row| (created[row.id] || row).end!(at: @now) }
    end
  end
end
