module Webhooks
  # Turns one new timeline event into one delivery per matching endpoint and
  # enqueues each (KTD19). Called after the event's transaction commits.
  #
  #   Webhooks::FanOut.call(item_event) # => [WebhookDelivery, ...]
  class FanOut
    EVENTS_BY_KIND = {
      "arrived" => %w[item.arrived],
      "classified" => %w[item.classified],
      "status_changed" => %w[item.status_changed],
      "claimed" => %w[item.status_changed],
      "released" => %w[item.status_changed],
      "reassigned" => %w[item.status_changed],
      "escalated" => %w[item.escalated],
      "reported" => %w[agent.reported]
    }.freeze

    def self.call(item_event)
      # Imported history (Items::Ingest backfill) would replay months of events to every endpoint.
      return [] if item_event.data["backfill"]

      events = events_for(item_event)
      return [] if events.empty?

      endpoints = WebhookEndpoint.active.to_a
      return [] if endpoints.empty?

      # Claims, releases, and reports write the item with update_all, so the event's
      # cached parent still holds the pre-event status and holder.
      item = item_event.reload_item
      events.flat_map do |event|
        matching = endpoints.select { |endpoint| endpoint.subscribed?(event) && endpoint.matches?(item) }
        deliver(event, matching, item_event: item_event) { Payload.for_event(item_event, event) }
      end
    end

    # Anomalies and incidents are not item timeline events, so they fan out on their own when
    # Anomalies::Detect opens an anomaly or Incidents::Resolve resolves an incident.
    def self.anomaly(anomaly)
      event = DetectedAnomaly::WEBHOOK_EVENT
      endpoints = WebhookEndpoint.active.select { |endpoint| endpoint.subscribed?(event) && endpoint.matches_anomaly?(anomaly) }
      deliver(event, endpoints) { Payload.for_anomaly(anomaly) }
    end

    def self.incident(incident)
      event = Incident::WEBHOOK_EVENT
      endpoints = WebhookEndpoint.active.select { |endpoint| endpoint.subscribed?(event) && endpoint.matches_incident?(incident) }
      deliver(event, endpoints) { Payload.for_incident(incident) }
    end

    def self.events_for(item_event)
      events = EVENTS_BY_KIND.fetch(item_event.kind, [])
      # A report that moves the item (for example to handled) is also a status change.
      if item_event.reported? && item_event.data["status"].present? && item_event.data["status"] != item_event.data["from"]
        events += %w[item.status_changed]
      end
      events
    end

    # Yields for the payload only when there is an endpoint to send it to; every endpoint shares it.
    def self.deliver(event, endpoints, item_event: nil)
      return [] if endpoints.empty?

      payload = yield
      endpoints.map do |endpoint|
        endpoint.deliveries.create!(item_event: item_event, event: event, payload: payload)
          .tap { |delivery| WebhookDeliveryJob.perform_later(delivery) }
      end
    end
    private_class_method :deliver
  end
end
