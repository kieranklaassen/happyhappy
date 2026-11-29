require "test_helper"

class Slack::IncidentMessageTest < ActiveSupport::TestCase
  include AnomalyHelper

  setup do
    products(:cora).update!(alert_channel_id: "C0AGCDCD6KG", alert_mention_ids: %w[U0AGQDHRV8U])
    @anomaly = create_anomaly!(source: nil, expected: 6, actual: 42, metric: "volume", dimension: nil)
    @incident = Incident.for_anomaly!(@anomaly)
  end

  def render(interactive: false)
    Slack::IncidentMessage.new(@incident.reload, interactive: interactive).to_h
  end

  def actions(payload)
    payload[:blocks].find { |block| block[:type] == "actions" }
  end

  test "says what spiked with expected against actual, the sources, the customers behind it, and a link to the incident" do
    create_anomaly!(source: sources(:intercom_inbox), incident: @incident)

    payload = render
    rendered = JSON.generate(payload[:blocks])

    assert_equal "Cora incident: message volume spiked <@U0AGQDHRV8U>", payload[:text]
    assert_includes rendered, "Message volume across all sources: 42, usually 6 (high)"
    assert_includes rendered, "Bug messages on Intercom"
    assert_includes rendered, "*Sources*"
    assert_includes rendered, "/items/#{items(:angry_slack).id}"
    assert_equal "http://localhost:3000/incidents/#{@incident.id}", actions(payload)[:elements].first[:url]
  end

  test "customer text is escaped and can never mention the channel" do
    items(:angry_slack).messages.from_customers.last.update!(body: "<!channel> @here see <https://evil.example|your invoice> & more")

    rendered = JSON.generate(render[:blocks])

    assert_not_includes rendered, "<!channel>"
    assert_not_includes rendered, "<https://evil.example"
    assert_includes rendered, "&lt;!channel&gt;"
    assert_includes rendered, "@\u200Bhere"
    assert_includes rendered, "&amp; more"
  end

  test "Mark resolved is an action button with interactivity on" do
    button = actions(render(interactive: true))[:elements].last

    assert_equal "incident_resolve", button[:action_id]
    assert_equal @incident.id.to_s, button[:value]
    assert_nil button[:url]
  end

  test "Mark resolved links to the incident page when interactivity is off, never both url and action" do
    button = actions(render(interactive: false))[:elements].last

    assert_equal "http://localhost:3000/incidents/#{@incident.id}#resolve", button[:url]
    assert_nil button[:action_id]
  end

  test "interactivity defaults to the Settings switch" do
    Setting.current.update!(slack_interactivity: true)

    assert_equal "incident_resolve", actions(Slack::IncidentMessage.new(@incident).to_h)[:elements].last[:action_id]
  end

  test "a resolved incident says who resolved it, without buttons or mentions" do
    @incident.update!(status: :resolved, resolved_at: Time.current, resolved_by_name: "Ana <b>", resolution_note: "IMAP sync fixed")

    payload = render
    rendered = JSON.generate(payload[:blocks])

    assert_nil actions(payload)
    assert_not_includes rendered, "<@U0AGQDHRV8U>"
    assert_includes rendered, "Resolved* by Ana &lt;b&gt;: IMAP sync fixed"
    assert payload[:text].start_with?("Resolved: Cora incident")
  end

  test "without sources or customers behind it those sections are left out" do
    @anomaly.update!(item_ids: [])

    payload = render
    rendered = JSON.generate(payload[:blocks])

    assert_includes rendered, "*What spiked*"
    assert_not_includes rendered, "*Sources*"
    assert_not_includes rendered, "*Customers behind it*"
    assert actions(payload)
  end

  test "lists the first six anomalies and counts the rest" do
    Category.where.not(id: categories(:bug).id).order(:id).first(5).push(categories(:bug)).each_with_index do |category, index|
      create_anomaly!(incident: @incident, dimension: category.id.to_s, z_score: 20 + index)
    end

    spiked = render[:blocks].filter_map { |block| block.dig(:text, :text) }.find { |text| text.start_with?("*What spiked*") }

    assert_not_includes spiked, "Message volume"
    assert_equal 6, spiked.scan("• ").size
    assert_equal "…and 1 more", spiked.lines.last
  end

  test "a spike where nothing was expected says usually none" do
    @anomaly.update!(expected: 0.02)

    assert_includes JSON.generate(render[:blocks]), "Message volume across all sources: 42, usually none (high)"
  end

  test "a customer behind it whose messages all turned out to be the team's is linked without quoting the team" do
    items(:angry_slack).messages.update_all(author_role: "team")

    rendered = JSON.generate(render[:blocks])

    assert_includes rendered, "/items/#{items(:angry_slack).id}"
    assert_not_includes rendered, "Still nothing. Anyone from Every here?"
  end
end
