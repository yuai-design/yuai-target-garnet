require "spec"
require "http/server"
require "json"
require "../src/bridge_client"

describe Yuai::Target::Garnet::BridgeClient do
  it "validates garnet.port.json and garnet-charts.pack.json" do
    root = File.expand_path("..", __DIR__)
    port_json = JSON.parse(File.read(File.join(root, "garnet.port.json")))
    port_json["version"].as_i.should be > 0
    port_json["ports"].as_a.should_not be_empty

    pack_json = JSON.parse(File.read(File.join(root, "garnet-charts.pack.json")))
    pack_json["version"].as_i.should be > 0
    pack_json["widgets"].as_a.should_not be_empty
  end

  it "parses HandoffEnvelope with defaults" do
    json = %({"version":1,"bundle_url":"https://example.test/app.ybc","snapshot":"AQID","bridge_url":"https://example.test/_yuai/bridge"})
    env = Yuai::Target::Garnet::BridgeClient::HandoffEnvelope.from_json(json)
    env.version.should eq(1)
    env.bundle_url.should eq("https://example.test/app.ybc")
    env.bundle_hash.should be_nil
    env.snapshot.should eq("AQID")
    env.bridge_url.should eq("https://example.test/_yuai/bridge")
    env.mode.should eq("hydrate")
  end

  it "decodes snapshot and strips leading 32-byte MAC" do
    raw = Bytes.new(36) { |i| i < 32 ? 0xAA_u8 : (i - 31).to_u8 }
    b64 = Base64.strict_encode(raw)

    stripped = Yuai::Target::Garnet::BridgeClient.decode_snapshot(b64, strip_mac: true)
    stripped.should eq(Bytes[1_u8, 2_u8, 3_u8, 4_u8])

    full = Yuai::Target::Garnet::BridgeClient.decode_snapshot(b64, strip_mac: false)
    full.size.should eq(36)
  end

  it "extracts commands and demands into bridge requests" do
    batch = %({
      "commands": [{"command_id": 1, "source": "api", "command": "save", "args": {"id": 9}}],
      "demands": [
        {"op": "subscribe", "demand_id": "d1", "source": "api", "query": "metrics", "args": {}},
        {"op": "unsubscribe", "demand_id": "d0"}
      ]
    })
    reqs = Yuai::Target::Garnet::BridgeClient.extract_bridge_requests(batch)
    reqs.size.should eq(3)
    reqs[0]["op"].as_s.should eq("command")
    reqs[1]["op"].as_s.should eq("subscribe")
    reqs[2]["op"].as_s.should eq("unsubscribe")
  end

  it "fetches handoff and resolves bridge batches over HTTP" do
    received_bodies = [] of String
    server = HTTP::Server.new do |ctx|
      case ctx.request.path
      when "/_yuai/handoff"
        ctx.response.content_type = "application/json"
        ctx.response.print({
          version:    1,
          bundle_url: "http://127.0.0.1/app.ybc",
          snapshot:   "AQID",
          bridge_url: "http://#{ctx.request.headers["Host"]}/_yuai/bridge",
          mode:       "hydrate",
        }.to_json)
      when "/_yuai/bridge"
        received_bodies << (ctx.request.body.try(&.gets_to_end) || "")
        ctx.response.content_type = "application/json"
        ctx.response.print({
          responses: [
            {type: "data_result", demand_id: "d1", data: {ok: true}},
          ],
        }.to_json)
      else
        ctx.response.status = HTTP::Status::NOT_FOUND
      end
    end

    address = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }

    begin
      base_url = "http://127.0.0.1:#{address.port}"
      env = Yuai::Target::Garnet::BridgeClient.fetch_handoff("#{base_url}/_yuai/handoff")
      env.bundle_url.should eq("http://127.0.0.1/app.ybc")

      initial_batch = %({
        "patches": [],
        "demands": [{"op": "subscribe", "demand_id": "d1", "source": "api", "query": "metrics", "args": {}}]
      })
      dispatched = [] of String
      batches = Yuai::Target::Garnet::BridgeClient.resolve_bridge_batch(env.bridge_url, initial_batch) do |msg_json|
        dispatched << msg_json
        %({"patches":[{"op":"set_text","node_id":1,"text":"ok"}]})
      end

      received_bodies.size.should eq(1)
      dispatched.size.should eq(1)
      batches.size.should eq(2)
    ensure
      server.close
    end
  end
end
