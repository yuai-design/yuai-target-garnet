require "base64"
require "http/client"
require "json"

module Yuai::Target::Garnet
  # Client-side `yuai-wire/v1` VM handoff & Source Bridge client for Garnet (Crystal).
  module BridgeClient
    struct HandoffEnvelope
      include JSON::Serializable

      getter version : Int32 = 1
      @[JSON::Field(key: "bundle_url")]
      getter bundle_url : String
      @[JSON::Field(key: "bundle_hash")]
      getter bundle_hash : String?
      getter snapshot : String
      @[JSON::Field(key: "bridge_url")]
      getter bridge_url : String
      getter mode : String = "hydrate"
    end

    # Decode a base64-encoded `.ysnap` payload from a `HandoffEnvelope`, stripping
    # the leading 32-byte HMAC-SHA256 tag when `strip_mac` is true and the payload exceeds 32 bytes.
    def self.decode_snapshot(b64 : String, strip_mac : Bool = true) : Bytes
      raw = Base64.decode(b64)
      strip_mac && raw.size > 32 ? raw[32..] : raw
    end

    # Fetch a `yuai-wire/v1` `HandoffEnvelope` from `GET /_yuai/handoff?...`.
    def self.fetch_handoff(url : String, headers : HTTP::Headers? = nil) : HandoffEnvelope
      hdrs = headers ? headers.dup : HTTP::Headers.new
      hdrs["Accept"] ||= "application/json"
      response = HTTP::Client.get(url, headers: hdrs)
      unless response.success?
        raise "Yuai handoff HTTP error: #{response.status_code}"
      end
      HandoffEnvelope.from_json(response.body)
    end

    # Resolve remote `demands` and `commands` in an `OutputBatch` JSON string by posting
    # `yuai-wire/v1` batches to `bridge_url` and feeding `BridgeResponse` items back
    # into the local VM via `&dispatch`.
    #
    # Returns all `OutputBatch` JSON strings produced (starting with `batch_json`).
    def self.resolve_bridge_batch(
      bridge_url : String,
      batch_json : String,
      headers : HTTP::Headers? = nil,
      max_rounds : Int32 = 8,
      &dispatch : String -> String
    ) : Array(String)
      all_batches = [batch_json]
      pending = extract_bridge_requests(batch_json)

      max_rounds.times do
        break if pending.empty?

        hdrs = headers ? headers.dup : HTTP::Headers.new
        hdrs["Content-Type"] = "application/json"
        hdrs["Accept"] ||= "application/json"

        payload = {"requests" => pending}.to_json
        response = HTTP::Client.post(bridge_url, headers: hdrs, body: payload)
        unless response.success?
          raise "Yuai bridge HTTP error: #{response.status_code}"
        end

        reply = JSON.parse(response.body)
        responses = reply["responses"]?.try(&.as_a?)
        break unless responses && !responses.empty?

        next_requests = [] of JSON::Any
        responses.each do |msg|
          type = msg["type"]?.try(&.as_s?)
          if type == "data_result" || type == "stream_delta" || type == "command_result"
            out_batch_json = yield msg.to_json
            all_batches << out_batch_json
            next_requests.concat(extract_bridge_requests(out_batch_json))
          end
        end
        pending = next_requests
      end

      all_batches
    end

    def self.extract_bridge_requests(batch_json : String) : Array(JSON::Any)
      batch = JSON.parse(batch_json)
      requests = [] of JSON::Any

      if commands = batch["commands"]?.try(&.as_a?)
        commands.each do |cmd|
          requests << JSON::Any.new({
            "op"         => JSON::Any.new("command"),
            "command_id" => cmd["command_id"]? || JSON::Any.new(0_i64),
            "source"     => cmd["source"]? || JSON::Any.new(""),
            "command"    => cmd["command"]? || JSON::Any.new(""),
            "args"       => cmd["args"]? || JSON::Any.new({} of String => JSON::Any),
          })
        end
      end

      if demands = batch["demands"]?.try(&.as_a?)
        demands.each do |d|
          op = d["op"]?.try(&.as_s?)
          case op
          when "subscribe", "refresh"
            requests << JSON::Any.new({
              "op"        => JSON::Any.new(op),
              "demand_id" => d["demand_id"]? || JSON::Any.new(""),
              "source"    => d["source"]? || JSON::Any.new(""),
              "query"     => d["query"]? || JSON::Any.new(""),
              "args"      => d["args"]? || JSON::Any.new({} of String => JSON::Any),
            })
          when "unsubscribe"
            requests << JSON::Any.new({
              "op"        => JSON::Any.new("unsubscribe"),
              "demand_id" => d["demand_id"]? || JSON::Any.new(""),
            })
          end
        end
      end

      requests
    end
  end
end
