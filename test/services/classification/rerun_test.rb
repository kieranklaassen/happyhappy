require "test_helper"

class Classification::RerunTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  class FakeMembers
    attr_reader :lookups

    def initialize(roles)
      @roles = roles
      @lookups = 0
    end

    def with_member(payload, _guild_id)
      @lookups += 1
      roles = @roles[payload.dig("author", "id")]
      roles ? payload.merge("member" => { "roles" => roles }) : payload
    end
  end

  setup do
    Setting.current.update!(team_discord_role_ids: [ "797" ])
    @item = Item.create!(source: sources(:discord_spiral), thread_key: "rerun-#{SecureRandom.hex(4)}",
      author_handle: "kieran_2", author_name: "Kieran", product: products(:spiral), last_message_at: 1.hour.ago,
      status_changed_at: 2.hours.ago)
    @announcement = add_message("staff", "Spiral 2 ships today!", 50.minutes.ago)
    @complaint = add_message("customer", "Spiral lost my draft. Furious.", 40.minutes.ago)
    @thanks = add_message("customer", "Got it back, thank you!", 30.minutes.ago)
    @members = FakeMembers.new("staff" => [ "797" ], "customer" => [ "1" ])
  end

  test "sets author roles, reclassifies in thread order, and rolls the item up to the customer's current state" do
    fake = FakeClassifier.new(lambda { |message|
      case message.body
      when /Furious/ then FakeClassifier.answers(product: "spiral", sentiment: "complaint", anger: 0.9)
      when /thank you/ then FakeClassifier.answers(product: "spiral", sentiment: "relieved", anger: 0.05)
      else FakeClassifier.answers(product: "spiral", sentiment: "praise", anger: 0.0)
      end
    })

    stats = rerun(fake)

    assert_equal [ @announcement, @complaint, @thanks ], fake.calls
    assert_equal({ items: 1, messages: 3, reclassified: 3 }, stats.slice(:items, :messages, :reclassified))
    assert @announcement.reload.author_team?
    assert @complaint.reload.author_customer?
    @item.reload
    assert @item.relieved?
    assert_in_delta 0.05, @item.anger_probability
    assert_equal "customer", @item.author_handle
    assert_equal @thanks.occurred_at.to_i, @item.last_message_at.to_i
  end

  test "keeps the stored customer identity when the payload carries none" do
    item = Item.create!(source: sources(:slack_community), thread_key: "slack-#{SecureRandom.hex(4)}",
      author_handle: "ana_customer", author_email: "ana@example.com", product: products(:cora),
      last_message_at: 1.hour.ago, status_changed_at: 2.hours.ago)
    item.messages.create!(source: item.source, external_id: "t", body: "Hi from Every", occurred_at: 50.minutes.ago,
      author_role: "team", raw_payload: { "user" => "U1" })
    item.messages.create!(source: item.source, external_id: "c", body: "Help", occurred_at: 40.minutes.ago,
      author_role: "customer", raw_payload: { "user" => "U2" })

    Classification::Rerun.new(items: Item.where(id: item.id), classifier: FakeClassifier.new,
      discord_members: @members).call

    assert_equal [ "ana_customer", "ana@example.com" ], item.reload.values_at(:author_handle, :author_email)
  end

  test "is idempotent: a second run reclassifies nothing" do
    rerun(FakeClassifier.new)
    fake = FakeClassifier.new

    stats = rerun(fake)

    assert_empty fake.calls
    assert_equal 3, stats[:skipped]
  end

  test "never escalates or delivers webhooks, and keeps labels a human set" do
    WebhookEndpoint.create!(name: "all", url: "https://hooks.example.com/in", events: %w[item.classified])
    products(:spiral).update!(slack_channel_id: "C0SPIRAL")
    @item.update!(sentiment: "praise", sentiment_human_set: true)

    assert_no_enqueued_jobs(only: [ PostEscalationJob, WebhookDeliveryJob ]) do
      rerun(FakeClassifier.new(FakeClassifier.answers(product: "spiral", sentiment: "complaint", anger: 0.99)))
    end

    assert @item.reload.praise?
    assert_empty @item.escalations
    assert @item.events.classified.all? { |event| event.data["backfill"] && event.data["reclassified"] }
  end

  test "records a provider failure on the message and keeps going" do
    fake = FakeClassifier.new.fail_with(RubyLLM::ServerError.new("boom"))

    stats = rerun(fake)

    assert_equal 3, stats[:failed]
    assert_match "boom", @thanks.reload.classification_error
  end

  test "logs each provider failure with its message" do
    log = StringIO.new
    fake = FakeClassifier.new.fail_with(RubyLLM::ServerError.new("boom"))

    rerun(fake, logger: ActiveSupport::Logger.new(log))

    assert_equal 3, log.string.lines.size
    assert_match "message #{@thanks.id} failed: RubyLLM::ServerError: boom", log.string
  end

  test "logs progress once every hundred items" do
    log = StringIO.new
    now = Time.current
    Item.insert_all!(101.times.map do |index|
      { source_id: sources(:discord_spiral).id, source_kind: "discord", thread_key: "progress-#{index}",
        last_message_at: now, status_changed_at: now, created_at: now, updated_at: now }
    end)

    stats = Classification::Rerun.new(items: Item.where("thread_key LIKE 'progress-%'"), classifier: FakeClassifier.new,
      discord_members: @members, logger: ActiveSupport::Logger.new(log)).call

    assert_equal 101, stats[:items]
    assert_equal "[rerun] #{{ items: 100 }}", log.string.lines.sole.chomp
  end

  test "an item only the team has written on keeps its author and last activity" do
    [ @complaint, @thanks ].each(&:destroy!)
    last_message_at = @item.reload.last_message_at

    rerun(FakeClassifier.new)

    assert @announcement.reload.author_team?
    assert_equal [ "kieran_2", last_message_at ], @item.reload.values_at(:author_handle, :last_message_at)
  end

  test "re-points an Intercom item a teammate opened at its first customer" do
    item = team_item(:intercom_inbox, author_email: "kieran@every.to", author_name: "Kieran")
    add_to(item, { "part" => { "author" => { "type" => "admin", "email" => "kieran@every.to", "name" => "Kieran" } } })
    add_to(item, { "part" => { "author" => { "type" => "user", "email" => "bo@example.com", "name" => "Bo" } } })

    rerun(FakeClassifier.new, item: item)

    assert_equal [ "bo@example.com", "Bo" ], item.reload.values_at(:author_email, :author_name)
  end

  test "re-points an email item a teammate opened at its first customer" do
    item = team_item(:support_email, author_email: "kieran@every.to", author_handle: "kieran@every.to", author_name: "Kieran")
    add_to(item, { "FromFull" => { "Email" => "kieran@every.to", "Name" => "Kieran" } })
    add_to(item, { "FromFull" => { "Email" => "Cy@Example.com", "Name" => "Cy" } })

    rerun(FakeClassifier.new, item: item)

    assert_equal [ "cy@example.com", "cy@example.com", "Cy" ],
      item.reload.values_at(:author_email, :author_handle, :author_name)
  end

  test "an email without its sender and a source with no identity keep the author ingest stored" do
    email = team_item(:support_email, author_email: "cy@example.com", author_handle: "cy@example.com")
    add_to(email, { "FromFull" => { "Email" => "kieran@every.to" } })
    add_to(email, {})
    custom = team_item(:cora_app_webhook, author_email: "cy@example.com", author_handle: "cy")
    add_to(custom, { "author" => { "email" => "kieran@every.to" } })
    add_to(custom, {})

    [ email, custom ].each { |item| rerun(FakeClassifier.new, item: item) }

    assert_equal [ "cy@example.com", "cy@example.com" ], email.reload.values_at(:author_email, :author_handle)
    assert_equal [ "cy@example.com", "cy" ], custom.reload.values_at(:author_email, :author_handle)
    assert [ email, custom ].all? { |item| item.messages.first.author_team? && !item.messages.last.author_team? }
  end

  private

  def rerun(classifier, item: @item, logger: nil)
    Classification::Rerun.new(items: Item.where(id: item.id), classifier: classifier, discord_members: @members,
      logger: logger).call
  end

  def team_item(source, **author)
    Item.create!(source: sources(source), thread_key: "rerun-#{SecureRandom.hex(4)}", product: products(:cora),
      last_message_at: 1.hour.ago, status_changed_at: 2.hours.ago, **author)
  end

  def add_to(item, raw_payload)
    item.messages.create!(source: item.source, external_id: SecureRandom.hex(6), body: "Hello",
      occurred_at: item.messages.count.minutes.since(1.hour.ago), raw_payload: raw_payload)
  end

  def add_message(author_id, body, at)
    @item.messages.create!(source: @item.source, external_id: SecureRandom.hex(6), body: body, occurred_at: at,
      created_at: 3.hours.ago, raw_payload: { "guild_id" => "1", "author" => { "id" => author_id, "username" => author_id } })
  end
end
