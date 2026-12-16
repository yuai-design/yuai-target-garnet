require "json"
require "yuai"
require "./bridge_client"

module Yuai::Target::Garnet
  PORT_MANIFEST_PATH = File.expand_path("../garnet.port.json", __DIR__)

  def self.default_target(scheme : String = "dark", width : UInt32 = 1460_u32) : Yuai::Target
    Yuai::Target.new(
      port: "garnet",
      form: "desktop",
      scheme: scheme,
      width: width,
      capabilities: ["hover", "pointer", "rich_layout", "gpu", "native_tooltips"]
    )
  end

  # Represents a resolved rendered node from `Yuai::VM#tree_json` for Garnet UI drivers.
  struct Node
    include JSON::Serializable

    getter id : UInt32
    getter kind : String
    getter tag : String?
    getter text : String?
    @[JSON::Field(key: "style_id")]
    getter style_id : String?
    @[JSON::Field(key: "extra_style_ids")]
    getter extra_style_ids : Array(String) = [] of String
    @[JSON::Field(key: "style_props")]
    getter style_props : Hash(String, String) = {} of String => String
    getter attrs : Hash(String, String) = {} of String => String
    getter props : Hash(String, JSON::Any) = {} of String => JSON::Any
    getter events : Array(String) = [] of String
    getter children : Array(Node) = [] of Node
  end

  struct Listener
    include JSON::Serializable

    @[JSON::Field(key: "listener_id")]
    getter listener_id : String
    getter kind : String
    getter spec : String?
  end

  struct Demand
    include JSON::Serializable

    @[JSON::Field(key: "demand_id")]
    getter demand_id : String
    getter kind : String = "query"
    getter source : String
    getter query : String
    getter args : Hash(String, JSON::Any) = {} of String => JSON::Any
  end

  struct TreeSnapshot
    include JSON::Serializable

    getter nodes : Array(Node)
    getter styles : Hash(String, Hash(String, String)) = {} of String => Hash(String, String)
    @[JSON::Field(key: "style_states")]
    getter style_states : Hash(String, Hash(String, Hash(String, String))) = {} of String => Hash(String, Hash(String, String))
    getter theme : Hash(String, String) = {} of String => String
    @[JSON::Field(key: "active_demands")]
    getter active_demands : Array(Demand) = [] of Demand
    @[JSON::Field(key: "active_listeners")]
    getter active_listeners : Array(Listener) = [] of Listener
  end

  # Host widget adapter callback: receives a rendered widget Node and its resolved style map.
  alias WidgetFactory = Proc(Node, Hash(String, String), Nil)

  # Coordinates a `Yuai::VM` with a Garnet UI scene graph and custom host widgets
  # (e.g. `TimeSeriesChart`, `MetricCard`, `FlameTimeline`, `DockLayout`).
  class Driver
    getter vm : Yuai::VM
    getter snapshot : TreeSnapshot?
    getter current_scheme : String = "dark"
    getter current_width : UInt32 = 1460_u32
    @widgets = {} of String => WidgetFactory

    def initialize(@vm : Yuai::VM)
      sync!
    end

    def register_widget(name : String, &block : Node, Hash(String, String) -> Nil) : self
      @widgets[name] = block
      self
    end

    def widget_factory(name : String) : WidgetFactory?
      @widgets[name]?
    end

    def theme_token(name : String) : String?
      @snapshot.try(&.theme[name]?)
    end

    def expand_theme_tokens(raw : String) : String
      snap = @snapshot
      return raw unless snap && raw.includes?('$') && !snap.theme.empty?
      raw.gsub(/\$([A-Za-z_][A-Za-z0-9_-]*)/) do |match|
        token = $1
        snap.theme[token]? || match
      end
    end

    # Resolves effective styles in exact composition cascade order (`style_id` then `extra_style_ids`),
    # interleaving each style's dynamic `style_props` and expanding `$theme` tokens.
    def resolve_styles(node : Node, states : Enumerable(String) = [] of String) : Hash(String, String)
      snap = @snapshot
      merged = {} of String => String
      return merged unless snap

      style_ids = [] of String
      if sid = node.style_id
        style_ids << sid
      end
      style_ids.concat(node.extra_style_ids)

      consumed_props = Set(String).new
      style_ids.each do |sid|
        snap.styles[sid]?.try do |base|
          base.each { |k, v| merged[k] = expand_theme_tokens(v) }
        end
        slug = style_slug_from_class(sid)
        node.style_props.each do |k, v|
          idx = k.rindex("--")
          next unless idx
          prefix = k[0...idx]
          if prefix == slug || sid.ends_with?("-#{prefix}")
            prop_name = k[(idx + 2)..]
            merged[prop_name] = expand_theme_tokens(v)
            consumed_props << k
          end
        end
      end

      node.style_props.each do |k, v|
        next if consumed_props.includes?(k)
        prop_name = k.split("--").last
        merged[prop_name] = expand_theme_tokens(v)
      end

      states.each do |st|
        resolve_state_styles(node, st).each { |k, v| merged[k] = v }
      end

      merged
    end

    # Resolves interactive state overrides (e.g. `"hover"`, `"focus"`, `"active"`, `"disabled"`).
    def resolve_state_styles(node : Node, state : String) : Hash(String, String)
      snap = @snapshot
      merged = {} of String => String
      return merged unless snap

      style_ids = [] of String
      if sid = node.style_id
        style_ids << sid
      end
      style_ids.concat(node.extra_style_ids)

      style_ids.each do |sid|
        snap.style_states[sid]?.try(&.[state]?).try do |props|
          props.each { |k, v| merged[k] = expand_theme_tokens(v) }
        end
      end
      merged
    end

    def sync! : TreeSnapshot
      snap = TreeSnapshot.from_json(@vm.tree_json)
      @snapshot = snap
      snap
    end

    def set_target(target : Yuai::Target) : String
      @current_scheme = target.scheme
      @current_width = target.width
      batch = @vm.set_target(target)
      sync!
      batch
    end

    def set_scheme(scheme : String, width : UInt32? = nil) : String
      set_target(Garnet.default_target(scheme: scheme, width: width || @current_width))
    end

    def resize(width : UInt32) : String
      set_target(Garnet.default_target(scheme: @current_scheme, width: width))
    end

    def dispatch_event(node_id : UInt32, event : String, payload = nil) : String
      batch = @vm.dispatch_user_event(node_id, event, payload)
      sync!
      batch
    end

    def click(node_id : UInt32) : String
      dispatch_event(node_id, "click")
    end

    def input(node_id : UInt32, value : String) : String
      dispatch_event(node_id, "input", value)
    end

    def trigger_shortcut(spec : String) : String?
      snap = @snapshot || sync!
      listener = snap.active_listeners.find { |l| l.kind == "shortcut" && l.spec == spec }
      return nil unless listener
      batch = @vm.dispatch_host_event(listener.listener_id)
      sync!
      batch
    end

    private def style_slug_from_class(class_name : String) : String
      parts = class_name.split("-")
      parts.size >= 3 ? parts[2..].join("-") : class_name
    end
  end
end
