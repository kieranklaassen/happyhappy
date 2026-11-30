require "test_helper"

class Anomalies::DetectTest < ActiveSupport::TestCase
  include AnomalyHelper
  include WebhookEndpointHelper
  include ActiveJob::TestHelper

  setup { @now = anomaly_now }

  def hourly_baseline!
    steady_series!(ending: @now - 1.hour, step: 1.hour, windows: 12, category: categories(:other))
  end

  def burst!(count, ending: @now, category: categories(:bug), **attributes)
    count.times do |index|
      customer_message!(at: ending - 1.hour + (index + 1).minutes, sentiment: "complaint", anger: 0.7,
        category: category, **attributes)
    end
  end

  def detect(now: @now, granularity: "hour")
    Anomalies::Detect.call(granularity: granularity, now: now)
  end

  def bug_anomalies(source: nil)
    DetectedAnomaly.where(product: products(:cora), source: source, metric: "category_volume",
      dimension: categories(:bug).id.to_s)
  end

  test "a burst of bug reports on Cora opens one active anomaly per series" do
    hourly_baseline!
    burst!(8)

    detect

    anomaly = bug_anomalies.sole
    assert_predicate anomaly, :active?
    assert_not anomaly.historical?
    assert_equal "hour", anomaly.granularity
    assert_equal [ @now - 1.hour, @now ], [ anomaly.window_start, anomaly.window_end ]
    assert_in_delta 0.0, anomaly.expected
    assert_in_delta 8.0, anomaly.actual
    assert_equal "negative", anomaly.polarity
    assert_equal "high", anomaly.severity
    assert_nil anomaly.highlight
    assert_equal 8, anomaly.item_ids.size
    assert_equal @now, anomaly.first_seen_at
    assert_equal 1, bug_anomalies(source: sources(:slack_community)).count
    assert DetectedAnomaly.exists?(product: products(:cora), source: nil, metric: "volume")
    # Baseline hours hold fewer messages than the minimum count, so shares have no baseline to judge by.
    assert_not DetectedAnomaly.exists?(metric: "complaint_share")
  end

  test "a new high-severity bad-news spike queues one Slack alert, from its all-sources row" do
    Setting.current.update!(slack_channel_id: "C0AGB2RKA6R")
    hourly_baseline!
    burst!(8)

    detect

    alerted = enqueued_jobs.select { |job| job["job_class"] == "PostAnomalyAlertJob" }
      .map { |job| GlobalID::Locator.locate(job["arguments"].first["_aj_globalid"]) }
    assert_includes alerted, bug_anomalies.sole
    assert alerted.all? { |anomaly| anomaly.source_id.nil? && anomaly.negative? && anomaly.severity == "high" }
    assert_equal DetectedAnomaly.all.count(&:slack_alertable?), alerted.size

    clear_enqueued_jobs
    detect(now: @now + 15.minutes)
    assert_no_enqueued_jobs(only: PostAnomalyAlertJob)
  end

  test "no Slack alert is queued without a Settings channel" do
    hourly_baseline!
    burst!(8)

    assert_no_enqueued_jobs(only: PostAnomalyAlertJob) { detect }
  end

  test "a product with its own alert channel gets only the incident ping, not the Settings alert" do
    Setting.current.update!(slack_channel_id: "C0AGB2RKA6R")
    products(:cora).update!(alert_channel_id: "C0AGCDCD6KG")
    hourly_baseline!
    burst!(8)

    assert_enqueued_jobs(1, only: SyncIncidentSlackJob) do
      assert_no_enqueued_jobs(only: PostAnomalyAlertJob) { detect }
    end
  end

  test "the anomaly gem decides against a z-score of the baseline" do
    hourly_baseline!
    burst!(8)
    detector = Anomaly::Detector.new([ [ 1.0, 0 ], [ 2.0, 0 ], [ 1.0, 0 ], [ 2.0, 0 ] ], eps: 1.0)
    threshold = detector.probability([ detector.mean.first + 3 * detector.std.first ])

    assert detector.anomaly?([ 8.0 ], threshold)
    assert_not detector.anomaly?([ 2.0 ], threshold)

    detect
    volume = DetectedAnomaly.find_by!(product: products(:cora), source: nil, metric: "volume")
    assert_in_delta 1.5, volume.expected
    assert_in_delta 8.0, volume.actual
  end

  test "a rerun while the spike lasts updates the same row, and a normal window ends it" do
    hourly_baseline!
    burst!(8)
    detect

    burst!(14, ending: @now + 1.hour)
    detect(now: @now + 1.hour)

    anomaly = bug_anomalies.sole
    assert_predicate anomaly, :active?
    assert_equal @now + 1.hour, anomaly.window_end
    assert_in_delta 14.0, anomaly.actual
    assert_equal @now, anomaly.first_seen_at
    assert_equal @now + 1.hour, anomaly.last_seen_at
    assert_equal 22, anomaly.item_ids.size

    customer_message!(at: @now + 90.minutes, category: categories(:other))
    detect(now: @now + 2.hours)

    anomaly.reload
    assert_predicate anomaly, :ended?
    assert_equal @now + 2.hours, anomaly.ended_at
    assert_equal 1, bug_anomalies.count
  end

  test "a detected spike puts every new bad-news row, across sources and metrics, into one incident" do
    hourly_baseline!
    burst!(8)

    assert_enqueued_jobs(1, only: SyncIncidentSlackJob) { detect }

    incident = Incident.sole
    negative = DetectedAnomaly.where(polarity: "negative")
    assert_operator negative.count, :>, 1
    assert negative.all? { |anomaly| anomaly.incident == incident }
    assert DetectedAnomaly.where.not(polarity: "negative").all? { |anomaly| anomaly.incident_id.nil? }
  end

  test "a resolved spike stays quiet while its series keeps spiking, and alerts again only after a normal window" do
    create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ])
    hourly_baseline!
    burst!(8)
    detect
    anomaly = bug_anomalies.sole
    Incidents::Resolve.call(incident: anomaly.incident, actor_name: "Ana")
    clear_enqueued_jobs

    burst!(14, ending: @now + 1.hour)
    assert_no_difference %w[DetectedAnomaly.count Incident.count WebhookDelivery.count] do
      detect(now: @now + 1.hour)
    end
    assert_no_enqueued_jobs(only: [ SyncIncidentSlackJob, PostAnomalyAlertJob ])
    anomaly.reload
    assert_predicate anomaly, :ended?
    assert_predicate anomaly, :resolved?
    assert_equal @now + 1.hour, anomaly.window_end, "the resolved row absorbs the spike"

    detect(now: @now + 1.hour + 15.minutes)
    assert_equal 1, bug_anomalies.count, "a rescan while the spike lasts stays quiet"

    customer_message!(at: @now + 90.minutes, category: categories(:other))
    detect(now: @now + 2.hours)
    assert_equal 1, bug_anomalies.count

    burst!(30, ending: @now + 3.hours)
    detect(now: @now + 3.hours)

    assert_equal 2, bug_anomalies.count
    fresh = bug_anomalies.order(:id).last
    assert_predicate fresh, :active?
    assert_predicate fresh.incident, :open?
    assert_not_equal anomaly.incident, fresh.incident
  end

  test "rerunning at the same time never duplicates" do
    hourly_baseline!
    burst!(8)
    detect
    assert_no_difference -> { DetectedAnomaly.count } do
      detect
    end
  end

  test "windows with too little data and series without enough baseline are skipped" do
    hourly_baseline!
    burst!(4)
    burst!(8, product: products(:sparkle), source: sources(:x_mentions), ending: @now)

    detect

    assert_empty DetectedAnomaly.where(product: products(:cora))
    assert_empty DetectedAnomaly.where(product: products(:sparkle))
  end

  test "an anomaly stays active only while its series keeps reporting" do
    hourly_baseline!
    burst!(8)
    detect

    detect(now: @now + 4.hours)

    assert bug_anomalies.all?(&:ended?)
  end

  test "a spike in backfilled history older than the active window is ended history and sends nothing" do
    create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ])
    today = @now.to_date
    20.times do |back|
      (back.even? ? 1 : 2).times do
        customer_message!(at: (today - 40 + back).beginning_of_day + 1.hour, backfilled: true, category: categories(:other))
      end
    end
    10.times do |index|
      customer_message!(at: (today - 20).beginning_of_day + index.minutes, backfilled: true, sentiment: "complaint",
        category: categories(:billing))
    end

    assert_no_difference -> { WebhookDelivery.count } do
      detect(granularity: "day")
    end

    billing = DetectedAnomaly.find_by!(product: products(:cora), source: nil, metric: "category_volume",
      dimension: categories(:billing).id.to_s, granularity: "day")
    assert_predicate billing, :ended?
    assert_predicate billing, :historical?
    assert_equal (today - 20).beginning_of_day, billing.window_start
    assert_empty DetectedAnomaly.active
  end

  test "a new active anomaly sends anomaly.detected to subscribed endpoints for its product only" do
    hourly_baseline!
    subscribed = create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ], product_ids: [ products(:cora).id ])
    create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ], product_ids: [ products(:spiral).id ])
    create_webhook_endpoint(events: %w[item.classified])
    bug_only = create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ], category_ids: [ categories(:bug).id ])
    burst!(8)

    created = detect

    assert_equal created.size, subscribed.deliveries.count
    assert_equal 2, bug_only.deliveries.count
    assert_equal WebhookDelivery.count, subscribed.deliveries.count + bug_only.deliveries.count
    delivery = subscribed.deliveries.joins(:webhook_endpoint).find_by!("json_extract(payload, '$.anomaly.metric') = 'category_volume' AND json_extract(payload, '$.anomaly.source') IS NULL")
    assert_equal DetectedAnomaly::WEBHOOK_EVENT, delivery.event
    assert_equal bug_anomalies.sole.id, delivery.payload.dig("anomaly", "id")
    assert_match "/items?anomaly=#{bug_anomalies.sole.id}", delivery.payload.dig("anomaly", "url")
    assert_equal 8.0, delivery.payload.dig("anomaly", "actual")
    assert_equal "negative", delivery.payload.dig("anomaly", "polarity")
    assert_equal "high", delivery.payload.dig("anomaly", "severity")
    assert_nil delivery.payload.dig("anomaly", "highlight")
    assert_enqueued_jobs WebhookDelivery.count, only: WebhookDeliveryJob
  end

  test "a burst of praise is good news: a highlight, no severity, and polarity in the webhook" do
    hourly_baseline!
    endpoint = create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ])
    8.times { |index| customer_message!(at: @now - 1.hour + (index + 1).minutes, sentiment: "praise", anger: 0.0, category: categories(:praise)) }

    detect

    praise = DetectedAnomaly.find_by!(product: products(:cora), source: nil, metric: "category_volume", dimension: categories(:praise).id.to_s)
    assert_equal [ "positive", nil, "huge" ], [ praise.polarity, praise.severity, praise.highlight ]
    volume = DetectedAnomaly.find_by!(product: products(:cora), source: nil, metric: "volume")
    assert_equal "positive", volume.polarity
    payload = endpoint.deliveries.find_by!("json_extract(payload, '$.anomaly.id') = ?", praise.id).payload["anomaly"]
    assert_equal({ "polarity" => "positive", "severity" => nil, "highlight" => "huge" }, payload.slice("polarity", "severity", "highlight"))
    assert payload.key?("severity")
  end

  test "a spike that already ended within the scanned hours is recorded without a webhook" do
    hourly_baseline!
    endpoint = create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ])
    burst!(8)
    customer_message!(at: @now + 30.minutes, category: categories(:other))

    detect(now: @now + 1.hour)

    assert bug_anomalies.all?(&:ended?)
    assert_predicate bug_anomalies, :exists?
    assert_equal 0, endpoint.deliveries.count
  end

  test "thresholds come from the settings record" do
    hourly_baseline!
    Setting.current.update!(anomaly_min_count: 10)
    burst!(8)

    detect

    assert_empty bug_anomalies
  end

  test "a spike after a resolved one extends its own row and leaves the resolved row alone" do
    hourly_baseline!
    burst!(8)
    detect
    resolved = bug_anomalies.sole
    Incidents::Resolve.call(incident: resolved.incident, actor_name: "Ana")
    burst!(30, ending: @now + 2.hours)
    detect(now: @now + 2.hours)
    fresh = bug_anomalies.where(resolved_at: nil).sole

    burst!(59, ending: @now + 3.hours)
    assert_no_difference -> { bug_anomalies.count } do
      detect(now: @now + 3.hours)
    end

    assert_equal [ @now + 1.hour, @now + 3.hours ], [ fresh.reload.window_start, fresh.window_end ]
    assert_predicate fresh, :active?
    assert_predicate resolved.reload, :ended?
    assert_equal [ @now, 8.0 ], [ resolved.window_end, resolved.actual ]
  end

  test "rescanning the hours of an ended spike neither reopens nor repeats it" do
    hourly_baseline!
    burst!(8)
    detect
    detect(now: @now + 1.hour)
    anomaly = bug_anomalies.sole
    assert_predicate anomaly, :ended?

    assert_no_difference -> { DetectedAnomaly.count } do
      assert_empty detect(now: @now + 2.hours)
    end

    anomaly.reload
    assert_predicate anomaly, :ended?
    assert_equal [ @now, @now + 1.hour ], [ anomaly.window_end, anomaly.ended_at ]
  end

  test "severity grows with the distance from the baseline" do
    busy_baseline!
    { 10 => "low", 11 => "medium", 30 => "high" }.each do |count, severity|
      DetectedAnomaly.transaction(requires_new: true) do
        burst!(count)
        detect

        assert_equal severity, volume_anomaly.severity, "#{count} messages over a baseline of 5 to 7"
        raise ActiveRecord::Rollback
      end
    end
  end

  test "a spike records its baseline mean and how many standard deviations it lies above it" do
    busy_baseline!
    burst!(11)

    detect

    # Twelve hours of 5 or 7 messages: mean 6, sample standard deviation sqrt(12 / 11).
    assert_in_delta 6.0, volume_anomaly.expected
    assert_in_delta 11.0, volume_anomaly.actual
    assert_in_delta 5 / Math.sqrt(12 / 11.0), volume_anomaly.z_score
  end

  test "a count over a flat baseline spikes at three messages above it, with the z-score capped" do
    steady_series!(ending: @now - 1.hour, step: 1.hour, windows: 12, per_window: [ 5 ], category: categories(:other))
    { 7 => nil, 8 => 99.0 }.each do |count, z_score|
      DetectedAnomaly.transaction(requires_new: true) do
        burst!(count)
        detect

        assert_equal [ z_score ].compact, DetectedAnomaly.where(product: products(:cora), source: nil, metric: "volume").pluck(:z_score),
          "#{count} messages over a steady 5"
        raise ActiveRecord::Rollback
      end
    end
  end

  test "a share spikes only when it rises enough above its baseline, however steady the baseline is" do
    busy_baseline!
    burst!(1)
    9.times { |index| customer_message!(at: @now - 50.minutes + index.minutes, category: categories(:other)) }
    detect
    assert_not DetectedAnomaly.exists?(metric: "complaint_share")

    burst!(10, ending: @now + 1.hour)
    detect(now: @now + 1.hour)
    share = DetectedAnomaly.find_by!(metric: "complaint_share", source: nil)
    assert_equal [ 1.0, "high" ], [ share.actual, share.severity ]
  end

  test "a spike that runs from history into the active window comes alive and alerts" do
    Setting.current.update!(anomaly_active_days: 1)
    endpoint = create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ])
    midday = @now.beginning_of_day + 12.hours
    first_day = midday.beginning_of_day - 2.days
    steady_series!(ending: first_day, step: 1.day, windows: 20, category: categories(:other))
    burst!(10, ending: first_day + 2.hours)
    burst!(20, ending: first_day + 1.day + 2.hours)

    created = detect(now: midday, granularity: "day")

    anomaly = bug_anomalies.sole
    assert_equal [ first_day, first_day + 2.days ], [ anomaly.window_start, anomaly.window_end ]
    assert_predicate anomaly, :active?
    assert_not anomaly.historical?
    assert_nil anomaly.ended_at
    assert_equal 1, created.count(anomaly)
    assert_equal 1, endpoint.deliveries.where("json_extract(payload, '$.anomaly.id') = ?", anomaly.id).count
  end

  test "a share spike whose series goes silent is ended as stale" do
    busy_baseline!
    burst!(10)
    detect
    share = DetectedAnomaly.find_by!(metric: "complaint_share", source: nil)
    assert_predicate share, :active?

    detect(now: @now + 2.hours)
    assert_predicate share.reload, :active?, "a silent hour says nothing about a share"

    detect(now: @now + 4.hours)
    assert_predicate share.reload, :ended?
    assert_equal @now + 4.hours, share.ended_at
  end

  test "a share spike that is already stale when first found is recorded without a webhook" do
    endpoint = create_webhook_endpoint(events: [ DetectedAnomaly::WEBHOOK_EVENT ])
    busy_baseline!
    burst!(10)

    detect(now: @now + 4.hours)

    assert_predicate DetectedAnomaly.find_by!(metric: "complaint_share", source: nil), :ended?
    assert_equal 0, endpoint.deliveries.count
  end

  private

  # Enough messages an hour for shares to have a baseline.
  def busy_baseline!
    steady_series!(ending: @now - 1.hour, step: 1.hour, windows: 12, per_window: [ 5, 7 ], category: categories(:other))
  end

  def volume_anomaly
    DetectedAnomaly.find_by!(product: products(:cora), source: nil, metric: "volume")
  end
end
