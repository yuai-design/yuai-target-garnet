require "json"
require "yuai"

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

  struct TreeSnapshot
    include JSON::Serializable

    getter nodes : Array(Node)
    getter styles : Hash(String, Hash(String, String)) = {} of String => Hash(String, String)
    @[JSON::Field(key: "style_states")]
    getter style_states : Hash(String, Hash(String, Hash(String, String))) = {} of String => Hash(String, Hash(String, String))
    getter theme : Hash(String, String) = {} of String => String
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

    def resolve_styles(node : Node) : Hash(String, String)
      snap = @snapshot
      merged = {} of String => String
      return merged unless snap

      if sid = node.style_id
        snap.styles[sid]?.try { |s| merged.merge!(s) }
      end
      node.extra_style_ids.each do |extra|
        snap.styles[extra]?.try { |s| merged.merge!(s) }
      end
      node.style_props.each do |k, v|
        base_key = k.split("--").last
        merged[base_key] = v
      end
      merged
    end

    def sync! : TreeSnapshot
      snap = TreeSnapshot.from_json(@vm.tree_json)
      @snapshot = snap
      snap
    end

    def set_scheme(scheme : String, width : UInt32 = 1460_u32) : String
      batch = @vm.set_target(Garnet.default_target(scheme: scheme, width: width))
      sync!
      batch
    end

    def click(node_id : UInt32) : String
      batch = @vm.dispatch_user_event(node_id, "click")
      sync!
      batch
    end

    def input(node_id : UInt32, value : String) : String
      batch = @vm.dispatch_user_event(node_id, "input", value)
      sync!
      batch
    end

    def trigger_shortcut(spec : String) : String?
      snap = @snapshot || sync!
      listener = snap.active_listeners.find { |l| l.kind == "shortcut" && l.spec == spec }
      return nil unless listener
      batch = @vm.dispatch_host_event(listener.listener_id)
      sync!
      batch
    end
  end
end
