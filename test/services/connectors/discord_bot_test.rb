require "test_helper"
require "open3"

class Connectors::DiscordBotTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @log = StringIO.new
    @logger = ActiveSupport::Logger.new(@log)
    @bot = Connectors::DiscordBot.new(token: "test-token", logger: @logger)
  end

  test "requests guild messages together with the message content intent" do
    intents = @bot.instance_variable_get(:@bot).instance_variable_get(:@intents)

    assert_equal 1 << 15, intents & (1 << 15)
    assert_equal Discordrb::INTENTS[:server_messages], intents & Discordrb::INTENTS[:server_messages]
    assert_equal Discordrb::INTENTS[:servers], intents & Discordrb::INTENTS[:servers]
  end

  test "a message create event is ingested" do
    assert_difference -> { Message.count } => 1 do
      @bot.handle_message(JSON.parse(file_fixture("discord/message_create.json").read))
    end
  end

  test "a message in a thread under a configured channel is ingested through the thread's parent" do
    stub_request(:get, "https://discord.com/api/v9/channels/1287654321098765313")
      .to_return(status: 200, body: file_fixture("discord/thread_channel.json").read)

    assert_difference -> { Message.count } => 1 do
      @bot.handle_message(JSON.parse(file_fixture("discord/message_create_in_thread.json").read))
    end

    assert_equal "1100000000000000001:1287654321098765313", Message.last.item.thread_key
    assert_equal sources(:discord_spiral), Message.last.source
  end

  test "a failed ingest records the error on the channel's source" do
    payload = JSON.parse(file_fixture("discord/message_create.json").read).merge("timestamp" => nil, "id" => nil)

    assert_no_difference -> { Message.count } do
      @bot.handle_message(payload)
    end

    assert_match "ActiveModel::ValidationError", sources(:discord_spiral).reload.last_error
  end

  test "bin/discord exits cleanly with a clear message when the token is missing" do
    output, status = Open3.capture2e({ "DISCORD_BOT_TOKEN" => nil }, Rails.root.join("bin/discord").to_s)

    assert status.success?
    assert_match "DISCORD_BOT_TOKEN is not set", output
  end

  test "disconnect and reconnect update Discord source health" do
    @bot.handle_disconnected
    assert_equal "Discord gateway: disconnected, reconnecting", sources(:discord_spiral).reload.last_error

    @bot.handle_connected
    assert_nil sources(:discord_spiral).reload.last_error
  end

  test "the health check clears a recorded disconnect once the gateway is open again, as after a resume" do
    gateway_open = false
    @bot.instance_variable_get(:@bot).define_singleton_method(:connected?) { gateway_open }

    @bot.handle_disconnected
    @bot.check_health
    assert_equal "Discord gateway: disconnected, reconnecting", sources(:discord_spiral).reload.last_error

    gateway_open = true
    @bot.check_health
    assert_nil sources(:discord_spiral).reload.last_error
  end

  test "the health check clears a disconnect recorded by another bot process, as during a deploy" do
    @bot.instance_variable_get(:@bot).define_singleton_method(:connected?) { true }
    Connectors::Discord.record_gateway_error!("disconnected, reconnecting")

    @bot.check_health

    assert_nil sources(:discord_spiral).reload.last_error
  end

  test "the health check leaves other source errors alone while connected" do
    @bot.instance_variable_get(:@bot).define_singleton_method(:connected?) { true }
    sources(:discord_spiral).record_error!("Discord: Missing Access")

    @bot.check_health

    assert_equal "Discord: Missing Access", sources(:discord_spiral).reload.last_error
  end

  test "run checks health until the gateway closes, surviving a check that fails" do
    Connectors::Discord.record_gateway_error!("disconnected, reconnecting")
    asleep, wake = Queue.new, Queue.new
    health_thread = nil
    @bot.define_singleton_method(:sleep) do |seconds|
      health_thread = Thread.current
      asleep << seconds
      wake.pop
    end
    checks = 0
    gateway = @bot.instance_variable_get(:@bot)
    gateway.define_singleton_method(:connected?) { (checks += 1) == 1 ? raise(IOError, "socket closed") : true }
    sleeps = []
    gateway.define_singleton_method(:run) do
      sleeps << asleep.pop(timeout: 10)
      2.times do
        wake << true
        sleeps << asleep.pop(timeout: 10)
      end
    end

    @bot.run

    assert_equal [ Connectors::DiscordBot::HEALTH_CHECK_SECONDS ] * 3, sleeps
    assert_match "[discord] health check failed: IOError: socket closed", @log.string
    assert_nil sources(:discord_spiral).reload.last_error
    assert health_thread.join(10), "the health check outlived the gateway"
  end

  test "stop closes the gateway" do
    stopped = 0
    @bot.instance_variable_get(:@bot).define_singleton_method(:stop) { stopped += 1 }

    @bot.stop

    assert_equal 1, stopped
  end

  test "a failed lookup of a channel no source covers is logged and never raised" do
    stub_request(:get, "https://discord.com/api/v9/channels/1287654321098765313").to_return(status: 403, body: "{}")

    assert_no_difference -> { Message.count } do
      @bot.handle_message(JSON.parse(file_fixture("discord/message_create_in_thread.json").read))
    end

    assert_match "[discord] message 1287657000098765313 failed: Discordrb::Errors::NoPermission", @log.string
    assert_nil sources(:discord_spiral).reload.last_error
  end

  test "a message in an unconfigured channel that is no thread is ignored, even under a configured parent" do
    channel = JSON.parse(file_fixture("discord/thread_channel.json").read).merge("type" => 0)
    stub_request(:get, "https://discord.com/api/v9/channels/1287654321098765313")
      .to_return(status: 200, body: channel.to_json)

    assert_no_difference -> { Message.count } do
      @bot.handle_message(JSON.parse(file_fixture("discord/message_create_in_thread.json").read))
    end

    assert_empty @log.string
  end

  test "a message in a channel Discord no longer knows is ignored" do
    stub_request(:get, "https://discord.com/api/v9/channels/1287654321098765313")
      .to_return(status: 404, body: { code: 10_003, message: "Unknown Channel" }.to_json)

    assert_no_difference -> { Message.count } do
      @bot.handle_message(JSON.parse(file_fixture("discord/message_create_in_thread.json").read))
    end

    assert_empty @log.string
  end
end
