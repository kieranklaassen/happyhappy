require "test_helper"

class Webhooks::PayloadTest < ActiveSupport::TestCase
  test "the item carries its actionability score and band" do
    event = item_events(:angry_slack_classified)
    event.item.update!(actionability: 0.93, actionability_band: "act_now")

    payload = Webhooks::Payload.for_event(event, "item.classified")

    assert_equal({ score: 0.93, band: "act_now" }, payload[:item][:actionability])
    assert_equal "act_now", Webhooks::Payload.sample.dig(:item, :actionability, :band)
  end

  test "an event without a message id uses the latest message by occurrence time" do
    event = item_events(:angry_slack_classified)
    latest = messages(:unclassified_slack_reply)
    event.item.messages.create!(source: event.item.source, external_id: "backfilled-reply",
      body: "Earlier reply imported later", occurred_at: latest.occurred_at - 1.day)

    payload = Webhooks::Payload.for_event(event, "item.classified")

    assert_equal({ id: latest.id, body: latest.body, occurred_at: latest.occurred_at.iso8601 }, payload.fetch(:message))
  end

  test "a message id from another item falls back to this item's latest message" do
    event = items(:angry_slack).record_event!(:classified, message_id: messages(:praise_discord_first).id)

    payload = Webhooks::Payload.for_event(event, "item.classified")

    assert_equal messages(:unclassified_slack_reply).id, payload.dig(:message, :id)
  end

  test "an item with no messages has a null message in its payload" do
    item = Item.create!(source: sources(:slack_community), thread_key: "empty-thread", last_message_at: Time.current)
    event = item.record_event!(:arrived)

    payload = Webhooks::Payload.for_event(event, "item.arrived")

    assert_nil payload.fetch(:message)
  end
end
