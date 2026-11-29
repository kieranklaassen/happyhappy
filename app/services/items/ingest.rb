module Items
  # Stores one inbound message on its thread's item and enqueues classification.
  #
  #   result = Items::Ingest.call(source: source, inbound: Items::InboundMessage.new(...))
  #   result.item, result.message, result.duplicate?
  #
  # Raises ActiveModel::ValidationError for an invalid inbound message and stores nothing.
  class Ingest
    REOPENING_STATUSES = %w[handled dismissed].freeze

    Result = Data.define(:item, :message, :duplicate) do
      alias_method :duplicate?, :duplicate
    end

    def self.call(...)
      new(...).call
    end

    # Backfilled classification runs on its own queue, behind everything live
    # (config/queue.yml).
    BACKFILL_QUEUE = "backfill"

    # classify_wait delays the classification job, for callers that classify
    # inline first and keep the job as the fallback.
    #
    # backfill marks history imported after the fact: it is classified on the
    # backfill queue, never reopens a handled item, its events neither escalate
    # nor fan out to outbound webhooks, and its dashboard pings are throttled.
    def initialize(source:, inbound:, classify_wait: nil, backfill: false)
      @source = source
      @inbound = inbound
      @classify_wait = classify_wait
      @backfill = backfill
    end

    def call
      @inbound.validate!

      result = Current.set(backfill: @backfill || Current.backfill) { with_unique_retry { store } }
      enqueue_classification(result.message) unless result.duplicate?
      result
    end

    private

    def enqueue_classification(message)
      options = {}
      options[:wait] = @classify_wait if @classify_wait
      options[:queue] = BACKFILL_QUEUE if @backfill
      ClassifyMessageJob.set(options).perform_later(message)
    end

    def store
      ApplicationRecord.transaction do
        if (existing = @source.messages.find_by(external_id: @inbound.external_id) || existing_on_thread)
          @source.record_message_received!
          next Result.new(item: existing.item, message: existing, duplicate: true)
        end

        author_role = Messages::AuthorRole.call(source_kind: @source.kind, raw_payload: @inbound.raw_payload,
          author_email: @inbound.author_email)
        item = upsert_item(team: author_role == "team")
        message = item.messages.create!(
          source: @source,
          external_id: @inbound.external_id,
          body: @inbound.body,
          occurred_at: @inbound.occurred_at,
          raw_payload: @inbound.raw_payload,
          backfilled: @backfill,
          author_role: author_role
        )
        item.record_event!(:arrived, message_id: message.id, source_id: @source.id, author_role: author_role, **backfill_data)
        if reopens?(item, author_role)
          item.change_status!(:new, at: message.created_at, reason: "customer_wrote_again", message_id: message.id)
        end
        @source.record_message_received!

        Result.new(item: item, message: message, duplicate: false)
      end
    end

    # The same provider message can reach a thread through another source of its
    # kind, such as an Intercom conversation first caught by the catch-all and
    # later routed to its team's source.
    def existing_on_thread
      Message.joins(:item).where(items: { source_kind: @source.kind, thread_key: @inbound.thread_key })
        .find_by(external_id: @inbound.external_id)
    end

    def reopens?(item, author_role)
      !@backfill && author_role != "team" && REOPENING_STATUSES.include?(item.status)
    end

    def backfill_data
      @backfill ? { backfill: true } : {}
    end

    def upsert_item(team:)
      item = find_or_build_item
      item.permalink ||= @inbound.permalink
      team ? apply_team_message(item) : apply_customer_message(item)
      item.save!
      item
    end

    def find_or_build_item
      Item.find_or_initialize_by(source_kind: @source.kind, thread_key: @inbound.thread_key) do |new_item|
        new_item.source = @source
        new_item.product = @source.default_product
      end
    end

    # The item's author is its first customer.
    def apply_customer_message(item)
      item.author_handle ||= @inbound.author_handle
      item.author_name ||= @inbound.author_name
      item.author_email ||= @inbound.author_email
      item.last_message_at = [ item.last_message_at, @inbound.occurred_at ].compact.max
    end

    # A team reply neither names the author nor counts as the customer's latest
    # activity; it only dates a thread the team opens.
    def apply_team_message(item)
      item.last_message_at ||= @inbound.occurred_at
    end

    # Two deliveries of the same message or thread can race past the lookups;
    # the unique indexes decide, and the retry takes the duplicate path.
    def with_unique_retry
      attempts = 0
      begin
        yield
      rescue ActiveRecord::RecordNotUnique
        attempts += 1
        retry if attempts < 2
        raise
      end
    end
  end
end
