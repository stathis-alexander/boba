# typed: strict
# frozen_string_literal: true

return unless defined?(ViewComponent::Base)

require "view_component/slotable"

module Tapioca
  module Dsl
    module Compilers
      # Generates signatures for slots declared with ViewComponent's `renders_one`
      # and `renders_many`. [ViewComponent slots guide](https://viewcomponent.org/guide/slots.html)
      #
      # Add `gem "view_component"` and `gem "boba", require: false` to your Rails app's Gemfile.
      # Select the compiler in `sorbet/tapioca/config.yml`.
      #
      # ~~~yaml
      # dsl:
      #   only:
      #     - ViewComponent
      # ~~~
      #
      # Run `bin/tapioca dsl --only ViewComponent`. Tapioca discovers named components
      # after Rails loads the application, including namespaced components outside `app/components`.
      # Run `bin/tapioca gem view_component` for the gem's own types.
      #
      # The following component declares a slot with a typed constructor.
      #
      # ~~~rb
      # class Panel < ViewComponent::Base
      #   class Heading < ViewComponent::Base
      #     extend T::Sig
      #
      #     sig { params(title: String).void }
      #     def initialize(title:); end
      #   end
      #
      #   renders_one :heading, "Heading"
      # end
      # ~~~
      #
      # Tapioca generates this RBI for `Panel`.
      #
      # ~~~rbi
      # class Panel
      #   include GeneratedSlotMethods
      #
      #   sig { params(title: ::String, block: T.untyped).returns(::ViewComponent::Slot) }
      #   def with_heading(title:, &block); end
      #
      #   sig { params(content: T.anything).returns(T.self_type) }
      #   def with_heading_content(content); end
      #
      #   module GeneratedSlotMethods
      #     sig { returns(T.nilable(::ViewComponent::Slot)) }
      #     def heading; end
      #
      #     sig { returns(T::Boolean) }
      #     def heading?; end
      #   end
      # end
      # ~~~
      #
      # Supports ViewComponent 3.23.2–3.27 and 4.x with Ruby 3.3–4.0 and Tapioca 0.20.0.
      # Tested with ViewComponent 3.23.2 and 4.0.0 on Rails 8.0, and with ViewComponent
      # 3.27.0 and 4.25.0 on Rails 8.1. Boba's standard test suite uses the ViewComponent
      # version in its development bundle.
      #
      # In ViewComponent 4, an unset slot with a public or protected `default_<slot>` method
      # returns a slot wrapper. A collection with a default can return either a wrapper or
      # an array of wrappers. ViewComponent 3 does not use defaults when reading slots.
      #
      # Individual setters return a slot wrapper and content helpers return the enclosing
      # component. ViewComponent delegates component-specific calls through wrappers at runtime.
      # ViewComponent defines content helpers even when the renderable requires
      # arguments. Calling the helper in that case raises unless the setter supplies those
      # arguments. Non-polymorphic collection setters return arrays of wrappers. They require
      # a mappable collection at runtime, even though the generated method defaults it to nil.
      #
      # Constructor and callable signatures preserve required and optional arguments.
      # Optional defaults use Tapioca's `T.unsafe(nil)` placeholder because Ruby reflection
      # exposes optionality without evaluating the default expression. Unsigned parameters,
      # unresolvable renderables, and heterogeneous bulk collection entries use untyped types.
      class ViewComponent < Tapioca::Dsl::Compiler
        ConstantType = type_member { { fixed: T.class_of(::ViewComponent::Base) } }

        SlotName = T.type_alias { T.any(String, Symbol) }
        SlotDefinition = T.type_alias { T::Hash[Symbol, T.untyped] }
        Readers = T.type_alias { T::Hash[String, String] }
        Setter = T.type_alias { [String, T::Array[RBI::TypedParam], String] }

        SLOT = "::ViewComponent::Slot"
        SLOT_ARRAY = "T::Array[#{SLOT}]"
        SLOTABLE = ::ViewComponent::Slotable
        SLOT_FILE = T.must(SLOTABLE::ClassMethods.instance_method(:renders_one).source_location).first #: String
        DEFAULT_SLOTS = SLOTABLE::ClassMethods.method_defined?(:__vc_register_default_slots) #: bool

        class << self
          # @override
          #: -> Enumerable[Module[top]]
          def gather_constants
            descendants_of(::ViewComponent::Base).select { |component| name_of(component) }
          end
        end

        # @override
        #: -> void
        def decorate
          slots = slots_for(constant)
          return if slots.empty?

          readers, inherited_readers = slot_readers(slots)
          setters = slot_setters
          return if readers.empty? && inherited_readers.empty? && setters.empty?

          root.create_path(constant) do |component|
            unless readers.empty?
              component.create_include("GeneratedSlotMethods")
              component.create_module("GeneratedSlotMethods") do |generated|
                readers.each { |name, type| generated.create_method(name, return_type: type) }
              end
            end

            inherited_readers.each { |name, type| component.create_method(name, return_type: type) }
            setters.each do |name, parameters, return_type|
              component.create_method(name, parameters: parameters, return_type: return_type)
            end
          end
        end

        private

        #: (Module[top] component) -> Hash[SlotName, SlotDefinition]
        def slots_for(component)
          T.unsafe(component).registered_slots
        end

        #: (Module[top] component) -> Module[top]?
        def generated_slot_methods(component)
          if component.const_defined?(:GeneratedSlotMethods, false)
            component.const_get(:GeneratedSlotMethods, false)
          end
        end

        #: (Hash[SlotName, SlotDefinition] slots) -> [Readers, Readers]
        def slot_readers(slots)
          readers = {} #: Readers
          inherited = {} #: Readers
          own_module = generated_slot_methods(constant)
          generated_modules = ancestors_of(constant).grep(Class).filter_map do |component|
            generated_slot_methods(component) if component < ::ViewComponent::Base
          end

          slots.each do |slot, definition|
            getter = slot.to_s
            type = getter_type(constant, slot, definition)
            { getter => type, "#{slot}?" => "T::Boolean" }.each do |name, return_type|
              next unless constant.method_defined?(name) || constant.private_method_defined?(name)

              method = constant.instance_method(name)
              public_api = constant.public_method_defined?(name)
              original = own_module.instance_method(name) if own_module&.public_method_defined?(name, false)
              if original && framework_method?(original)
                # Keep the generated method available to overrides that call super.
                readers[name] = return_type if public_api || method != original
              elsif public_api
                next unless generated_modules.include?(method.owner) && framework_method?(method)

                parent = inherited_from(method)
                parent_slot = parent && slots_for(parent)[slot]
                if !parent || (name == getter && parent_slot && getter_type(parent, slot, parent_slot) != type)
                  inherited[name] = return_type
                end
              end
            end
          end
          [readers, inherited]
        end

        #: (Module[top] component, SlotName slot, SlotDefinition definition) -> String
        def getter_type(component, slot, definition)
          # Default slot metadata is populated during template compilation, which can run after Tapioca.
          has_default = DEFAULT_SLOTS && component.method_defined?("default_#{slot}")
          if definition[:collection]
            has_default ? "T.any(#{SLOT}, #{SLOT_ARRAY})" : SLOT_ARRAY
          else
            has_default ? SLOT : as_nilable_type(SLOT)
          end
        end

        #: (UnboundMethod method) -> bool
        def framework_method?(method)
          method.source_location&.first == SLOT_FILE && method.original_name == method.name
        end

        # Inherited slot methods can resolve different string constants and defaults at each level.
        # Compare with the closest superclass that can supply an RBI for the same Ruby method.
        #: (UnboundMethod method) -> Class[top]?
        def inherited_from(method)
          return if method.owner == constant

          ancestors_of(constant).grep(Class).drop(1).find do |parent|
            parent < ::ViewComponent::Base && name_of(parent) && parent.public_method_defined?(method.name) &&
              parent.public_instance_method(method.name) == method
          end
        end

        #: -> Array[Setter]
        def slot_setters
          probe = nil #: ::ViewComponent::Base?
          public_instance_methods_of(constant).sort.filter_map do |name|
            next unless name.start_with?("with_")

            method = constant.public_instance_method(name)
            next unless framework_method?(method)

            parent = inherited_from(method)
            case method.parameters.dig(0, 0)
            when :rest
              probe ||= setter_probe
              slot, variant = method.bind_call(probe)
              definition = slot_definition(constant, slot, variant)
              next unless definition

              callable = definition[:renderable_function]
              renderable = callable || constructor_for(constant, definition)
              if parent
                original = slot_definition(parent, slot, variant)
                next if original && renderable == (original[:renderable_function] || constructor_for(parent, original))
              end

              [name.to_s, setter_parameters(renderable || method, forward_block: !!callable), SLOT]
            when :opt
              next if parent

              collection = create_opt_param("collection_args", type: "T::Enumerable[T.untyped]", default: "T.unsafe(nil)")
              [name.to_s, [collection, create_block_param("block", type: "T.untyped")], SLOT_ARRAY]
            when :req
              next if parent

              [name.to_s, [create_param("content", type: "T.anything")], "T.self_type"]
            end
          end
        end

        #: (Module[top] component, SlotName slot, untyped variant) -> SlotDefinition?
        def slot_definition(component, slot, variant)
          definition = slots_for(component)[slot]
          variants = definition&.fetch(:renderable_hash, nil)
          variants ? variants[variant] : definition
        end

        # ViewComponent stores polymorphic variant keys but discards the `as:` names. Its generated
        # setters only forward to these dispatch methods. Replace both on a single uninitialized
        # receiver to recover the captured slot and variant without constructing or rendering anything.
        #: -> ::ViewComponent::Base
        def setter_probe
          dispatch = Module.new
          if SLOTABLE.method_defined?(:__vc_set_slot)
            dispatch.define_method(:__vc_set_slot) { |slot, *| [slot, nil] }
            dispatch.define_method(:__vc_set_polymorphic_slot) { |slot, variant, *| [slot, variant] }
          else
            dispatch.define_method(:set_slot) { |slot, *| [slot, nil] }
            dispatch.define_method(:set_polymorphic_slot) { |slot, variant, *| [slot, variant] }
          end
          instance = Class.instance_method(:allocate).bind_call(constant)
          Object.instance_method(:extend).bind_call(instance, dispatch)
          instance
        end

        #: (Module[top] component, SlotDefinition definition) -> (Method | UnboundMethod)?
        def constructor_for(component, definition)
          renderable = definition[:renderable]
          if (name = definition[:renderable_class_name])
            renderable = constantize(name, inherit: true, namespace: component)
          end
          return unless Module === renderable

          constructor = method_of(renderable, :new)
          constructor.owner == Class ? renderable.instance_method(:initialize) : constructor
        rescue NameError
          nil
        end

        #: ((Method | UnboundMethod) method, forward_block: bool) -> Array[RBI::TypedParam]
        def setter_parameters(method, forward_block:)
          signature = signature_of(method)
          definition = signature ? signature.method : method
          parameters = definition.parameters #: Array[[Symbol, Symbol?]]
          positional = signature&.arg_types&.to_h
          result = parameters.each_with_index.filter_map do |(kind, name), index|
            next if kind == :nokey || (kind == :block && !forward_block)

            type = case kind
            when :req, :opt then positional&.[](name)
            when :keyreq, :key then signature&.kwarg_types&.[](name)
            when :rest then signature&.rest_type
            when :keyrest then signature&.keyrest_type
            when :block then signature&.block_type
            end
            type = type ? type.to_s : "T.untyped"
            type = "T.untyped" if type.match?(/\bT\.(?:self_type|attached_class)\b/)
            parameter = case name
            when :* then "args"
            when :** then "kwargs"
            when :& then "block"
            else name.to_s
            end
            if !valid_parameter_name?(parameter) || parameters.any? { |other| other.last.to_s == parameter && other.last != name }
              parameter = "_arg#{index}"
            end

            case kind
            when :req then create_param(parameter, type: type)
            when :opt then create_opt_param(parameter, type: type, default: "T.unsafe(nil)")
            when :rest then create_rest_param(parameter, type: type)
            when :keyreq then create_kw_param(parameter, type: type)
            when :key then create_kw_opt_param(parameter, type: type, default: "T.unsafe(nil)")
            when :keyrest then create_kw_rest_param(parameter, type: type)
            when :block then create_block_param(parameter, type: type)
            end
          end
          unless result.any? { |param| param.param.is_a?(RBI::BlockParam) }
            block_name = "block"
            block_name = "_#{block_name}" while result.any? { |param| param.param.name == block_name }
            result << create_block_param(block_name, type: "T.untyped")
          end
          result
        end
      end
    end
  end
end
